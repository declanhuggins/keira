// SPDX-License-Identifier: MIT

import Foundation

public enum SceneVisual {
    case texture(SceneTextureFrames)
    case video(Data)
    case streamedVideo(SceneMovieSlice)
}

extension SceneArchive {
    /// Audio is read through the same pinned descriptors as every other asset.
    /// Validate its container before passing data to an in-memory audio player.
    public func soundData(at relativePath: String, remaining: Int) throws -> Data {
        let path = try ResourcePath(relativePath)
        let limit = min(64 * 1024 * 1024, remaining)
        guard limit > 0 else { throw SceneInputError.limitExceeded("sound data") }
        let data: Data
        do {
            data = try read(path, limit: limit)
        } catch SceneInputError.missing where !path.key.hasPrefix("sounds/") {
            data = try read(ResourcePath("sounds/" + path.name), limit: limit)
        }
        if LocalMovie.hasSignature(data) { return try LocalMovie.validated(data, allowFragments: false) }
        if data.starts(with: "OggS".utf8) {
            guard SceneVorbis.available else { throw SceneInputError.unsupported("system Vorbis decoder") }
            try SceneVorbis.validate(data)
            return data
        }
        if data.starts(with: "fLaC".utf8) {
            // Native FLAC begins with exactly one 34-byte STREAMINFO block.
            // Skip any bounded metadata, including embedded cover pictures,
            // without interpreting tags, URLs or external artwork references.
            var offset = 4
            for _ in 0..<128 {
                guard offset + 4 <= data.count else { break }
                let header = data[offset], type = header & 0x7f
                let size = Int(data[offset + 1]) << 16 | Int(data[offset + 2]) << 8 | Int(data[offset + 3])
                guard offset == 4 ? type == 0 && size == 34 : (1...6).contains(type) else { break }
                offset += 4 + size
                if header & 0x80 != 0 {
                    guard offset + 6 <= data.count, data[offset] == 0xff,
                          data[offset + 1] & 0xfe == 0xf8 else { break }
                    return data
                }
            }
            throw SceneInputError.malformed("FLAC stream")
        }
        let wave = data.starts(with: "RIFF".utf8) && data.dropFirst(8).starts(with: "WAVE".utf8)
        let aiff = data.starts(with: "FORM".utf8) &&
            (data.dropFirst(8).starts(with: "AIFF".utf8) || data.dropFirst(8).starts(with: "AIFC".utf8))
        let mpeg = data.count > 3 && data.first == 0xff && data[data.startIndex + 1] & 0xe0 == 0xe0
        guard wave || aiff || mpeg || data.starts(with: "ID3".utf8) || data.starts(with: "caff".utf8) else {
            throw SceneInputError.unsupported("local sound container")
        }
        return data
    }
}

/// Only self-contained ISO media. Reject external data references and movie
/// redirects before AVFoundation sees the file. Playlists,
/// compressed headers and reference aliases are outside this offline subset.
enum LocalMovie {
    static func hasSignature(_ data: Data) -> Bool {
        data.dropFirst(4).starts(with: "ftyp".utf8)
    }

    static func validated(_ data: Data, allowFragments: Bool = true) throws -> Data {
        try inspect(data, allowFragments: allowFragments)
        return data.startIndex == 0 ? data : data.withUnsafeBytes { Data($0) }
    }

    /// For a range-backed movie, only one top-level mdat payload may have
    /// been omitted. Validate its original header and the complete metadata.
    static func inspect(_ data: Data, omitted: Range<Int>? = nil, allowFragments: Bool = false) throws {
        guard hasSignature(data), data.count <= SceneArchive.resourceLimit else {
            throw SceneInputError.malformed("media header")
        }
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            var fragments = MovieFragments()
            var count = 0
            var verified = omitted == nil
            let invalid = SceneInputError.malformed("local media box")
            func word(_ offset: Int) -> Int {
                Int(UInt32(bigEndian: buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
            }
            // Only these parents are containers. The fixed hierarchy bounds
            // traversal depth even if a malformed atom contains its own tag.
            let next = ["file": "moov", "moov": "trak", "trak": "mdia", "mdia": "minf",
                        "minf": "dinf", "dinf": "dref"]
            func boxes(in region: Range<Int>, parent: String) throws {
                var cursor = region.lowerBound
                var required = false, payload = false
                while cursor < region.upperBound {
                    count += 1
                    let available = region.upperBound - cursor
                    guard count <= 8192, available >= 8 else { throw invalid }
                    let tag = String(decoding: buffer[cursor + 4..<cursor + 8], as: UTF8.self)
                    var size = word(cursor), header = 8
                    if size == 1 {
                        guard available >= 16, word(cursor + 8) == 0 else { throw invalid }
                        size = word(cursor + 12)
                        header = 16
                    } else if size == 0 && tag == "mdat" {
                        size = available + (verified ? 0 : (omitted?.count ?? 0))
                    }
                    if parent == "file", tag == "mdat", let omitted {
                        guard !verified, !omitted.isEmpty, omitted.lowerBound == cursor + header,
                              size == header + omitted.count else { throw invalid }
                        size = header
                        payload = true
                        verified = true
                    }
                    guard size >= header, size <= available else { throw invalid }
                    let body = cursor + header..<cursor + size
                    if fragments.pending && tag != "mdat" { throw invalid }
                    switch tag {
                    case "mvex", "moof":
                        guard allowFragments, omitted == nil,
                              tag == "mvex" ? parent == "moov" : (parent == "file" && required) else {
                            throw SceneInputError.unsupported("movie fragment")
                        }
                        try fragments.read(tag, body: body, start: cursor, boxes: &count, word: word)
                    case "rmra", "cmov", "rdrf", "sidx":
                        throw SceneInputError.unsupported("fragmented or referenced media")
                    case "mdat" where parent == "file":
                        if fragments.declared { try fragments.consume(body) }
                        payload = payload || !body.isEmpty
                    case "dref" where parent == "dinf":
                        // FullBox + count + one local, empty URL record.
                        let i = body.lowerBound
                        guard body.count == 20, word(i) == 0, word(i + 4) == 1, word(i + 8) == 12,
                              word(i + 12) == 0x75726c20, word(i + 16) == 1 else {
                            throw SceneInputError.unsupported("external media reference")
                        }
                        required = true
                    default:
                        if tag == next[parent] {
                            try boxes(in: body, parent: tag)
                            required = true
                        }
                    }
                    cursor += size
                }
                guard required, parent != "file" || payload else { throw invalid }
            }
            try boxes(in: 0..<data.count, parent: "file")
            try fragments.finish()
            guard verified else { throw invalid }
        }
    }
}
