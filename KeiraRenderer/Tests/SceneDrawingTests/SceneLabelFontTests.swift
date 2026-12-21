// SPDX-License-Identifier: MIT

import CoreImage
import CoreText
import XCTest
@testable import SceneDrawing
@testable import SceneInput

final class SceneLabelFontTests: XCTestCase {
    private var root: URL!
    private let path = "fonts/fixture.ttf"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("fonts"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func words(_ values: [Int]) -> Data {
        var bytes = Data()
        for value in values { bytes.append16(value & 65535) }
        return bytes
    }

    /// A and B are differently sized rectangles. C is a composite of A.
    /// The deliberately invalid hint programs must never reach the rasterizer.
    private func fixture(indirect: Bool = false, scripted: Bool = false,
                         mutate: (inout [String: Data]) -> Void = { _ in }) throws -> SceneArchive {
        func rectangle(_ w: Int) -> Data {
            words([1, 0, 0, w, 700, 3, 2, 65535, 257, 257, 0, w, 0, -w, 0, 0, 700, 0])
        }
        let composite = words([-1, 0, 0, 500, 700, 0x103, 1, 0, 0, 2, 65535])
        let outlines = rectangle(500) + rectangle(100) + composite
        var header = Data(count: 54), hhea = Data(count: 36), profile = Data(count: 32), os = Data(count: 96)
        header.set16(0, 1)
        header.set32(12, 0x5f0f3cf5)
        header.set16(18, 1000)
        header.set16(40, 500)
        header.set16(42, 700)
        header.set16(50, 1)
        hhea.set16(0, 1)
        hhea.set16(4, 800)
        hhea.set16(6, 65336)
        hhea.set16(10, 600)
        hhea.set16(16, 500)
        hhea.set16(18, 1)
        hhea.set16(34, 1)
        profile.set16(0, 1)
        profile.set16(4, 4)
        os.set16(0, 3)
        os.set16(2, 600)
        os.set16(4, 400)
        os.set16(6, 5)
        os.set16(62, 64)
        os.set16(68, 800)
        os.set16(70, 65336)
        os.set16(74, 800)
        os.set16(76, 200)
        var map = words([0, 1, 3, 1, 0, 12, 4, indirect ? 38 : 32, 0, 4, 4, 1, 0, 67, 65535, 0, 65, 65535])
        map += indirect ? words([0, 1, 4, 0, 1, 2, 3]) : words([-64, 1, 0, 0])
        var tables = ["head": header, "hhea": hhea, "maxp": profile, "OS/2": os, "cmap": map,
                      "hmtx": words([600, 0, 0, 0, 0]), "glyf": outlines,
                      "loca": words([0, 0, 0, 0, 0, 36, 0, 72, 0, outlines.count]), "prep": words([65535])]
        mutate(&tables)
        var bytes = words([1, 0, tables.count, 128, 3, 16 * (tables.count - 8)]) + Data(count: 16 * tables.count)
        for (i, tag) in tables.keys.sorted().enumerated() {
            let offset = 12 + i * 16
            let data = try XCTUnwrap(tables[tag])
            bytes.replaceSubrange(offset..<(offset + 4), with: tag.utf8)
            bytes.set32(offset + 4, data.fontChecksum())
            bytes.set32(offset + 8, UInt32(bytes.count))
            bytes.set32(offset + 12, UInt32(data.count))
            bytes += data
            while bytes.count % 4 != 0 { bytes.append(0) }
        }
        let url = root.appendingPathComponent(path)
        try bytes.write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 9 * 1024 * 1024)
        let manifest = root.appendingPathComponent("scene.json")
        var text = ["value": "A", "user": "label"]
        if scripted { text["script"] = "inert saved value" }
        let layer: [String: Any] = ["text": text, "pointsize": 30, "font": path, "origin": "50 40 0"]
        let scene: [String: Any] = ["general": ["orthogonalprojection": ["width": 100, "height": 80]], "objects": [layer]]
        try JSONSerialization.data(withJSONObject: scene).write(to: manifest)
        return try SceneArchive(manifestURL: manifest)
    }

