// SPDX-License-Identifier: MIT

import CoreText
import SceneInput
import XCTest
@testable import SceneDrawing

final class SceneCaptionTests: XCTestCase {
    func testOnlyFullGaussianThenShineSkipsTheExtraCaptionReduction() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let scene = root.appendingPathComponent("scene.json")
        try Data("{}".utf8).write(to: scene)
        let resources = try SceneResources(SceneArchive(manifestURL: scene))
        let bindings = try Bindings([:])
        func effect(_ name: String, _ passes: [Object]) throws -> LayerEffect {
            let object: Object = ["file": "effects/\(name)/effect.json", "passes": passes]
            return try XCTUnwrap(LayerEffect(object, bindings: bindings, resources: resources))
        }
        func blur(_ x: String, _ y: String) throws -> LayerEffect {
            try effect("blurprecise", [
                ["constantshadervalues": ["scale": x]],
                ["constantshadervalues": ["scale": y], "combos": ["VERTICAL": 1]]
            ])
        }
        let soft = try blur("1.33 0", "0 1.28")
        let glow = try effect("shine", Array(repeating: [:], count: 5))
        XCTAssertTrue(LayerEffect.prefilteredCaption([soft, glow], at: 0))
        XCTAssertFalse(LayerEffect.prefilteredCaption([glow, soft], at: 0))
        XCTAssertFalse(LayerEffect.prefilteredCaption([soft], at: 0))
        XCTAssertFalse(LayerEffect.prefilteredCaption([try blur("0.43 2", "2 2"), glow], at: 0))
        XCTAssertFalse(LayerEffect.prefilteredCaption([try blur("2 2", "2 0"), glow], at: 0))
    }

    func testCaptionEffectPaddingExtendsBothAxesWithoutReflow() throws {
        let track = SceneTextTrack(initial: "Day clock", script: nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        let width = Track(Vector(repeating: 55))
        let plain = try SceneCaption(track, font: font, maxWidth: width).image()
        let padded = try SceneCaption(track, font: font, maxWidth: width, padding: CGSize(width: 32, height: 12)).image()
        XCTAssertEqual(padded.extent.origin, .zero)
        XCTAssertEqual(padded.extent.width, plain.extent.width + 64)
        XCTAssertEqual(padded.extent.height, plain.extent.height + 24)
        XCTAssertThrowsError(try SceneCaption(track, font: font, padding: CGSize(width: 4096, height: 4096)))
    }

    func testSceneCaptionPaddingAcceptsUniformAndTwoAxisFormats() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let scene = root.appendingPathComponent("scene.json")
        try Data("{}".utf8).write(to: scene)
        let resources = try SceneResources(SceneArchive(manifestURL: scene))
        func label(_ value: Any, filtered: Bool = true) throws -> CGSize {
            var object: Object = ["text": "Monday", "font": "Helvetica", "padding": value]
            if filtered { object["effects"] = [["file": "effects/shine/effect.json"]] }
            let material = try Material.text(object, bindings: Bindings([:]), resources: resources)
            return material.texture.first.extent.size
        }
        let plain = try label(32, filtered: false)
        XCTAssertEqual(try label("32 32"), try label(32))
        XCTAssertEqual(try label("32 12"), CGSize(width: plain.width + 64, height: plain.height + 24))
        XCTAssertThrowsError(try label("32 -1"))
    }

    func testClockRowLimitAppliesToExplicitAndWrappedRows() throws {
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        func caption(_ value: String, rows: Int, dots: Bool = false, width: Double = 200) throws -> CGRect {
            let track = SceneTextTrack(initial: value, script: nil)
            return try SceneCaption(track, font: font, maxWidth: Track(Vector(repeating: width)),
                                    maxRows: Track(Vector(repeating: Double(rows))), ellipsis: dots).image().extent
        }
        let clock = try caption("13:43", rows: 1)
        XCTAssertEqual(try caption("13:43\nDec. 13", rows: 1), clock)
        XCTAssertEqual(try caption("13:43", rows: 1, dots: true), clock)
        XCTAssertGreaterThan(try caption("13:43\nDec. 13", rows: 1, dots: true).width, clock.width)
        XCTAssertEqual(try caption("13:43\r\nDec. 13", rows: 3).height, 2 * clock.height)
        let wrapped = try caption("One two three four\nfive", rows: 2, dots: true, width: 50)
        XCTAssertEqual(wrapped.height, 2 * clock.height)
        XCTAssertLessThanOrEqual(wrapped.width, 50)
        XCTAssertThrowsError(try caption(String(repeating: "x\n", count: 65), rows: 1))
    }

    func testConsoleTerminalBreakEndsTheLastRowWithoutMovingTheBaseline() throws {
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        func size(_ text: String, rows: Int? = nil) throws -> CGSize {
            let track = SceneTextTrack(initial: text, script: nil)
            let limit = rows.map { Track(Vector(repeating: Double($0))) }
            return try SceneCaption(track, font: font, maxRows: limit, ellipsis: true).image().extent.size
        }
        let single = try size("ready")
        XCTAssertEqual(try size("ready\n"), single)
        XCTAssertEqual(try size("ready\r\n", rows: 1), single)
        XCTAssertEqual(try size("ready\n\n"), try size("ready\nready"))
        XCTAssertEqual(try size("ready\n\nready\n").height, single.height * 3)
        XCTAssertEqual(try size("\n").height, single.height)
        XCTAssertEqual(try size(String(repeating: "ready\n", count: 64)).height, single.height * 64)
        XCTAssertThrowsError(try size(String(repeating: "ready\n", count: 65)))
    }

    func testScriptedRowCountRefreshesCachedCaption() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let property: Object = ["value": 1, "script": "export function update() { return 2; }"]
        let rows = try bindings.track(["maxrows": property], "maxrows", .white)
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        let caption = try SceneCaption(SceneTextTrack(initial: "One\nTwo\nThree", script: nil),
                                       font: font, maxRows: rows)
        let initial = try caption.image()
        try bindings.beginFrame(time: 0, canvas: .zero, size: .zero, pointer: nil)
        let current = try caption.image()
        XCTAssertEqual(current.extent.height, initial.extent.height * 2)
        XCTAssertTrue(try caption.image() === current)
    }

    func testScriptedWidthReflowsWithoutChangingTextAndCachesTheResult() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let property: Object = ["value": 500, "script": "export function update() { return 60; }"]
        let width = try bindings.track(["maxwidth": property], "maxwidth", .white)
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        let caption = try SceneCaption(SceneTextTrack(initial: "One two three four", script: nil),
                                       font: font, maxWidth: width)
        let initial = try caption.image()
        try bindings.beginFrame(time: 0, canvas: .zero, size: .zero, pointer: nil)
        let wrapped = try caption.image()
        XCTAssertGreaterThan(initial.extent.width, 60)
        XCTAssertLessThanOrEqual(wrapped.extent.width, 60)
        XCTAssertGreaterThan(wrapped.extent.height, initial.extent.height)
        XCTAssertTrue(try caption.image() === wrapped)
        XCTAssertFalse(try caption.image(horizontal: "right") === wrapped)
    }

    func testWrappedLinesShareTheExplicitNewlineLimit() throws {
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        let track = SceneTextTrack(initial: String(repeating: "字 ", count: 100), script: nil)
        XCTAssertThrowsError(try SceneCaption(track, font: font, maxWidth: Track(Vector(repeating: 20)))) { error in
            guard case SceneDrawingError.budget("text line count") = error else { return XCTFail(error.localizedDescription) }
        }
    }
}
