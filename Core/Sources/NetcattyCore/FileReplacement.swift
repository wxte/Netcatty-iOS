import Foundation
import NIOCore
@preconcurrency import Citadel

/// SFTP v3 RENAME has no overwrite flag. Preserve the original under a unique
/// sibling name and never delete it, even if an acknowledgement is lost.
struct FileReplacement {
    let original: String
    let staged: String
    let backup: String

    init(name: String, directory: String) throws {
        let base = ".netcatty-\(UUID().uuidString)"
        original = try RemotePath.child(name, of: directory)
        staged = try RemotePath.child(base + ".part", of: directory)
        backup = try RemotePath.child(base + ".bak", of: directory)
    }

    func commit(check: (String) async throws -> Void,
                rename: (String, String) async throws -> Void) async throws {
        try await check(original)
        try Task.checkCancellation()
        do { try await rename(original, backup) }
        catch { throw FileFailure.recovery(backup) }
        do {
            // Another writer may have changed the file between check and rename.
            try await check(backup)
            try Task.checkCancellation()
            try await rename(staged, original)
        } catch {
            do { try await rename(backup, original) }
            catch { throw FileFailure.recovery(backup) }
            throw error
        }
    }
}

private func verifyFile(_ path: String, on sftp: SFTPClient, bytes: Data,
                        mode: UInt32, owner: SFTPFileAttributes.UserGroupId) async throws {
    let canonical = try await sftp.getRealPath(atPath: path)
    guard path.utf8.elementsEqual(canonical.utf8) else { throw FileFailure.conflict }
    try await sftp.withFile(filePath: path, flags: .read) { file in
        let info = try await file.readAttributes()
        guard info.permissions == (0o100000 | mode), info.size == UInt64(bytes.count),
              info.uidgid == owner else { throw FileFailure.conflict }
        var offset = 0
        while offset < bytes.count {
            try Task.checkCancellation()
            let chunk = try await file.read(from: UInt64(offset), length: 32_000)
            let end = offset + chunk.readableBytes
            guard end > offset, end <= bytes.count,
                  chunk.readableBytesView.elementsEqual(bytes[(bytes.startIndex + offset)..<(bytes.startIndex + end)]) else {
                throw FileFailure.conflict
            }
            offset = end
        }
        let end = try await file.read(from: UInt64(offset), length: 1)
        guard end.readableBytes == 0 else { throw FileFailure.conflict }
    }
}

extension Connection {
    public func replaceText(_ name: String, at directory: String, mode: UInt32,
                            expected: Data, with text: String) async throws -> String {
        guard mode <= 0o777 else { throw FileFailure.conflict }
        guard expected.count <= 1_048_576, text.utf8.count <= 1_048_576 else { throw FileFailure.notText }
        let plan = try FileReplacement(name: name, directory: directory)
        let contents = Data(text.utf8)
        try Task.checkCancellation()
        // Keep this channel available for rollback even if the caller cancels.
        let sftp = try await client.openSFTP()
        do {
            let info = try await sftp.getAttributes(at: plan.original)
            guard let owner = info.uidgid, info.permissions == (0o100000 | mode),
                  info.size == UInt64(expected.count) else { throw FileFailure.conflict }
            var restricted = SFTPFileAttributes()
            restricted.permissions = 0o600
            let file = try await sftp.openFile(filePath: plan.staged, flags: [.create, .write, .forceCreate],
                                               attributes: restricted)
            do {
                var offset = 0
                while offset < contents.count {
                    try Task.checkCancellation()
                    let end = min(offset + 32_000, contents.count)
                    try await file.write(ByteBuffer(bytes: contents[offset..<end]), at: UInt64(offset))
                    offset = end
                }
                var attributes = SFTPFileAttributes()
                if try await file.readAttributes().uidgid != owner { attributes.uidgid = owner }
                attributes.permissions = mode
                try await file.setAttributes(to: attributes)
                try await file.close()
                try await verifyFile(plan.staged, on: sftp, bytes: contents, mode: mode, owner: owner)
                try await plan.commit { path in
                    try await verifyFile(path, on: sftp, bytes: expected, mode: mode, owner: owner)
                } rename: { from, to in
                    try await sftp.rename(at: from, to: to)
                }
                try? await sftp.close()
                return plan.backup
            } catch {
                try? await file.close()
                try? await sftp.remove(at: plan.staged)
                throw error
            }
        } catch {
            // A channel close error must not mask an ambiguous rename or the
            // path of the recovery copy.
            try? await sftp.close()
            throw error
        }
    }
}
