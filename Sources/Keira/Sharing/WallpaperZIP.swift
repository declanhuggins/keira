import Darwin
import Foundation
import zlib

struct SharingFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A single-disk, classic ZIP. No shell, platform metadata, symlinks or executable
/// modes. Preflight every range and destination before creating the first file.
/// Stored output avoids recompressing videos and packed textures.
enum WallpaperZIP {
    static let limit = 20_000
    static let maxBytes = Int(UInt32.max) - 1
    static let invalid = SharingFailure("Invalid or unsafe wallpaper ZIP. Choose a single project with a root project.json, under 4 GB and 20,000 files, stored or Deflated without encryption.")
    private static let block = 256 * 1024

    static func checkPath(_ path: String) throws {
        let parts = path.components(separatedBy: "/")
        guard path.utf8.count <= 1024, parts.count <= 48,
              !path.contains("\\"), !path.contains(":"), path.rangeOfCharacter(from: .controlCharacters) == nil,
              parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.hasSuffix(".") &&
                                  !$0.hasSuffix(" ") && $0.utf8.count <= 255 })
        else { throw invalid }
    }

    // Foundation abbreviates even resolved URLs under /private/var and
    // /private/tmp. Expand only those two system aliases, never user links.
    private static func physicalPath(_ url: URL) -> String {
        let path = url.path
        return path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
    }

    /// O_NOFOLLOW_ANY rejects links in intermediate directories too. Opening
    /// nonblocking avoids hanging on a pipe disguised as a project file.
    static func readFile(_ url: URL, singleLink: Bool = true) throws -> (FileHandle, Int) {
        guard url.isFileURL else { throw invalid }
        let fd = open(physicalPath(url), O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw SharingFailure("Cannot open \(url.lastPathComponent). Check for a missing file or symbolic link.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              !singleLink || info.st_nlink == 1, (0...Int64(maxBytes)).contains(info.st_size)
        else { throw invalid }
        return (handle, Int(info.st_size))
    }

    static func createFile(_ url: URL) throws -> FileHandle {
        let fd = open(physicalPath(url), O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW_ANY, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    static func copy(_ input: FileHandle, count: Int, to output: FileHandle) throws -> UInt32 {
        var remaining = count
        var crc: UInt32 = 0
        while remaining > 0 {
            try Task.checkCancellation()
            let bytes = try input.exactly(min(block, remaining))
            crc = bytes.checksum(crc)
            try output.write(contentsOf: bytes)
            remaining -= bytes.count
        }
        return crc
    }

    static func write(root: URL, names: [String], to url: URL) throws {
        guard (1...limit).contains(names.count) else { throw invalid }
        let output = try createFile(url)
        var complete = false
        defer {
            try? output.close()
            if !complete { try? FileManager.default.removeItem(at: url) }
        }
        var directory = Data()
        var offset = 0
        var seen = Set<String>()
        for name in names.sorted() {
            try checkPath(name)
            guard !name.lowercased().hasSuffix("/project.json"),
                  seen.insert(name.lowercased()).inserted else { throw invalid }
            let (input, size) = try readFile(root.appendingPathComponent(name))
            defer { try? input.close() }
            let next = offset + 30 + name.utf8.count + size
            guard next + directory.count + 46 + name.utf8.count + 22 <= maxBytes else { throw invalid }
            var header = Data()
            header.short(20) // version needed
            header.short(0x800) // UTF-8
            header.short(0) // stored
            header.short(0)
            header.short(33) // 1980-01-01
            header.word(0)
            header.word(size)
            header.word(size)
            header.short(name.utf8.count)
            header.short(0)
            var local = Data()
            local.word(0x04034b50)
            local.append(header)
            local.append(contentsOf: name.utf8)
            try output.write(contentsOf: local)
            let crc = try copy(input, count: size, to: output)
            var checksum = Data()
            checksum.word(Int(crc))
            try output.seek(toOffset: UInt64(offset + 14))
            try output.write(contentsOf: checksum)
            try output.seek(toOffset: UInt64(next))
            header.replaceSubrange(10..<14, with: checksum)
            directory.word(0x02014b50)
            directory.short(0x0314)
            directory.append(header)
            directory.short(0)
            directory.short(0)
            directory.short(0)
            directory.word(0o100644 << 16)
            directory.word(offset)
            directory.append(contentsOf: name.utf8)
            offset = next
        }
        let length = directory.count
        directory.word(0x06054b50)
        directory.word(0)
        directory.short(names.count)
        directory.short(names.count)
        directory.word(length)
        directory.word(offset)
        directory.short(0)
        try output.write(contentsOf: directory)
        try output.close()
        complete = true
    }

    private struct Entry {
        let path: String
        let start: Int
        let compressed: Int
        let size: Int
        let crc: Int
        let method: Int
    }

    private static func index(_ input: FileHandle, length: Int) throws -> [Entry] {
        guard length >= 22 else { throw invalid }
        let tailSize = min(length, 65535 + 22)
        let tail = try input.exactly(tailSize, at: length - tailSize)
        guard let end = stride(from: tailSize - 22, through: 0, by: -1).first(where: {
            tail.u32($0) == 0x06054b50 && $0 + 22 + tail.u16($0 + 20) == tailSize
        }) else { throw invalid }
        let count = tail.u16(end + 10)
        let base = tail.u32(end + 16)
        let stop = length - tailSize + end
        guard tail.u32(end + 4) == 0, tail.u16(end + 8) == count, (1...limit).contains(count),
              base + tail.u32(end + 12) == stop, stop - base <= 32 * 1024 * 1024 else { throw invalid }
        var offset = base
        var total = 0
        var entries = [Entry]()
        var ranges = [Range<Int>]()
        var nodes = Set<String>()
        var files = Set<String>()
        var folders = Set<String>()
        for _ in 0..<count {
            try Task.checkCancellation()
            let h = try input.exactly(46, at: offset)
            let flags = h.u16(8), method = h.u16(10), nameLength = h.u16(28)
            let mode = h.u16(40) & 0o170000
            let packed = h.u32(20), size = h.u32(24), local = h.u32(42)
            offset += 46 + nameLength + h.u16(30) + h.u16(32)
            total += size
            guard h.u32(0) == 0x02014b50, h.u16(34) == 0, flags & ~0x080e == 0,
                  method == 8 || (method == 0 && packed == size), total <= maxBytes,
                  (1...1024).contains(nameLength), offset <= stop, local + 30 <= base,
                  h.u16(38) & 0x400 == 0 else { throw invalid }
            let raw = try input.exactly(nameLength)
            guard let path = String(data: raw, encoding: .utf8) else { throw invalid }
            let folder = path.hasSuffix("/")
            guard mode == 0 || mode == (folder ? 0o040000 : 0o100000),
                  !folder || size == 0, folder || h.u16(38) & 0x10 == 0 else { throw invalid }
            let header = try input.exactly(30, at: local)
            let start = local + 30 + nameLength + header.u16(28)
            guard header.u32(0) == 0x04034b50, header.u16(6) == flags, header.u16(8) == method,
                  header.u16(26) == nameLength, try input.exactly(nameLength) == raw,
                  start + packed <= base, flags & 8 != 0 ||
                  (header.u32(14) == h.u32(16) && header.u32(18) == packed && header.u32(22) == size)
            else { throw invalid }
            ranges.append(local..<(start + packed))
            // Finder metadata never reaches the project.
            if path.hasPrefix("__MACOSX/") || path.split(separator: "/").last == ".DS_Store" {
                guard !path.hasPrefix("/"), !path.contains(".."), !path.contains("\\"), !path.contains(":") else { throw invalid }
                continue
            }
            let name = folder ? String(path.dropLast()) : path
            try WallpaperAssets.validateName(name)
            let key = name.lowercased()
            guard nodes.insert(key).inserted else { throw invalid }
            var parent = ""
            for part in key.split(separator: "/").dropLast() {
                parent += (parent.isEmpty ? "" : "/") + part
                guard !files.contains(parent) else { throw invalid }
                folders.insert(parent)
            }
            if folder {
                folders.insert(key)
            } else {
                guard !folders.contains(key), key != "project.json" || size <= 16_777_216 else { throw invalid }
                files.insert(key)
                entries.append(Entry(path: name, start: start, compressed: packed, size: size,
                                     crc: h.u32(16), method: method))
            }
            guard files.count + folders.count <= limit else { throw invalid }
        }
        guard offset == stop else { throw invalid }
        var previous = 0
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard range.lowerBound >= previous else { throw invalid }
            previous = range.upperBound
        }
        return entries
    }

    static func extract(_ url: URL, into staging: URL) throws {
        let (input, length) = try readFile(url, singleLink: false)
        defer { try? input.close() }
        let entries = try index(input, length: length)
        let manifests = entries.filter { $0.path == "project.json" || $0.path.hasSuffix("/project.json") }
        guard manifests.count == 1 else { throw SharingFailure("Choose a ZIP containing one project.json.") }
        let prefix = String(manifests[0].path.dropLast("project.json".count))
        guard prefix.split(separator: "/").count <= 1,
              entries.allSatisfy({ $0.path.hasPrefix(prefix) && $0.path.count > prefix.count })
        else { throw invalid }
        // Reject an unsupported project before inflating its media.
        for entry in manifests + entries.filter({ $0.path != manifests[0].path }) {
            try Task.checkCancellation()
            let name = String(entry.path.dropFirst(prefix.count))
            if name == "project.json", entry.size > 16_777_216 { throw invalid }
            try checkPath(name)
            let url = staging.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let output = try createFile(url)
            defer { try? output.close() }
            try input.seek(toOffset: UInt64(entry.start))
            let crc = entry.method == 0 ? try copy(input, count: entry.size, to: output)
                : try decompress(entry, from: input, into: output)
            guard Int(crc) == entry.crc else { throw invalid }
            try output.close()
            if name == "project.json" {
                let project = try ProjectParser().parse(directoryURL: staging, mode: .playbackBootstrap)
                guard project.kind.isNativelyRenderable else {
                    throw SharingFailure("Application and unknown wallpaper projects are blocked.")
                }
            }
        }
    }

    private static func decompress(_ entry: Entry, from input: FileHandle, into output: FileHandle) throws -> UInt32 {
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw invalid }
        defer { inflateEnd(&stream) }
        var buffer = [UInt8](repeating: 0, count: block)
        var crc: UInt32 = 0
        var left = entry.compressed
        var ended = false
        while left > 0 {
            guard !ended else { throw invalid }
            var bytes = try input.exactly(min(block, left))
            left -= bytes.count
            try bytes.withUnsafeMutableBytes { raw in
                stream.next_in = raw.bindMemory(to: UInt8.self).baseAddress
                stream.avail_in = UInt32(raw.count)
                repeat {
                    try Task.checkCancellation()
                    let status = buffer.withUnsafeMutableBufferPointer { out in
                        stream.next_out = out.baseAddress
                        stream.avail_out = UInt32(out.count)
                        return inflate(&stream, Z_NO_FLUSH)
                    }
                    guard status == Z_OK || status == Z_STREAM_END, stream.total_out <= entry.size else { throw invalid }
                    let chunk = Data(buffer.prefix(block - Int(stream.avail_out)))
                    crc = chunk.checksum(crc)
                    try output.write(contentsOf: chunk)
                    ended = status == Z_STREAM_END
                } while !ended && (stream.avail_in > 0 || (left == 0 && stream.avail_out == 0))
                guard stream.avail_in == 0 else { throw invalid }
            }
        }
        guard ended, stream.total_out == entry.size else { throw invalid }
        return crc
    }
}

private extension FileHandle {
    func exactly(_ count: Int, at offset: Int? = nil) throws -> Data {
        if let offset { try seek(toOffset: UInt64(offset)) }
        guard let data = try read(upToCount: count), data.count == count else { throw WallpaperZIP.invalid }
        return data
    }
}

private extension Data {
    func u16(_ i: Int) -> Int { Int(self[i]) | Int(self[i + 1]) << 8 }
    func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
    mutating func short(_ n: Int) { append(UInt8(truncatingIfNeeded: n)); append(UInt8(truncatingIfNeeded: n >> 8)) }
    mutating func word(_ n: Int) { short(n); short(n >> 16) }
    func checksum(_ seed: UInt32) -> UInt32 {
        guard !isEmpty else { return seed }
        return withUnsafeBytes { UInt32(crc32(uLong(seed), $0.bindMemory(to: UInt8.self).baseAddress, uInt(count))) }
    }
}
