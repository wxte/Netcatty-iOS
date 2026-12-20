import Foundation
import Darwin
import zlib

private extension Data {
    mutating func little<T: FixedWidthInteger>(_ number: T) {
        var value = number.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }
    mutating func word(_ value: UInt16) { little(value) }
    mutating func dword(_ value: UInt32) { little(value) }
}

/// Streaming ZIP32. No symlinks, special files, overwrites or partial archives at the destination.
public enum ZipWriter {
    private struct Source {
        let url: URL
        let path: Data
        let directory: Bool
        let size: UInt64
        let modified: Date?
    }

    public static func create(_ selection: [URL], at destination: URL, progress: FileProgress?) async throws {
        let fm = FileManager.default
        guard !selection.isEmpty else { throw FileFailure.name }
        guard !fm.fileExists(atPath: destination.path) else { throw FileFailure.duplicate }
        var sources: [Source] = []
        var total: UInt64 = 0
        var paths = Set<String>()
        func collect(_ url: URL, _ parent: String, depth: Int) throws {
            try Task.checkCancellation()
            guard depth <= 32, sources.count < 10_000 else { throw FileFailure.treeLimit }
            let info = try url.resourceValues(forKeys: [.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey])
            guard info.isSymbolicLink != true, info.isRegularFile == true || info.isDirectory == true else { throw FileFailure.special }
            let folder = info.isDirectory == true, component = url.lastPathComponent
            guard RemotePath.valid(component), !component.contains("\\"), !component.contains(":") else { throw FileFailure.name }
            let name = parent + component + (folder ? "/" : "")
            guard name.utf8.count <= 65535, paths.insert(name).inserted else { throw FileFailure.name }
            let size = folder ? 0 : UInt64(max(0, info.fileSize ?? 0))
            guard size < UInt32.max else { throw FileFailure.tooLarge }
            total += size
            sources.append(Source(url: url, path: Data(name.utf8), directory: folder, size: size, modified: info.contentModificationDate))
            if folder {
                for child in try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                    guard !child.lastPathComponent.hasPrefix(".netcatty-") else { continue }
                    try collect(child, name, depth: depth + 1)
                }
            }
        }
        for url in selection { try collect(url, "", depth: 1) }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".netcatty-\(UUID()).part")
        let fd = open(temporary.path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY, 0o600)
        guard fd >= 0 else { throw FileFailure.changed }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close(); try? fm.removeItem(at: temporary) }
        var central = Data()
        var completed: UInt64 = 0
        func offset() throws -> UInt32 {
            let pos = try output.offset()
            guard pos < UInt32.max else { throw FileFailure.tooLarge }
            return UInt32(pos)
        }
        for item in sources {
            try Task.checkCancellation()
            let start = try offset()
            let method: UInt16 = item.directory ? 0 : 8
            let flags: UInt16 = item.directory ? 0x800 : 0x808
            let date = Calendar(identifier: .gregorian).dateComponents([.year,.month,.day,.hour,.minute,.second], from: item.modified ?? Date())
            let year = max(1980, min(2107, date.year ?? 1980))
            let day = UInt16((year - 1980) * 512 + (date.month ?? 1) * 32 + (date.day ?? 1))
            let time = UInt16((date.hour ?? 0) * 2048 + (date.minute ?? 0) * 32 + (date.second ?? 0) / 2)
            var metadata = Data()
            metadata.word(20); metadata.word(flags); metadata.word(method); metadata.word(time); metadata.word(day)
            var header = Data()
            header.dword(0x04034b50); header.append(metadata); header.append(Data(count: 12))
            header.word(UInt16(item.path.count)); header.word(0); header.append(item.path)
            try output.write(contentsOf: header)
            let dataStart = try offset()
            var checksum: uLong = 0
            if !item.directory {
                let descriptor = open(item.url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                guard descriptor >= 0 else { throw FileFailure.changed }
                let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                defer { try? input.close() }
                var statInfo = stat()
                guard fstat(descriptor, &statInfo) == 0, (statInfo.st_mode & S_IFMT) == S_IFREG else { throw FileFailure.special }
                var stream = z_stream()
                guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY,
                                    ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw FileFailure.changed }
                defer { deflateEnd(&stream) }
                var read: UInt64 = 0
                var buffer = [UInt8](repeating: 0, count: 65536)
                while true {
                    try Task.checkCancellation()
                    var chunk = try input.read(upToCount: 65536) ?? Data()
                    let count = chunk.count
                    read += UInt64(count)
                    guard read <= item.size else { throw FileFailure.changed }
                    try chunk.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                        stream.next_in = bytes.bindMemory(to: UInt8.self).baseAddress
                        stream.avail_in = uInt(count)
                        if count > 0 { checksum = crc32(checksum, stream.next_in, uInt(count)) }
                        repeat {
                            let status = buffer.withUnsafeMutableBufferPointer { target -> Int32 in
                                stream.next_out = target.baseAddress
                                stream.avail_out = uInt(target.count)
                                return deflate(&stream, count == 0 ? Z_FINISH : Z_NO_FLUSH)
                            }
                            guard status == Z_OK || status == Z_STREAM_END else { throw FileFailure.incomplete }
                            try output.write(contentsOf: Data(buffer.prefix(buffer.count - Int(stream.avail_out))))
                            if status == Z_STREAM_END { break }
                        } while stream.avail_in > 0 || count == 0
                    }
                    if count == 0 { break }
                    completed += UInt64(count)
                    await progress?(completed, total)
                }
                guard read == item.size, try item.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == item.modified
                else { throw FileFailure.changed }
            }
            var sizes = Data()
            sizes.dword(UInt32(truncatingIfNeeded: checksum)); sizes.dword(try offset() - dataStart); sizes.dword(UInt32(item.size))
            if !item.directory {
                var descriptor = Data()
                descriptor.dword(0x08074b50); descriptor.append(sizes)
                try output.write(contentsOf: descriptor)
            }
            central.dword(0x02014b50); central.word(20); central.append(metadata); central.append(sizes)
            central.word(UInt16(item.path.count)); central.append(Data(count: 8))
            central.dword(item.directory ? 16 : 0); central.dword(start); central.append(item.path)
        }
        let start = try offset()
        let length = UInt32(central.count)
        central.dword(0x06054b50); central.dword(0)
        central.word(UInt16(sources.count)); central.word(UInt16(sources.count))
        central.dword(length); central.dword(start); central.word(0)
        try output.write(contentsOf: central)
        _ = try offset()
        try output.close()
        try Task.checkCancellation()
        try fm.moveItem(at: temporary, to: destination)
    }
}
