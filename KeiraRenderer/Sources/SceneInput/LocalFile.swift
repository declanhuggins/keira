// SPDX-License-Identifier: MIT

import Darwin
import Foundation

struct ResourcePath {
    let name: String
    let key: String

    init(_ input: String) throws {
        // Validate filesystem bytes, not grapheme clusters. For example, a
        // combining mark can make a slash part of a larger Swift Character.
        guard (1...1023).contains(input.utf8.count) else { throw SceneInputError.unsafePath }
        let bytes = input.utf8.map { $0 == 92 ? 47 : $0 }
        let parts = bytes.split(separator: 47, omittingEmptySubsequences: false)
        guard parts.count <= 64, !bytes.contains(where: { $0 < 32 || $0 == 58 }),
              parts.allSatisfy({
                  (1...255).contains($0.count) && !$0.elementsEqual([46]) && !$0.elementsEqual([46, 46])
              }) else { throw SceneInputError.unsafePath }
        name = String(decoding: bytes, as: UTF8.self)
        key = name.lowercased()
    }
}

/// Root directories and the selected package stay pinned for the lifetime of
/// the archive. Positional reads don't share mutable seek state across callers.
final class LocalFile: Sendable {
    private static let options = O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY | O_NOCTTY
    private let descriptor: Int32
    let size: Int

    init(directory url: URL) throws {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else {
            throw SceneInputError.unsafePath
        }
        var path = url.path(percentEncoded: false)
        guard path.hasPrefix("/"), !path.utf8.contains(0),
              !path.utf8.split(separator: 47).contains(where: { $0.elementsEqual([46, 46]) }) else {
            throw SceneInputError.unsafePath
        }
        // macOS gives out /var/folders/... and /tmp/... as temporary URLs.
        // Spell their fixed system prefixes directly, without resolving any
        // links inside a user-provided root.
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") || path == "/tmp" || path == "/var" {
            path = "/private" + path
        }
        let fd = Darwin.open(path, Self.options | O_DIRECTORY)
        guard fd >= 0 else { throw SceneInputError.unsafePath }
        descriptor = fd
        size = 0
    }

    private init(descriptor: Int32, size: Int) {
        self.descriptor = descriptor
        self.size = size
    }

    deinit { Darwin.close(descriptor) }

    func openFile(_ path: ResourcePath) throws -> LocalFile {
        let fd = Darwin.openat(descriptor, path.name, Self.options)
        guard fd >= 0 else {
            if errno == ENOENT { throw SceneInputError.missing(path.name) }
            throw SceneInputError.unsafePath
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else {
            Darwin.close(fd)
            throw SceneInputError.unsafePath
        }
        return LocalFile(descriptor: fd, size: Int(info.st_size))
    }

    /// Compare already-open descriptors, including aliases and hard links.
    func refersToSameFile(as other: LocalFile) throws -> Bool {
        if self === other { return true }
        var first = stat(), second = stat()
        guard fstat(descriptor, &first) == 0, fstat(other.descriptor, &second) == 0 else {
            throw SceneInputError.unreadable
        }
        return first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    func read(_ path: ResourcePath, limit: Int) throws -> Data {
        let file = try openFile(path)
        return try file.bytes(in: 0..<file.size, limit: limit)
    }

    func bytes(in range: Range<Int>, limit: Int) throws -> Data {
        guard range.lowerBound >= 0, range.upperBound <= size else { throw SceneInputError.unreadable }
        guard range.count <= limit else { throw SceneInputError.limitExceeded("resource size") }
        var result = Data(count: range.count)
        try result.withUnsafeMutableBytes { buffer in
            guard let start = buffer.baseAddress else { return }
            var total = 0
            while total < range.count {
                let count = pread(descriptor, start + total, range.count - total, off_t(range.lowerBound + total))
                if count == -1, errno == EINTR { continue }
                guard count > 0 else { throw SceneInputError.unreadable }
                total += count
            }
        }
        return result
    }
}
