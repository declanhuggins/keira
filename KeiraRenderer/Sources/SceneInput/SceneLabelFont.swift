// SPDX-License-Identifier: MIT

import Foundation

/// A private reader for oversized, static, horizontal TrueType labels.
/// The 8 MiB read allowance is shared by the label variants for this
/// pinned entry. Neither the file nor an unbounded provider leaves SceneInput.
package final class SceneLabelFont {
    static let limit = 8 * 1024 * 1024
    private let file: LocalFile
    private let bounds: Range<Int>
    private(set) var bytesRead: Int

    init(file: LocalFile, bounds: Range<Int>, prefetched: Int) throws {
        guard (0...Self.limit).contains(prefetched), bounds.lowerBound >= 0, bounds.upperBound <= file.size,
              bounds.count > Self.limit, bounds.count <= SceneArchive.resourceLimit else {
            throw SceneInputError.limitExceeded("sparse font source")
        }
        self.file = file
        self.bounds = bounds
        bytesRead = prefetched
    }

    package func sharesSource(with other: SceneLabelFont) throws -> Bool {
        guard bounds.lowerBound == other.bounds.lowerBound, try file.refersToSameFile(as: other.file) else {
            return false
        }
        guard bounds == other.bounds else { throw SceneInputError.malformed("font alias range") }
        return true
    }

    private func read(_ start: Int, _ length: Int) throws -> Data {
        guard start >= 0, length >= 0, start <= bounds.count - length else { throw invalidFont }
        guard length <= Self.limit - bytesRead else { throw SceneInputError.limitExceeded("font reads") }
        bytesRead += length
        let absolute = bounds.lowerBound + start
        return try file.bytes(in: absolute..<(absolute + length), limit: Self.limit)
    }

    /// Small simple labels only. Exclude combining sequences, vertical forms,
    /// bidirectional runs and scripts that require contextual shaping.
    package static func characters(in text: String) throws -> [UInt16] {
        guard text.utf8.count <= 4096 else { throw SceneInputError.limitExceeded("font label") }
        let characters = Set((text.isEmpty ? " " : text).utf16)
        guard characters.count <= 256 else { throw SceneInputError.limitExceeded("font characters") }
        for c in characters {
            switch c {
            case 0x20...0x7e, 0x3400...0x4dbf, 0x4e00...0x9fff: break
            default: throw SceneInputError.unsupported("sparse font text layout")
            }
        }
        return characters.sorted()
    }

    package func subset(for text: String, maximumSize: Int) throws -> Data {
        let characters = try Self.characters(in: text)
        let maximum = min(Self.limit, maximumSize)
        guard maximum > 0 else { throw SceneInputError.limitExceeded("font subset size") }
        let directory = try tables()
        func table(_ tag: String, max size: Int) throws -> Data {
            guard let entry = directory[tag], entry.length <= size else { throw invalidFont }
            let data = try read(entry.start, entry.length)
            guard data.fontChecksum(clearHead: tag == "head") == entry.checksum else { throw invalidFont }
            return data
        }
        // No optional font layout programs are forwarded. Confirm the only
        // declared features are for vertical forms, unused for these labels.
        for tag in ["GSUB", "GPOS"] where directory[tag] != nil {
            let layout = try table(tag, max: 65_536)
            guard try layout.u32(0) == 0x00010000 else { throw invalidFont }
            let offset = try layout.u16(6)
            let features = try layout.u16(offset)
            guard offset >= 10, features <= 128, offset + 2 + features * 6 <= layout.count else { throw invalidFont }
            for i in 0..<features {
                let feature = try layout.u32(offset + 2 + 6 * i)
                guard tag == "GSUB", feature == 0x76657274 || feature == 0x76727432 else {
                    throw SceneInputError.unsupported("horizontal font layout")
                }
            }
        }
        var head = try table("head", max: 54)
        let hhea = try table("hhea", max: 36)
        let maxp = try table("maxp", max: 32)
        let os = try table("OS/2", max: 100)
        let version = try os.u16(0)
        guard head.count == 54, hhea.count == 36, maxp.count == 32,
              try head.u32(0) == 65536, try head.u32(12) == 0x5f0f3cf5,
              try (16...16_384).contains(head.u16(18)), try head.u16(52) == 0,
              try head.i16(36) <= head.i16(40), try head.i16(38) <= head.i16(42),
              try hhea.u32(0) == 65536, try hhea.u16(32) == 0,
              try maxp.u32(0) == 65536, version <= 5,
              os.count == [78, 86, 96, 96, 96, 100][version] else { throw invalidFont }
        guard try os.u16(8) & 0x0302 == 0 else { throw SceneInputError.unsupported("restricted font subset") }
        let glyphs = try maxp.u16(4), metrics = try hhea.u16(34)
        guard (2...32_768).contains(glyphs), (1...glyphs).contains(metrics) else { throw invalidFont }
        let hmtx = try table("hmtx", max: 4 * glyphs)
        guard hmtx.count == 4 * metrics + 2 * (glyphs - metrics) else { throw invalidFont }
        let map = try Self.mapping(table("cmap", max: 65_548), characters: characters, glyphs: glyphs)
        let loca = try table("loca", max: 4 * (glyphs + 1))
        let format = try head.u16(50)
        guard let glyf = directory["glyf"], format <= 1,
              loca.count == (format == 1 ? 4 : 2) * (glyphs + 1) else { throw invalidFont }
        var offsets = [Int]()
        for index in 0...glyphs {
            let offset = try format == 1 ? Int(loca.u32(index * 4)) : 2 * loca.u16(index * 2)
            guard offset >= (offsets.last ?? 0), offset <= glyf.length, offset.isMultiple(of: 2) else {
                throw invalidFont
            }
            offsets.append(offset)
        }
        guard offsets.first == 0, offsets.last == glyf.length else { throw invalidFont }

        var outlines = LabelOutlines()
        func load(_ index: Int) throws -> Data {
            guard index < glyphs else { throw invalidFont }
            let start = offsets[index], length = offsets[index + 1] - start
            guard length <= 131_072 else { throw SceneInputError.limitExceeded("glyph length") }
            return try read(glyf.start + start, length)
        }
        _ = try outlines.include(0, load: load)
        for (code, index) in zip(characters, map) {
            let glyph = try outlines.include(index, load: load)
            guard code == 32 || glyph.points > 0 else { throw SceneInputError.unsupported("empty label glyph") }
        }
        head.set16(50, 1)
        head.set16(16, try head.u16(16) & 3)
        head.set32(8, 0)
        return try LabelFontWriter.build(glyphCount: glyphs, outlines: outlines, characters: characters, map: map,
                                         head: head, hhea: hhea, hmtx: hmtx, os: os, maximum: maximum)
    }

    private struct Table {
        let start: Int
        let length: Int
        let checksum: UInt32
    }

    private func tables() throws -> [String: Table] {
        let header = try read(0, 12)
        let count = try header.u16(4)
        guard try header.u32(0) == 65536, (8...64).contains(count) else {
            throw SceneInputError.unsupported("TrueType font directory")
        }
        try header.validateSearch(at: 6, count: count, stride: 16)
        let entries = try read(12, count * 16)
        var tables: [String: Table] = [:]
        let known: Set<String> = ["head", "maxp", "cmap", "hhea", "hmtx", "OS/2", "glyf", "loca", "name",
                                  "post", "DSIG", "cvt ", "fpgm", "prep", "gasp", "meta", "vhea", "vmtx",
                                  "GSUB", "GPOS", "GDEF"]
        var previous: UInt32 = 0
        for i in 0..<count {
            let offset = i * 16
            let raw = try entries.u32(offset)
            let name = String(decoding: entries[offset..<(offset + 4)], as: UTF8.self)
            guard raw > previous, known.contains(name) else { throw SceneInputError.unsupported("font table") }
            let start = try Int(entries.u32(offset + 8)), length = try Int(entries.u32(offset + 12))
            guard start >= 12 + entries.count, start.isMultiple(of: 4), length > 0,
                  start <= bounds.count - length else { throw invalidFont }
            tables[name] = try Table(start: start, length: length, checksum: entries.u32(offset + 4))
            previous = raw
        }
        var end = 12 + entries.count
        for table in tables.values.sorted(by: { $0.start < $1.start }) {
            guard table.start >= end else { throw invalidFont }
            end = table.start + table.length
        }
        return tables
    }

    /// https://learn.microsoft.com/en-us/typography/opentype/spec/cmap
    /// One Windows Unicode BMP format 4 mapping. Validate all segment
    /// boundaries and indirect indices, retaining only requested glyphs.
    private static func mapping(_ data: Data, characters: [UInt16], glyphs: Int) throws -> [Int] {
        guard try data.u16(0) == 0, try data.u16(2) == 1, try data.u16(4) == 3, try data.u16(6) == 1,
              try data.u32(8) == 12, try data.u16(12) == 4, try data.u16(14) == data.count - 12,
              try data.u16(16) == 0 else { throw SceneInputError.unsupported("font character map") }
        let twice = try data.u16(18), n = twice / 2
        let indirect = 28 + 6 * n, array = indirect + twice
        guard (1...4096).contains(n), n * 2 == twice, array <= data.count,
              try data.u16(26 + twice) == 0 else { throw invalidFont }
        try data.validateSearch(at: 20, count: n, stride: 2)
        var previous = -1
        var result = [Int]()
        for segment in 0..<n {
            let i = 2 * segment
            let end = try data.u16(26 + i), start = try data.u16(28 + twice + i)
            let delta = try data.u16(28 + twice * 2 + i), range = try data.u16(indirect + i)
            guard start > previous, start <= end,
                  segment < n - 1 || start == 0xffff && end == 0xffff else { throw invalidFont }
            previous = end
            let offset = indirect + i + range
            if range > 0 {
                guard range.isMultiple(of: 2), offset >= array,
                      offset + 2 * (end - start + 1) <= data.count else { throw invalidFont }
            }
            for code in start...end {
                let raw = try range == 0 ? code : data.u16(offset + 2 * (code - start))
                let id = range > 0 && raw == 0 ? 0 : (raw + delta) & 0xffff
                guard id < glyphs else { throw invalidFont }
                if result.count < characters.count, code == Int(characters[result.count]) {
                    guard id != 0 else { throw SceneInputError.unsupported("missing font glyph") }
                    result.append(id)
                }
            }
        }
        guard result.count == characters.count else { throw SceneInputError.unsupported("missing font character") }
        return result
    }
}

let invalidFont = SceneInputError.malformed("TrueType font")

extension Data {
    func u16(_ offset: Int) throws -> Int {
        guard offset >= 0, offset <= count - 2 else { throw invalidFont }
        return Int(self[startIndex + offset]) * 256 + Int(self[startIndex + offset + 1])
    }

    func i16(_ offset: Int) throws -> Int {
        try Int(Int16(bitPattern: UInt16(u16(offset))))
    }

    func u32(_ offset: Int) throws -> UInt32 {
        guard offset >= 0, offset <= count - 4 else { throw invalidFont }
        return withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    func validateSearch(at offset: Int, count: Int, stride: Int) throws {
        let bits = Int.bitWidth - count.leadingZeroBitCount - 1
        let width = (1 << bits) * stride
        guard try u16(offset) == width, try u16(offset + 2) == bits,
              try u16(offset + 4) == count * stride - width else { throw invalidFont }
    }
}