    func testPrivateSubsetKeepsIDsAndDependenciesWithoutPrograms() throws {
        let archive = try fixture(indirect: true)
        XCTAssertThrowsError(try archive.fontData(at: path)) {
            XCTAssertEqual($0 as? SceneInputError, .limitExceeded("resource size"))
        }
        let reader = try archive.labelFont(at: path)
        try FileManager.default.removeItem(at: root.appendingPathComponent(path))
        let bytes = try reader.subset(for: "C", maximumSize: 8192)
        XCTAssertLessThan(reader.bytesRead, 2048)
        XCTAssertEqual(bytes.fontChecksum(), 0xb1b0afba)
        var offsets = [String: Int]()
        for i in 0..<(try bytes.u16(4)) {
            let offset = 12 + 16 * i
            offsets[String(decoding: bytes[offset..<(offset + 4)], as: UTF8.self)] = try Int(bytes.u32(offset + 8))
        }
        XCTAssertNil(offsets["prep"])
        let loca = try XCTUnwrap(offsets["loca"]), glyf = try XCTUnwrap(offsets["glyf"])
        XCTAssertEqual(try bytes.u32(loca + 8), 36)
        XCTAssertEqual(try bytes.u32(loca + 12), 36) // glyph B is absent
        XCTAssertEqual(try bytes.u16(glyf + 12), 0)
        XCTAssertEqual(try bytes.u16(glyf + 36 + 10), 3)
        XCTAssertEqual(try bytes.u16(glyf + 36 + 12), 1)
        let cg = try XCTUnwrap(CGFont(try XCTUnwrap(CGDataProvider(data: bytes as CFData))))
        let font = CTFontCreateWithGraphicsFont(cg, 24, nil, nil)
        var glyph: CGGlyph = 0
        XCTAssertTrue(CTFontGetGlyphsForCharacters(font, [67], &glyph, 1))
        XCTAssertEqual(glyph, 3)
        XCTAssertFalse(CTFontGetGlyphsForCharacters(font, [66], &glyph, 1))
        XCTAssertThrowsError(try reader.subset(for: "A", maximumSize: 20))
    }

    func testBasicCJKLabelsKeepOriginalGlyphNumbersAndReorderedTextReusesCoverage() throws {
        let archive = try fixture { tables in
            tables["cmap"]?.set16(26, 0x4e02)
            tables["cmap"]?.set16(32, 0x4e00)
            tables["cmap"]?.set16(36, 0xb201)
        }
        let resources = SceneResources(archive)
        let first = try resources.font(path, pointSize: 14, text: "一丁")
        let units = Array("丁一丁".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        XCTAssertTrue(CTFontGetGlyphsForCharacters(first.face, units, &glyphs, units.count))
        XCTAssertEqual(glyphs, [2, 1, 2])
        try FileHandle(forWritingTo: root.appendingPathComponent(path)).truncate(atOffset: 0)
        let reused = try resources.font(path, pointSize: 25, text: "丁一丁")
        XCTAssertEqual(reused.data, first.data)
        XCTAssertThrowsError(try resources.font(path, pointSize: 25, text: "丂"))
    }

    func testScriptedLabelsRequireSavedValuesOrRejectOversizedSource() throws {
        let archive = try fixture(scripted: true)
        XCTAssertThrowsError(try SceneComposition(archive: archive))
        let scene = try SceneComposition(archive: archive, useSavedScriptValues: true)
        _ = try scene.frame(at: 0, size: CGSize(width: 100, height: 80), pointer: nil)
        XCTAssertThrowsError(try SceneResources(archive).font(path, pointSize: 20, text: nil))
    }

    func testScriptedSubsetExtendsOnlyFromPinnedFontAndRejectsMissingGlyphs() throws {
        _ = try fixture()
        let manifest = root.appendingPathComponent("scene.json")
        let program = "export function update(){ return engine.runtime < 1 ? 'A' : engine.runtime < 2 ? 'B' : 'Z'; }"
        let layer: Object = ["text": ["value": "A", "script": program], "font": path, "pointsize": 30]
        let general: Object = ["orthogonalprojection": ["width": 100, "height": 80]]
        try JSONSerialization.data(withJSONObject: ["objects": [layer], "general": general]).write(to: manifest)
        let scene = try SceneComposition(archive: SceneArchive(manifestURL: manifest), sceneScriptEnabled: true)
        try FileManager.default.removeItem(at: root.appendingPathComponent(path))
        let context = CIContext()
        func ink(_ time: Double) throws -> Int {
            let frame = try scene.frame(at: time, size: CGSize(width: 100, height: 80), pointer: nil)
            var bytes = [UInt8](repeating: 0, count: 100 * 80 * 4)
            context.render(frame, toBitmap: &bytes, rowBytes: 400, bounds: frame.extent, format: .RGBA8, colorSpace: nil)
            return bytes.filter { $0 != 0 }.count
        }
        let first = try ink(0)
        XCTAssertLessThan(try ink(1), first)
        XCTAssertThrowsError(try ink(2))
        XCTAssertEqual(try ink(0), first)
    }

    func testPropertyEditsRebuildStaticSubsetAndRejectMissingCharacters() throws {
        let scene = try SceneComposition(archive: fixture())
        // Even previously unseen glyphs must come from the pinned descriptor.
        try FileManager.default.removeItem(at: root.appendingPathComponent(path))
        let context = CIContext()
        func image() throws -> [UInt8] {
            let frame = try scene.frame(at: 0, size: CGSize(width: 100, height: 80), pointer: nil)
            var bytes = [UInt8](repeating: 0, count: 100 * 80 * 4)
            context.render(frame, toBitmap: &bytes, rowBytes: 400, bounds: frame.extent, format: .RGBA8, colorSpace: nil)
            return bytes
        }
        let initial = try image()
        try scene.update(properties: ["label": "B"])
        let changed = try image()
        XCTAssertGreaterThan(initial.filter { $0 != 0 }.count, changed.filter { $0 != 0 }.count)
        XCTAssertThrowsError(try scene.update(properties: ["label": "Z"]))
        XCTAssertEqual(try image(), changed)
        try scene.update(properties: [:])
        XCTAssertEqual(try image(), initial)
    }

    func testMalformedOrUnsupportedInputIsRejected() throws {
        func rejects(_ edit: (inout [String: Data]) -> Void) throws {
            let reader = try fixture(mutate: edit).labelFont(at: path)
            XCTAssertThrowsError(try reader.subset(for: "C", maximumSize: 8192))
        }
        try rejects { $0["glyf"]?.set16(84, 3) } // C points to itself
        try rejects { $0["glyf"]?.set16(16, 0x09ff) } // run exceeds point count
        try rejects { $0["loca"]?.set32(8, 9999) }
        try rejects { $0["cmap"]?.set16(40, 65534) }
        try rejects { $0["OS/2"]?.set16(8, 256) }
        try rejects { $0["GSUB"] = self.words([1, 0, 10, 10, 10, 1, 0x6c69, 0x6761, 8]) }
        let archive = try fixture()
        let reader = try archive.labelFont(at: path)
        for text in ["A\u{301}", "🐈", "ع", "Z", "A\nB"] {
            XCTAssertThrowsError(try reader.subset(for: text, maximumSize: 8192))
        }
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("fonts/link.ttf").path,
                                                   withDestinationPath: "fixture.ttf")
        XCTAssertThrowsError(try archive.labelFont(at: "fonts/link.ttf"))
        XCTAssertThrowsError(try archive.labelFont(at: "fonts/../fixture.ttf"))
    }

