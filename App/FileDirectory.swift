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
