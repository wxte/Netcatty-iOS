import Foundation
import NetcattyCore
import Darwin

/// Immutable operation target. A reconnect or a changed picker cannot redirect a pending copy.
struct FileDirectory {
    let link: Connection?
    let title: String
    let path: String
    var label: String { title + " · " + path }
    func moving(to next: String) -> FileDirectory { FileDirectory(link: link, title: title, path: next) }

    private func localURL(_ name: String? = nil) throws -> URL {
        guard link == nil, path.hasPrefix("/") else { throw FileFailure.changed }
        let root = URL.documentsDirectory.resolvingSymlinksInPath()
        var url = root
        let components = path.split(separator: "/").map(String.init) + (name.map { [$0] } ?? [])
        for component in components {
            guard RemotePath.valid(component) else { throw FileFailure.name }
            url = url.appendingPathComponent(component)
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
                throw FileFailure.changed
            }
        }
        return url
    }

    func listing() async throws -> (FileDirectory, [RemoteItem]) {
        if let link {
            let (actual, items) = try await link.list(path)
            return (moving(to: actual), items)
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let files = try FileManager.default.contentsOfDirectory(at: localURL(), includingPropertiesForKeys: Array(keys))
        let items: [RemoteItem] = files.compactMap { url in
            let name = url.lastPathComponent
            guard RemotePath.valid(name), !name.hasPrefix(".netcatty-"),
                  let info = try? url.resourceValues(forKeys: keys), info.isSymbolicLink != true,
                  info.isDirectory == true || info.isRegularFile == true else { return nil }
            return RemoteItem(name: name, directory: info.isDirectory == true, size: info.fileSize.flatMap { UInt64(exactly: $0) })
        }
        return (self, items.sorted {
            if $0.directory != $1.directory { return $0.directory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        })
    }

    func rename(_ item: RemoteItem?, to name: String) async throws {
        try Task.checkCancellation()
        if let link {
            if let item { try await link.rename(item, to: name, at: path) }
            else { try await link.makeDirectory(name, at: path) }
        } else if let item {
            try FileManager.default.moveItem(at: localURL(item.name), to: localURL(name))
        } else {
            try FileManager.default.createDirectory(at: localURL(name), withIntermediateDirectories: false)
        }
    }

    func remove(_ item: RemoteItem) async throws {
        try Task.checkCancellation()
        if let link { try await link.remove(item, at: path); return }
        let url = try localURL(item.name)
        let status = item.directory ? rmdir(url.path) : unlink(url.path)
        if status != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    static func temporary() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    func receive(_ url: URL, progress: FileProgress?) async throws {
        try Task.checkCancellation()
        if let link { try await link.upload(url, to: path, progress: progress); return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw FileFailure.name }
        let dest = try localURL(url.lastPathComponent)
        guard !FileManager.default.fileExists(atPath: dest.path) else { throw FileFailure.duplicate }
        let staging = try localURL(".netcatty-\(UUID()).part")
        try Data().write(to: staging, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: staging) }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: staging)
        defer { try? output.close() }
        let total = values.fileSize.flatMap { UInt64(exactly: $0) }
        var offset: UInt64 = 0
        while let bytes = try input.read(upToCount: 256_000), !bytes.isEmpty {
            try Task.checkCancellation()
            try output.write(contentsOf: bytes)
            offset += UInt64(bytes.count)
            await progress?(offset, total)
        }
        if let total, offset != total { throw FileFailure.incomplete }
        try Task.checkCancellation()
        try output.synchronize()
        try FileManager.default.moveItem(at: staging, to: dest)
    }

    func copy(_ item: RemoteItem, to other: FileDirectory, progress: FileProgress?) async throws {
        if link === other.link && path == other.path { throw FileFailure.duplicate }
        guard item.directory || item.regular else { throw FileFailure.special }
        if item.directory {
            try await copyFolder(item, to: other, progress: progress)
            return
        }
        if let link {
            if other.link == nil {
                try await link.download(item, at: path, to: other.localURL(item.name), progress: progress)
            } else {
                let dir = try Self.temporary()
                defer { try? FileManager.default.removeItem(at: dir) }
                let temp = dir.appendingPathComponent(item.name)
                try await link.download(item, at: path, to: temp, progress: progress)
                try await other.receive(temp, progress: progress)
            }
        } else {
            try await other.receive(localURL(item.name), progress: progress)
        }
    }

    // Plan before writing. This also prevents a destination under the same tree
    // in another SSH session from being discovered during the transfer.
    private func copyFolder(_ item: RemoteItem, to other: FileDirectory, progress: FileProgress?) async throws {
        let root = try RemotePath.child(item.name, of: path)
        if link === other.link && (other.path == root || other.path.hasPrefix(root + "/")) { throw FileFailure.special }
        var queue = [(self, other, item, 0)]
        var index = 0
        while index < queue.count {
            try Task.checkCancellation()
            let (src, dest, entry, depth) = queue[index]
            index += 1
            guard depth <= 32 else { throw FileFailure.treeLimit }
            if !entry.directory {
                guard entry.regular else { throw FileFailure.special }
                continue
            }
            let folder = src.moving(to: try RemotePath.child(entry.name, of: src.path))
            let target = dest.moving(to: try RemotePath.child(entry.name, of: dest.path))
            let (actual, children) = try await folder.listing()
            guard actual.path == folder.path else { throw FileFailure.changed }
            guard queue.count + children.count <= 10_000 else { throw FileFailure.treeLimit }
            for child in children { queue.append((folder, target, child, depth + 1)) }
        }
        for (src, dest, child, _) in queue {
            try Task.checkCancellation()
            if child.directory { try await dest.rename(nil, to: child.name) }
            else { try await src.copy(child, to: dest, progress: progress) }
        }
    }

    func replaceLocal(_ original: String, expected: Data, with text: String) async throws {
        guard link == nil else { throw FileFailure.changed }
        let dest = try localURL(original)
        guard text.utf8.count <= 1_048_576 else { throw FileFailure.notText }
        let info = try dest.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, info.fileSize == expected.count,
              try Data(contentsOf: dest) == expected else { throw FileFailure.changed }
        try Task.checkCancellation()
        try Data(text.utf8).write(to: dest, options: .atomic)
    }

    func stage(_ item: RemoteItem, in folder: URL, text: Bool, progress: FileProgress?) async throws -> URL {
        guard RemotePath.valid(item.name), !item.directory else { throw FileFailure.name }
        if text, let size = item.size, size > 1_048_576 { throw FileFailure.notText }
        let file = folder.appendingPathComponent(item.name)
        if let link {
            try await link.download(item, at: path, to: file, progress: progress, maxBytes: text ? 1_048_576 : nil)
        } else {
            try FileManager.default.copyItem(at: localURL(item.name), to: file)
        }
        return file
    }

    func save(_ text: String, as name: String) async throws {
        guard RemotePath.valid(name) else { throw FileFailure.name }
        guard text.utf8.count <= 1_048_576 else { throw FileFailure.notText }
        let folder = try Self.temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: file, options: .withoutOverwriting)
        try await receive(file, progress: nil)
    }
}
