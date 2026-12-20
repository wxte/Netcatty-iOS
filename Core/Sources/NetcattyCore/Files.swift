import Foundation
import NIOCore
@preconcurrency import Citadel

public struct RemoteItem: Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public let directory: Bool
    public let size: UInt64?

    public let mode: UInt32?
    public let regular: Bool

    public init(name: String, directory: Bool, size: UInt64?, mode: UInt32? = nil, regular: Bool = true) {
        self.mode = mode
        self.regular = regular && !directory
        self.name = name
        self.directory = directory
        self.size = size
    }
}

public typealias FileProgress = @Sendable (_ completed: UInt64, _ total: UInt64?) async -> Void

public enum FileFailure: LocalizedError {
    case name, incomplete, tooLarge, duplicate, notText, changed, treeLimit, special
    case conflict, recovery(String)
    public var errorDescription: String? {
        switch self {
        case .conflict: return "原文件的内容、类型或权限已变化。请另存修改或重新打开文件。"
        case .recovery(let path): return "无法确认远端写入结果，请检查原路径和备份文件：\(path)"
        case .treeLimit: return "目录超过 32 层或 10,000 项，请分批复制。"
        case .special: return "无法复制符号链接、特殊文件或指向自身的目录。"
        case .name: return "文件名无效"
        case .incomplete: return "远端文件大小已变化，请刷新后重试"
        case .tooLarge: return "文件超过本机可用空间"
        case .duplicate: return "目录中已有同名文件，未覆盖原文件。"
        case .notText: return "只能编辑不超过 1 MB 的 UTF-8 文本。可用下载和分享打开其他文件。"
        case .changed: return "文件来源或目录已变化，请重新选择。"
        }
    }
}

public enum RemotePath {
    public static func valid(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") &&
        !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.union(.newlines).contains)
    }

    /// Only prefill this in the relevant session. Never append a return key.
    public static func changeDirectoryInput(_ path: String) throws -> String {
        guard path.hasPrefix("/"), path.split(separator: "/").allSatisfy({ valid(String($0)) }) else {
            throw FileFailure.name
        }
        return "cd '" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func child(_ name: String, of path: String) throws -> String {
        guard path.hasPrefix("/"), valid(name) else { throw FileFailure.name }
        return path == "/" ? "/" + name : path + "/" + name
    }

    public static func parent(_ path: String) -> String {
        let components = path.split(separator: "/").dropLast()
        return "/" + components.joined(separator: "/")
    }
}

