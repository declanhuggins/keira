// SPDX-License-Identifier: MIT

import Foundation

/// Seekable local MP4 with immutable, checked metadata. Only the opaque media
/// payload is read on demand. The file descriptor and package range stay pinned.
public struct SceneMovieSlice: Sendable {
    public static let chunkLimit = 256 * 1024
    private static let metadataLimit = 8 * 1024 * 1024
    static let reservation = metadataLimit + 2 * chunkLimit
    public var residentBytes: Int { metadata.count + 2 * Self.chunkLimit }
    private let file: LocalFile
    private let start: Int
    private let metadata: Data
    private let payload: Range<Int>
    public let count: Int

    init(file: LocalFile, bounds: Range<Int>) throws {
        guard bounds.lowerBound >= 0, bounds.upperBound <= file.size,
              (16...512 * 1024 * 1024).contains(bounds.count) else {
            throw SceneInputError.limitExceeded("movie stream")
        }
        let prefix = try file.bytes(in: bounds.lowerBound..<(bounds.lowerBound + min(104, bounds.count)), limit: 104)
        let skip = try Self.containerLength(prefix, total: bounds.count)
        let first = bounds.lowerBound + skip
        let length = bounds.count - skip
        var metadata = Data()
        var body: Range<Int>?
        var cursor = 0
        // Read headers once and retain exactly the bytes we validate. Even
        // an in-place edit of the source cannot introduce a reference later.
        func append(_ size: Int) throws {
            guard size >= 0, size <= length - cursor, size <= Self.metadataLimit - metadata.count else {
                throw SceneInputError.limitExceeded("movie metadata")
            }
            metadata += try file.bytes(in: (first + cursor)..<(first + cursor + size), limit: Self.metadataLimit)
            cursor += size
        }
        func word(_ offset: Int) -> Int {
            metadata.withUnsafeBytes {
                Int(UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
            }
        }
        var boxes = 0
        while cursor < length {
            boxes += 1
            guard boxes <= 8192 else { throw SceneInputError.limitExceeded("movie boxes") }
            let offset = metadata.count, begin = cursor
            try append(8)
            var size = word(offset)
            let isPayload = word(offset + 4) == 0x6d646174 // mdat
            if size == 1 {
                try append(8)
                guard word(offset + 8) == 0 else { throw SceneInputError.limitExceeded("movie box") }
                size = word(offset + 12)
            } else if size == 0 && isPayload {
                size = length - begin
            }
            guard size >= cursor - begin, size <= length - begin else {
                throw SceneInputError.malformed("movie box")
            }
            if isPayload {
                guard body == nil, cursor < begin + size else { throw SceneInputError.unsupported("movie payload") }
                body = cursor..<(begin + size)
                cursor = begin + size
            } else {
                try append(size - (cursor - begin))
            }
        }
        guard let body else { throw SceneInputError.malformed("movie payload") }
        try LocalMovie.inspect(metadata, omitted: body)
        self.file = file
        start = first
        count = length
        self.metadata = metadata
        payload = body
    }

    /// Accept a direct ISO movie or a single, uncompressed video mip. No
    /// signature search, arbitrary byte offset or second page is permitted.
    private static func containerLength(_ bytes: Data, total: Int) throws -> Int {
        if LocalMovie.hasSignature(bytes) { return 0 }
        var header = BinaryInput(bytes)
        guard try header.text(length: 18) == "TEXV0005\0TEXI0001\0", try header.integer() == 0 else {
            throw SceneInputError.limitExceeded("resource size")
        }
        let flags = try header.integer()
        let w = try header.integer(), h = try header.integer()
        let width = try header.integer(), height = try header.integer()
        _ = try header.integer()
        let tag = try header.text(length: 9)
        guard tag == "TEXB0003\0" || tag == "TEXB0004\0", flags & (4 | 64) == 0,
              (1...16384).contains(w), (1...16384).contains(h), w * h <= 64 * 1024 * 1024,
              (1...w).contains(width), (1...h).contains(height),
              try header.integer() == 1, try header.integer() == Int(UInt32.max) else {
            throw SceneInputError.unsupported("streaming texture")
        }
        let flag = tag == "TEXB0004\0" ? try header.integer() : 0
        guard flag <= 1, flag == 1 || flags & 32 != 0, try header.integer() == 1,
              try header.integer() == width, try header.integer() == height,
              try header.integer() == 0 else { throw SceneInputError.unsupported("streaming movie mip") }
        let raw = try header.integer(), size = try header.integer()
        guard (raw == 0 || raw == size), size == total - header.position,
              LocalMovie.hasSignature(bytes.dropFirst(header.position)) else {
            throw SceneInputError.malformed("streaming movie length")
        }
        return header.position
    }

    public func read(offset: Int, length: Int) throws -> Data {
        guard offset >= 0, (0...Self.chunkLimit).contains(length), offset <= count - length else {
            throw SceneInputError.limitExceeded("movie range")
        }
        let end = offset + length
        var result = Data()
        if offset < payload.lowerBound {
            result += metadata[offset..<min(end, payload.lowerBound)]
        }
        let lo = max(offset, payload.lowerBound), hi = min(end, payload.upperBound)
        if lo < hi {
            result += try file.bytes(in: (start + lo)..<(start + hi), limit: Self.chunkLimit)
        }
        if end > payload.upperBound {
            let lo = max(offset, payload.upperBound) - payload.count
            result += metadata[lo..<(end - payload.count)]
        }
        return result
    }
}
