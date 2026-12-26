// SPDX-License-Identifier: MIT

import Foundation

/// A self-contained, interleaved MP4 can split a local texture into several
/// moof/mdat pairs. Only accept explicit local offsets with one contiguous
/// run per track. No manifests, alternate descriptions or external segments.
struct MovieFragments {
    private var tracks = Set<Int>()
    private var sequence = 0
    private var payload: Range<Int>?
    private var samples = 0
    private let invalid = SceneInputError.malformed("movie fragment")

    var declared: Bool { !tracks.isEmpty }
    var pending: Bool { payload != nil }

    mutating func consume(_ body: Range<Int>) throws {
        guard payload == body else { throw invalid }
        payload = nil
    }

    func finish() throws {
        guard !pending, declared == (sequence > 0) else { throw invalid }
    }

    mutating func read(_ tag: String, body: Range<Int>, start: Int, boxes: inout Int,
                       word: (Int) -> Int) throws {
        // Fragment metadata in this layout uses ordinary eight-byte headers.
        func take(_ type: UInt32, _ cursor: inout Int, _ end: Int) throws -> Range<Int> {
            boxes += 1
            guard boxes <= 8192, end - cursor >= 8, word(cursor + 4) == type else { throw invalid }
            let length = word(cursor)
            guard length >= 8, length <= end - cursor else { throw invalid }
            defer { cursor += length }
            return (cursor + 8)..<(cursor + length)
        }
        var cursor = body.lowerBound
        if tag == "mvex" {
            guard !declared, !body.isEmpty else { throw invalid }
            while cursor < body.upperBound {
                let defaults = try take(0x74726578, &cursor, body.upperBound) // trex
                let i = defaults.lowerBound
                guard defaults.count == 24, word(i) == 0, word(i + 4) > 0, word(i + 8) == 1,
                      tracks.insert(word(i + 4)).inserted, tracks.count <= 8 else { throw invalid }
            }
            return
        }

        let header = try take(0x6d666864, &cursor, body.upperBound) // mfhd
        sequence += 1
        guard declared, header.count == 8, word(header.lowerBound) == 0,
              word(header.lowerBound + 4) == sequence else { throw invalid }
        let first = body.upperBound + 8
        var next = first
        var used = Set<Int>()
        while cursor < body.upperBound {
            let track = try take(0x74726166, &cursor, body.upperBound) // traf
            var offset = track.lowerBound
            let info = try take(0x74666864, &offset, track.upperBound) // tfhd
            let i = info.lowerBound
            guard info.count == 28, word(i) == 0x39, tracks.contains(word(i + 4)),
                  used.insert(word(i + 4)).inserted, word(i + 8) == 0, word(i + 12) == start else { throw invalid }
            let time = try take(0x74666474, &offset, track.upperBound) // tfdt
            guard time.count == 12, word(time.lowerBound) == 0x01000000 else { throw invalid }
            let run = try take(0x7472756e, &offset, track.upperBound) // trun
            let j = run.lowerBound
            guard offset == track.upperBound, run.count >= 12, start + word(j + 8) == next else { throw invalid }
            let count = word(j + 4)
            samples += count
            guard count > 0, samples <= 1_000_000 else { throw invalid }
            let prefix, stride, sizeField: Int
            switch word(j) {
            case 0x201: (prefix, stride, sizeField) = (12, 4, 0)
            case 0x301: (prefix, stride, sizeField) = (12, 8, 4)
            case 0xa05: (prefix, stride, sizeField) = (16, 8, 0)
            default: throw invalid
            }
            guard run.count == prefix + count * stride else { throw invalid }
            for sample in 0..<count {
                next += word(j + prefix + sample * stride + sizeField)
            }
        }
        guard next > first else { throw invalid }
        payload = first..<next
    }
}
