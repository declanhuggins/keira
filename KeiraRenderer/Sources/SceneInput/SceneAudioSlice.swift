// SPDX-License-Identifier: MIT
import Foundation

/// Bounded random access to one self-contained audio stream. The decoder
/// cannot see the package index, adjacent files or the author's filesystem.
public struct SceneAudioSlice: Sendable {
    public enum Format: Sendable { case mp3, flac }
    public let format: Format
    public static let chunkLimit = 256 * 1024
    private let file: LocalFile
    private let bounds: Range<Int>
    public var count: Int { bounds.count }

    init(file: LocalFile, bounds: Range<Int>) throws {
        guard bounds.lowerBound >= 0, bounds.upperBound <= file.size, bounds.count >= 12,
              bounds.count <= 512 * 1024 * 1024 else { throw SceneInputError.limitExceeded("audio stream") }
        self.file = file
        self.bounds = bounds
        func header(_ offset: Int, _ size: Int) throws -> [UInt8] {
            guard offset >= 0, offset <= bounds.count - size, offset <= SceneArchive.metadataLimit else {
                throw SceneInputError.malformed("audio metadata")
            }
            let start = bounds.lowerBound + offset
            return try Array(file.bytes(in: start..<(start + size), limit: 64))
        }
        let first = try header(0, 10)
        if first.starts(with: "fLaC".utf8) {
            var offset = 4
            for _ in 0..<128 {
                let block = try header(offset, 4)
                let tag = block[0] & 127
                let size = Int(block[1]) << 16 | Int(block[2]) << 8 | Int(block[3])
                guard offset == 4 ? tag == 0 && size == 34 : (1...6).contains(tag) else { break }
                if offset == 4 {
                    let stream = try header(8, 34)
                    let rate = Int(stream[10]) << 12 | Int(stream[11]) << 4 | Int(stream[12] >> 4)
                    guard (8_000...192_000).contains(rate), (stream[12] >> 1) & 7 < 2 else { break }
                }
                offset += size + 4
                if block[0] & 128 != 0 {
                    let sync = try header(offset, 6)
                    guard sync[0] == 0xff, sync[1] & 0xfe == 0xf8 else { break }
                    format = .flac
                    return
                }
            }
            throw SceneInputError.malformed("FLAC stream")
        }
        var offset = 0
        if first.starts(with: "ID3".utf8) {
            guard (2...4).contains(first[3]), first[6...9].allSatisfy({ $0 < 128 }) else {
                throw SceneInputError.malformed("ID3 header")
            }
            offset = 10 + first[6...9].reduce(0) { ($0 << 7) | Int($1) }
            if first[3] == 4, first[5] & 16 != 0 { offset += 10 }
        }
        // Check a second Layer III frame at the offset predicted by the
        // first frame. ID3 tags alone are not evidence of an MP3 payload.
        for _ in 0..<2 {
            let frame = try header(offset, 4)
            let version = (frame[1] >> 3) & 3
            let index = Int(frame[2] >> 4), sample = Int((frame[2] >> 2) & 3)
            guard frame[0] == 255, frame[1] & 0xe6 == 0xe2, version != 1,
                  (1...14).contains(index), sample != 3 else {
                throw SceneInputError.unsupported("audio stream format")
            }
            let rates = version == 3 ? [0,32,40,48,56,64,80,96,112,128,160,192,224,256,320]
                                     : [0,8,16,24,32,40,48,56,64,80,96,112,128,144,160]
            let frequency = [44_100,48_000,32_000][sample] / (version == 3 ? 1 : version == 2 ? 2 : 4)
            offset += (version == 3 ? 144_000 : 72_000) * rates[index] / frequency + Int((frame[2] >> 1) & 1)
        }
        guard offset <= bounds.count else { throw SceneInputError.malformed("audio stream length") }
        format = .mp3
    }

    public func read(offset: Int, length: Int) throws -> Data {
        guard (0...Self.chunkLimit).contains(length), offset >= 0, offset <= count - length else {
            throw SceneInputError.limitExceeded("audio read")
        }
        let start = bounds.lowerBound + offset
        return try file.bytes(in: start..<(start + length), limit: Self.chunkLimit)
    }
}