    func testPackageRangeCannotExtendToBytesAfterTheFont() throws {
        _ = try fixture()
        let loose = try FileHandle(forReadingFrom: root.appendingPathComponent(path))
        defer { try? loose.close() }
        var prefix = try XCTUnwrap(loose.read(upToCount: 4096))
        let size = 9 * 1024 * 1024
        let scene = root.appendingPathComponent("scene.pkg")
        func little(_ value: Int) -> Data {
            withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) }
        }
        func write() throws -> SceneArchive {
            var pkg = little(8) + Data("PKGV0024".utf8) + little(1)
            pkg += little(path.utf8.count) + Data(path.utf8) + little(0) + little(size)
            try (pkg + prefix).write(to: scene, options: .atomic)
            let handle = try FileHandle(forWritingTo: scene)
            defer { try? handle.close() }
            try handle.truncate(atOffset: UInt64(pkg.count + size + 8192))
            return try SceneArchive(manifestURL: scene)
        }
        let archive = try write()
        let reader = try archive.labelFont(at: path)
        XCTAssertEqual(reader.bytesRead, 65_536 - (28 + path.utf8.count))
        XCTAssertThrowsError(try archive.fontData(at: path))
        let recordCount = try prefix.u16(4)
        for i in 0..<recordCount {
            let offset = 12 + 16 * i
            if String(decoding: prefix[offset..<(offset + 4)], as: UTF8.self) == "glyf" {
                prefix.set32(offset + 8, UInt32(size))
            }
        }
        let replaced = try write()
        let badReader = try replaced.labelFont(at: path)
        XCTAssertThrowsError(try badReader.subset(for: "C", maximumSize: 8192))
        let output = try reader.subset(for: "C", maximumSize: 8192)
        XCTAssertEqual(output.fontChecksum(), 0xb1b0afba)
    }

    func testAliasedFontSharesTheSameReadLimit() throws {
        let archive = try fixture { tables in
            tables["glyf"] = Data(repeating: 0xff, count: 131_072)
            tables["loca"] = self.words([0, 0, 0, 0, 2, 0, 2, 0, 2, 0])
        }
        let alias = "fonts/alias.ttf"
        try FileManager.default.linkItem(at: root.appendingPathComponent(path), to: root.appendingPathComponent(alias))
        let resources = SceneResources(archive)
        for _ in 0...64 { XCTAssertThrowsError(try resources.font(path, pointSize: 14, text: "A")) }
        XCTAssertThrowsError(try resources.font(alias, pointSize: 18, text: "A")) {
            XCTAssertEqual($0 as? SceneInputError, .limitExceeded("font reads"))
        }
    }

    func testFailedSubsetAttemptsShareThePinnedReadBudget() throws {
        let reader = try fixture { tables in
            tables["glyf"] = Data(repeating: 0xff, count: 131_072)
            tables["loca"] = self.words([0, 0, 0, 0, 2, 0, 2, 0, 2, 0])
        }.labelFont(at: path)
        for _ in 0...64 { XCTAssertThrowsError(try reader.subset(for: "A", maximumSize: 8192)) }
        XCTAssertLessThanOrEqual(reader.bytesRead, 8 * 1024 * 1024)
        XCTAssertThrowsError(try reader.subset(for: "A", maximumSize: 8192)) {
            XCTAssertEqual($0 as? SceneInputError, .limitExceeded("font reads"))
        }
    }
}

private extension SceneArchive {
    func labelFont(at path: String) throws -> SceneLabelFont {
        guard case .label(let reader) = try drawingFont(at: path) else {
            throw SceneInputError.malformed("test font fixture")
        }
        return reader
    }
}