extension Connection {
    // Cancellation must never tear down the shell or another pane's channel.
    // Give the loop a chance to clean up its staging file before interrupting
    // an outstanding request on a stalled connection.
    private func transfer<T>(_ body: @escaping @Sendable (SFTPClient) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        return try await client.withSFTP { sftp in
            try Task.checkCancellation()
            return try await withTaskCancellationHandler {
                try await body(sftp)
            } onCancel: {
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    if sftp.isActive { try? await sftp.close() }
                }
            }
        }
    }

    public func list(_ path: String) async throws -> (String, [RemoteItem]) {
        try await transfer { sftp in
            let absolute = try await sftp.getRealPath(atPath: path)
            guard absolute.hasPrefix("/") else { throw FileFailure.name }
            let pages = try await sftp.listDirectory(atPath: absolute)
            var items = [RemoteItem]()
            for entry in pages.flatMap(\.components) where RemotePath.valid(entry.filename) {
                let kind = (entry.attributes.permissions ?? 0) & 0o170000
                let directory = kind == 0 ? entry.longname.hasPrefix("d") : kind == 0o040000
                let regular = kind == 0 ? entry.longname.hasPrefix("-") || entry.longname.isEmpty : kind == 0o100000
                items.append(RemoteItem(name: entry.filename, directory: directory, size: entry.attributes.size,
                                        mode: entry.attributes.permissions.map { $0 & 0o7777 }, regular: regular))
            }
            return (absolute, items.sorted { a, b in
                if a.directory != b.directory { return a.directory }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            })
        }
    }

    public func setMode(_ mode: UInt32, item: RemoteItem, at path: String) async throws {
        guard mode <= 0o777, let original = item.mode, original <= 0o777,
              item.directory || item.regular else { throw FileFailure.changed }
        let target = try RemotePath.child(item.name, of: path)
        try await transfer { sftp in
            let actual = try await sftp.getRealPath(atPath: target)
            guard target == actual else { throw FileFailure.changed }
            var attributes = SFTPFileAttributes()
            attributes.permissions = mode
            try Task.checkCancellation()
            try await sftp.setAttributes(at: target, to: attributes)
        }
    }

    public func makeDirectory(_ name: String, at path: String) async throws {
        try await client.withSFTP { sftp in
            try Task.checkCancellation()
            try await sftp.createDirectory(atPath: RemotePath.child(name, of: path))
        }
    }

    public func rename(_ item: RemoteItem, to newName: String, at path: String) async throws {
        try await client.withSFTP { sftp in
            try Task.checkCancellation()
            try await sftp.rename(at: RemotePath.child(item.name, of: path), to: RemotePath.child(newName, of: path))
        }
    }

    public func remove(_ item: RemoteItem, at path: String) async throws {
        let target = try RemotePath.child(item.name, of: path)
        try await client.withSFTP { sftp in
            try Task.checkCancellation()
            if item.directory { try await sftp.rmdir(at: target) }
            else { try await sftp.remove(at: target) }
        }
    }

    public func download(_ item: RemoteItem, at path: String, to local: URL,
                         progress: FileProgress? = nil, maxBytes: UInt64? = nil) async throws {
        let target = try RemotePath.child(item.name, of: path)
        try Task.checkCancellation()
        guard !FileManager.default.fileExists(atPath: local.path) else { throw FileFailure.duplicate }
        let space = try local.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityKey])
        let limit = UInt64(max(0, (space.volumeAvailableCapacity ?? 512_000_000) - 32_000_000))
        let staging = local.deletingLastPathComponent().appendingPathComponent(".netcatty-\(UUID()).part")
        try Data().write(to: staging, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: staging) }
        try await transfer { sftp in
            try await sftp.withFile(filePath: target, flags: .read) { file in
                let attributes = try await file.readAttributes()
                if let size = attributes.size, let maxBytes, size > maxBytes { throw FileFailure.notText }
                if let size = attributes.size, size > limit { throw FileFailure.tooLarge }
                let output = try FileHandle(forWritingTo: staging)
                defer { try? output.close() }
                var offset: UInt64 = 0
                await progress?(0, attributes.size)
                while true {
                    try Task.checkCancellation()
                    let part = try await file.read(from: offset, length: 32_000)
                    guard part.readableBytes > 0 else { break }
                    offset += UInt64(part.readableBytes)
                    if let maxBytes, offset > maxBytes { throw FileFailure.notText }
                    guard offset <= limit else { throw FileFailure.tooLarge }
                    try output.write(contentsOf: Data(part.readableBytesView))
                    await progress?(offset, attributes.size)
                }
                if let size = attributes.size, offset != size { throw FileFailure.incomplete }
                try output.synchronize()
            }
        }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: staging, to: local)
    }

    public func upload(_ local: URL, to path: String, progress: FileProgress? = nil) async throws {
        let scoped = local.startAccessingSecurityScopedResource()
        defer { if scoped { local.stopAccessingSecurityScopedResource() } }
        let target = try RemotePath.child(local.lastPathComponent, of: path)
        let staging = try RemotePath.child(".netcatty-\(UUID().uuidString).part", of: path)
        let metadata = try local.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard metadata.isRegularFile == true else { throw FileFailure.name }
        let total = metadata.fileSize.flatMap { UInt64(exactly: $0) }
        try await transfer { sftp in
            let pages = try await sftp.listDirectory(atPath: path)
            guard !pages.flatMap(\.components).contains(where: { $0.filename == local.lastPathComponent }) else {
                throw FileFailure.duplicate
            }
            try Task.checkCancellation()
            let file = try await sftp.openFile(filePath: staging, flags: [.create, .write, .forceCreate])
            do {
                let input = try FileHandle(forReadingFrom: local)
                defer { try? input.close() }
                var offset: UInt64 = 0
                await progress?(0, total)
                while let part = try input.read(upToCount: 32_000), !part.isEmpty {
                    try Task.checkCancellation()
                    try await file.write(ByteBuffer(bytes: part), at: offset)
                    offset += UInt64(part.count)
                    await progress?(offset, total)
                }
                if let total, total != offset { throw FileFailure.incomplete }
                try await file.close()
                try Task.checkCancellation()
                // Standard SFTP v3 rename, without overwrite flags.
                try await sftp.rename(at: staging, to: target)
            } catch {
                try? await file.close()
                try? await sftp.remove(at: staging)
                throw error
            }
        }
    }
}
