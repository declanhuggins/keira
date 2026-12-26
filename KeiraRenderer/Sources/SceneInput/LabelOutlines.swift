// SPDX-License-Identifier: MIT

import Foundation

/// https://learn.microsoft.com/en-us/typography/opentype/spec/glyf
/// Validate every selected outline before giving a private, instruction-free
/// copy to a font framework. Composite limits include repeated descendants.
struct LabelOutlines {
    struct Glyph {
        let bytes: Data
        let points: Int
        let contours: Int
        let components: Int
        let expanded: Int
        let depth: Int
    }

    private(set) var entries: [Int: Glyph] = [:]
    private var visiting = Set<Int>()
    private var bytes = 0

    mutating func include(_ id: Int, load: (Int) throws -> Data) throws -> Glyph {
        if let prior = entries[id] { return prior }
        guard visiting.count < 9, visiting.insert(id).inserted else {
            throw SceneInputError.malformed("composite glyph cycle or depth")
        }
        defer { visiting.remove(id) }
        guard entries.count + visiting.count <= 512 else { throw SceneInputError.limitExceeded("label glyphs") }
        let data = try load(id)
        let glyph: Glyph
        if data.isEmpty {
            glyph = Glyph(bytes: Data(), points: 0, contours: 0, components: 0, expanded: 1, depth: 0)
        } else {
            guard try data.i16(2) <= data.i16(6), try data.i16(4) <= data.i16(8) else { throw invalidFont }
            let contours = try data.i16(0)
            if contours == -1 {
                glyph = try composite(data, load: load)
            } else {
                glyph = try Self.simple(data, contours: contours)
            }
        }
        bytes += glyph.bytes.count
        guard bytes <= SceneLabelFont.limit else { throw SceneInputError.limitExceeded("glyph outlines") }
        entries[id] = glyph
        return glyph
    }

    private static func simple(_ data: Data, contours: Int) throws -> Glyph {
        guard (0...256).contains(contours) else { throw invalidFont }
        var count = 0
        for index in 0..<contours {
            let next = try data.u16(10 + index * 2) + 1
            guard next > count, next <= 4096 else { throw invalidFont }
            count = next
        }
        if contours == 0, data.count == 10 {
            return Glyph(bytes: Data(), points: 0, contours: 0, components: 0, expanded: 1, depth: 0)
        }
        let instructions = 10 + contours * 2
        let flagsStart = try instructions + 2 + data.u16(instructions)
        var cursor = flagsStart
        var flags = [UInt8]()
        while flags.count < count {
            guard cursor < data.count, data[cursor] & 0x80 == 0 else { throw invalidFont }
            let bits = data[cursor]
            cursor += 1
            var copies = 1
            if bits & 8 != 0 {
                guard cursor < data.count else { throw invalidFont }
                copies += Int(data[cursor])
                cursor += 1
            }
            guard copies <= count - flags.count else { throw invalidFont }
            flags.append(contentsOf: repeatElement(bits, count: copies))
        }
        for axis in 0...1 {
            let lower = try data.i16(2 + 2 * axis), upper = try data.i16(6 + 2 * axis)
            var current = 0
            for flag in flags {
                let positive = flag & (16 << axis) != 0
                if flag & (2 << axis) != 0 {
                    guard cursor < data.count else { throw invalidFont }
                    current += Int(data[cursor]) * (positive ? 1 : -1)
                    cursor += 1
                } else if !positive {
                    current += try data.i16(cursor)
                    cursor += 2
                }
                guard (lower...upper).contains(current) else { throw invalidFont }
            }
        }
        guard (0...3).contains(data.count - cursor) else { throw invalidFont }
        var result = Data(data.prefix(instructions))
        result += Data([0, 0])
        result += data[flagsStart..<cursor]
        return Glyph(bytes: result, points: count, contours: contours, components: 0, expanded: 1, depth: 0)
    }

    private mutating func composite(_ data: Data, load: (Int) throws -> Data) throws -> Glyph {
        var result = Data(data.prefix(10))
        var cursor = 10, components = 0, expanded = 1, depth = 0, points = 0, contours = 0
        var flags = 0
        repeat {
            flags = try data.u16(cursor)
            let index = try data.u16(cursor + 2)
            // Only XY translation components. Reject point-to-point alignment,
            // affine transforms and reserved bits, rather than approximating.
            guard flags & 2 != 0, flags & ~0x0727 == 0, flags & 0x0120 != 0x0120,
                  components < 32 else { throw SceneInputError.unsupported("glyph component flags") }
            let words = flags & 1 != 0
            let end = cursor + (words ? 8 : 6)
            guard end <= data.count else { throw invalidFont }
            let child = try include(index, load: load)
            guard child.points > 0 else { throw invalidFont }
            for axis in 0...1 {
                let arg = cursor + 4 + axis * (words ? 2 : 1)
                let shift = try words ? data.i16(arg) : Int(Int8(bitPattern: data[arg]))
                let low = try child.bytes.i16(2 + 2 * axis) + shift
                let high = try child.bytes.i16(6 + 2 * axis) + shift
                guard try low >= data.i16(2 + 2 * axis), try high <= data.i16(6 + 2 * axis) else {
                    throw invalidFont
                }
            }
            points += child.points
            contours += child.contours
            depth = max(depth, child.depth + 1)
            components += 1
            expanded += child.expanded
            guard points <= 4096, contours <= 256, expanded <= 512, depth <= 8 else {
                throw SceneInputError.limitExceeded("expanded glyph")
            }
            result.append16(flags & ~0x0100)
            result += data[(cursor + 2)..<end]
            cursor = end
        } while flags & 0x20 != 0
        if flags & 0x100 != 0 { cursor += try 2 + data.u16(cursor) }
        guard (0...3).contains(data.count - cursor) else { throw invalidFont }
        return Glyph(bytes: result, points: points, contours: contours, components: components,
                     expanded: expanded, depth: depth)
    }
}
