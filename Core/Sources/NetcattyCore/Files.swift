import Foundation
import NIOCore
@preconcurrency import Citadel

public struct RemoteItem: Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public let directory: Bool
    public let size: UInt64?
}

public enum FileFailure: LocalizedError {
    case name, incomplete, tooLarge
    public var errorDescription: String? {
        switch self {
        case .name: return "文件名无效"
        case .incomplete: return "远端文件大小已变化，请刷新后重试"
        case .tooLarge: return "文件超过本机可用空间"
        }
    }
}

public enum RemotePath {
    public static func valid(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") &&
        !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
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
    public func list(_ path: String) async throws -> (String, [RemoteItem]) {
        try await client.withSFTP { sftp in
            let absolute = try await sftp.getRealPath(atPath: path)
            guard absolute.hasPrefix("/") else { throw FileFailure.name }
            let pages = try await sftp.listDirectory(atPath: absolute)
            var items = [RemoteItem]()
            for entry in pages.flatMap(\.components) where RemotePath.valid(entry.filename) {
                let directory = entry.attributes.permissions.map { ($0 & 0o170000) == 0o040000 }
                    ?? entry.longname.hasPrefix("d")
                items.append(RemoteItem(name: entry.filename, directory: directory, size: entry.attributes.size))
            }
            return (absolute, items.sorted { a, b in
                if a.directory != b.directory { return a.directory }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            })
        }
    }

    public func makeDirectory(_ name: String, at path: String) async throws {
        try await client.withSFTP { sftp in
            try await sftp.createDirectory(atPath: RemotePath.child(name, of: path))
        }
    }

    public func rename(_ item: RemoteItem, to newName: String, at path: String) async throws {
        try await client.withSFTP { sftp in
            try await sftp.rename(at: RemotePath.child(item.name, of: path), to: RemotePath.child(newName, of: path))
        }
    }

    public func remove(_ item: RemoteItem, at path: String) async throws {
        let target = try RemotePath.child(item.name, of: path)
        try await client.withSFTP { sftp in
            if item.directory { try await sftp.rmdir(at: target) }
            else { try await sftp.remove(at: target) }
        }
    }

    public func download(_ item: RemoteItem, at path: String, to local: URL) async throws {
        let target = try RemotePath.child(item.name, of: path)
        let space = try local.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityKey])
        let limit = UInt64(max(0, (space.volumeAvailableCapacity ?? 512_000_000) - 32_000_000))
        try Data().write(to: local, options: .withoutOverwriting)
        do {
            try await client.withSFTP { sftp in
                try await sftp.withFile(filePath: target, flags: .read) { file in
                    let attributes = try await file.readAttributes()
                    if let size = attributes.size, size > limit { throw FileFailure.tooLarge }
                    let output = try FileHandle(forWritingTo: local)
                    defer { try? output.close() }
                    var offset: UInt64 = 0
                    while true {
                        try Task.checkCancellation()
                        let part = try await file.read(from: offset, length: 32_000)
                        guard part.readableBytes > 0 else { break }
                        offset += UInt64(part.readableBytes)
                        guard offset <= limit else { throw FileFailure.tooLarge }
                        try output.write(contentsOf: Data(part.readableBytesView))
                    }
                    if let size = attributes.size, offset != size { throw FileFailure.incomplete }
                    try output.synchronize()
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: local)
            throw error
        }
    }

    public func upload(_ local: URL, to path: String) async throws {
        let scoped = local.startAccessingSecurityScopedResource()
        defer { if scoped { local.stopAccessingSecurityScopedResource() } }
        let target = try RemotePath.child(local.lastPathComponent, of: path)
        let staging = try RemotePath.child(".netcatty-\(UUID().uuidString).part", of: path)
        try await client.withSFTP { sftp in
            let file = try await sftp.openFile(filePath: staging, flags: [.create, .write, .forceCreate])
            do {
                let input = try FileHandle(forReadingFrom: local)
                defer { try? input.close() }
                var offset: UInt64 = 0
                while let part = try input.read(upToCount: 32_000), !part.isEmpty {
                    try Task.checkCancellation()
                    try await file.write(ByteBuffer(bytes: part), at: offset)
                    offset += UInt64(part.count)
                }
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
