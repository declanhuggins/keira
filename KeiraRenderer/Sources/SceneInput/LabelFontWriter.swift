// SPDX-License-Identifier: MIT

import Foundation

/// https://learn.microsoft.com/en-us/typography/opentype/spec/otff
/// Emit a small sfnt with stable glyph numbers and zero-length holes. Only
/// fixed metrics and validated outlines survive. No original layout, naming,
/// hinting or executable tables are passed to Core Text or the rasterizer.
enum LabelFontWriter {
    static func build(glyphCount: Int, outlines: LabelOutlines, characters: [UInt16], map: [Int],
                      head: Data, hhea: Data, hmtx: Data, os: Data, maximum: Int) throws -> Data {
        var glyf = Data(), loca = Data()
        for i in 0..<glyphCount {
            loca.append32(UInt32(glyf.count))
            guard let outline = outlines.entries[i] else { continue }
            glyf += outline.bytes
            glyf.padFont()
            guard glyf.count <= maximum else { throw SceneInputError.limitExceeded("font subset") }
        }
        loca.append32(UInt32(glyf.count))
        if glyf.isEmpty { glyf.append32(0) }
        let all = outlines.entries.values
        let simple = all.filter { $0.components == 0 }, compound = all.filter { $0.components != 0 }
        var maxp = Data()
        maxp.append32(65536)
        maxp.append16(glyphCount)
        maxp.append16(simple.map(\.points).max() ?? 0)
        maxp.append16(simple.map(\.contours).max() ?? 0)
        maxp.append16(compound.map(\.points).max() ?? 0)
        maxp.append16(compound.map(\.contours).max() ?? 0)
        maxp.append16(1)
        maxp += Data(count: 12)
        maxp.append16(all.map(\.components).max() ?? 0)
        maxp.append16(all.map(\.depth).max() ?? 0)
        var post = Data(count: 32)
        post.set32(0, 0x00030000)
        var metrics = os
        metrics.set16(64, Int(characters[0]))
        metrics.set16(66, Int(characters[characters.count - 1]))
        let cmap = characterMap(characters, map)
        let names = privateNames(suffix: glyf.fontChecksum() ^ cmap.fontChecksum())
        let tables = ["OS/2": metrics, "cmap": cmap, "glyf": glyf, "head": head, "hhea": hhea, "hmtx": hmtx,
                      "loca": loca, "maxp": maxp, "name": names, "post": post]
        var result = Data()
        result.append32(65536)
        result.append16(tables.count)
        result.appendSearch(count: tables.count, stride: 16)
        result += Data(count: tables.count * 16)
        var adjustment = 0
        for (i, tag) in tables.keys.sorted().enumerated() {
            guard let table = tables[tag] else { throw invalidFont }
            let record = 12 + 16 * i
            result.replaceSubrange(record..<(record + 4), with: tag.utf8)
            result.set32(record + 4, table.fontChecksum())
            result.set32(record + 8, UInt32(result.count))
            result.set32(record + 12, UInt32(table.count))
            if tag == "head" { adjustment = result.count + 8 }
            guard result.count + ((table.count + 3) & ~3) <= maximum else {
                throw SceneInputError.limitExceeded("font subset size")
            }
            result += table
            result.padFont()
        }
        result.set32(adjustment, 0xb1b0afba &- result.fontChecksum())
        return result
    }

    private static func characterMap(_ characters: [UInt16], _ glyphs: [Int]) -> Data {
        let count = characters.count + 1
        var result = Data()
        for field in [0, 1, 3, 1, 0, 12, 4, 16 + 8 * count, 0, count * 2] { result.append16(field) }
        result.appendSearch(count: count, stride: 2)
        for c in characters { result.append16(Int(c)) }
        result.append16(65535)
        result.append16(0)
        for c in characters { result.append16(Int(c)) }
        result.append16(65535)
        for (c, gid) in zip(characters, glyphs) { result.append16((gid - Int(c)) & 0xffff) }
        result.append16(1)
        result += Data(count: count * 2)
        return result
    }

    private static func privateNames(suffix: UInt32) -> Data {
        let name = "KeiraLabel-" + String(suffix, radix: 16)
        let labels = [(1, name), (2, "Regular"), (3, name), (4, name), (6, name)]
        var result = Data(), strings = Data()
        for field in [0, labels.count, 6 + 12 * labels.count] { result.append16(field) }
        for (id, text) in labels {
            for field in [3, 1, 0x0409, id, text.utf16.count * 2, strings.count] { result.append16(field) }
            for c in text.utf16 { strings.append16(Int(c)) }
        }
        return result + strings
    }
}

extension Data {
    mutating func append16(_ value: Int) {
        append(UInt8(value >> 8))
        append(UInt8(value & 255))
    }

    fileprivate mutating func append32(_ value: UInt32) {
        append16(Int(value >> 16))
        append16(Int(value & 0xffff))
    }

    mutating func set16(_ offset: Int, _ value: Int) {
        self[offset] = UInt8(value >> 8)
        self[offset + 1] = UInt8(value & 255)
    }

    mutating func set32(_ offset: Int, _ value: UInt32) {
        set16(offset, Int(value >> 16))
        set16(offset + 2, Int(value & 0xffff))
    }

    fileprivate mutating func appendSearch(count: Int, stride: Int) {
        let bits = Int.bitWidth - count.leadingZeroBitCount - 1
        let width = (1 << bits) * stride
        for item in [width, bits, count * stride - width] { append16(item) }
    }

    fileprivate mutating func padFont() {
        while count % 4 != 0 { append(0) }
    }

    func fontChecksum(clearHead: Bool = false) -> UInt32 {
        withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> UInt32 in
            var sum: UInt32 = 0
            var i = 0
            while i + 4 <= bytes.count {
                if !clearHead || i != 8 {
                    sum &+= UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self))
                }
                i += 4
            }
            while i < bytes.count {
                sum &+= UInt32(bytes[i]) << (24 - (i & 3) * 8)
                i += 1
            }
            return sum
        }
    }
}
