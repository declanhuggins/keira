import AppKit
import SwiftUI
import XCTest
@testable import Keira

@MainActor
final class ResettableSliderTests: XCTestCase {
    func testSecondClickInvokesResetInsteadOfMovingSliderAgain() throws {
        let slider = DoubleClickResetNSSlider()
        slider.doubleValue = 0.8
        var resetCount = 0
        slider.onDoubleClickReset = { slider in
            resetCount += 1
            slider.doubleValue = 0.5
        }
        let event = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 1,
                clickCount: 2,
                pressure: 1
            )
        )

        slider.mouseDown(with: event)

        XCTAssertEqual(resetCount, 1)
        XCTAssertEqual(slider.doubleValue, 0.5)
    }
}

extension ResettableSliderTests {
    func testRateDragCoalescesIntermediateEventsAndCommitsRelease() throws {
        var model = WallpaperPresentation.default
        var samples: [Double] = []
        let binding = Binding<WallpaperPresentation>(get: { model }, set: {
            model = $0
            samples.append(model.playbackRate)
        })
        let editor = WallpaperPresentationEditor(presentation: binding, projectKind: .scene)
        try withFramingControls(editor, expectedCount: 2) { controls, drag in
            let speed = controls[1]
            try drag(speed, 1, 1)
            XCTAssertEqual(samples.count, 2)
            XCTAssertEqual(model.playbackRate, 2, accuracy: 0.001)
            try drag(speed, 0, 1)
            XCTAssertEqual(model.playbackRate, 0.25, accuracy: 0.001)
            try drag(speed, 0.5, 2)
            XCTAssertEqual(model.playbackRate, 1)
        }
    }

    func testSuccessiveFramingDragsKeepSiblingValues() throws {
        var model = WallpaperPresentation(scaling: .free)
        var samples: [WallpaperPresentation] = []
        let binding = Binding<WallpaperPresentation>(get: { model }, set: {
            model = $0
            samples.append($0)
        })
        let editor = WallpaperPresentationEditor(presentation: binding, projectKind: .image)
        try withFramingControls(editor) { controls, drag in
            try drag(controls[0], 0.75, 1)
            let horizontal = model.horizontalPosition
            XCTAssertGreaterThan(horizontal, 0.3)
            try drag(controls[1], 0.25, 1)
            let vertical = model.verticalPosition
            XCTAssertLessThan(vertical, -0.3)
            try drag(controls[2], 0.65, 1)
            XCTAssertGreaterThan(model.zoom, 2)
            XCTAssertEqual(model.horizontalPosition, horizontal)
            XCTAssertEqual(model.verticalPosition, vertical)
            XCTAssertGreaterThan(samples.count, 3)
            XCTAssertEqual(controls[0].doubleValue, horizontal)
            XCTAssertEqual(controls[1].doubleValue, vertical)
            // AppKit routes a second press to the control that got the first.
            try drag(controls[2], 0.2, 2)
            XCTAssertLessThan(model.zoom, 0.95)
            XCTAssertEqual(model.horizontalPosition, horizontal)
            XCTAssertEqual(model.verticalPosition, vertical)
            XCTAssertEqual(controls[2].doubleValue, model.zoom)
            try drag(controls[2], 0.5, 2)
            XCTAssertEqual(model.zoom, 1)
        }
    }

    func testInspectorDragMovesCanvasByFullViewportPercentageAfterRelease() throws {
        try withTemporaryDirectory { root in
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = WallpaperStore(
                settings: UserSettings(defaults: defaults),
                screenSaverHandoff: ScreenSaverHandoffWriter(fileURL: root.appendingPathComponent("saver")),
                startsAutomatically: false,
                cacheNetworkPreferences: CacheNetworkPreferences(defaults: defaults),
                propertyPersistence: .init(fileURL: root.appendingPathComponent("properties")),
                presentationPersistence: .init(fileURL: root.appendingPathComponent("framing")),
                applicationRulesPersistence: .init(fileURL: root.appendingPathComponent("rules")),
                favoritesPersistence: .init(fileURL: root.appendingPathComponent("favorites")),
                hiddenPersistence: .init(fileURL: root.appendingPathComponent("hidden")),
                playlistPersistence: .init(fileURL: root.appendingPathComponent("playlists"))
            )
            let url = root.appendingPathComponent("test.tiff")
            let image = NSImage(size: NSSize(width: 200, height: 100), flipped: false) { rect in
                NSColor.white.setFill()
                rect.fill()
                return true
            }
            try XCTUnwrap(image.tiffRepresentation).write(to: url)
            let project = WallpaperProject(id: "slidertest", directoryURL: root, title: "Test", kind: .image, entryURL: url)
            store.setPresentation(.init(scaling: .free), for: project)
            var model: WallpaperPresentation { store.presentation(for: project) }
            let viewport = RendererHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
            let output = NSWindow(contentRect: viewport.bounds, styleMask: .borderless, backing: .buffered, defer: false)
            output.contentView = viewport
            output.alphaValue = 0
            output.orderFront(nil)
            defer { output.orderOut(nil) }
            let renderer = try ImageWallpaperRenderer(url: url, scaling: .free)
            viewport.install(renderer, playing: true, presentation: model)
            let editor = ScrollView { WallpaperPropertiesSection(store: store, project: project) }
            @MainActor func checkFrame(_ expected: Range<Int>) throws {
                viewport.applyPresentation(model)
                viewport.layoutSubtreeIfNeeded()
                let layer = try XCTUnwrap(viewport.layer)
                let buffer = try XCTUnwrap(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8,
                    bytesPerRow: 800, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                output.displayIfNeeded()
                CATransaction.flush()
                layer.render(in: buffer)
                let bytes = try XCTUnwrap(buffer.data).assumingMemoryBound(to: UInt8.self)
                let lit = (0..<200).filter { bytes[50 * 800 + 4 * $0] > 100 }
                XCTAssertEqual(lit, Array(expected))
            }
            try withFramingControls(editor) { controls, drag in
                try checkFrame(0..<200)
                for position in [0.5, 1.0, -0.5, -1.0, 0.0] {
                    try drag(controls[0], (position + 1) / 2, 1)
                    XCTAssertEqual(model.horizontalPosition, position, accuracy: 0.001)
                    XCTAssertEqual(controls[0].doubleValue, position, accuracy: 0.001)
                    let shift = Int(position * 200)
                    let visible = max(0, shift)..<min(200, 200 + shift)
                    try checkFrame(visible)
                    // A repeat layout must not subtract the previous pan.
                    try checkFrame(visible)
                    let canvas = try XCTUnwrap(renderer.view.layer)
                    let frame = try XCTUnwrap(viewport.layer).convert(canvas.bounds, from: canvas)
                    XCTAssertEqual(frame.minX, CGFloat(shift), accuracy: 0.001)
                    XCTAssertEqual(frame.maxX, CGFloat(200 + shift), accuracy: 0.001)
                }
            }
        }
    }

    private func withFramingControls<Editor: View>(
        _ editor: Editor,
        expectedCount: Int = 3,
        test: ([NSSlider], (NSSlider, CGFloat, Int) throws -> Void) throws -> Void
    ) throws {
        let app = NSApplication.shared
        let host = NSHostingView(rootView: editor.frame(width: 320, height: 500))
        let window = NSWindow(contentRect: NSRect(x: -15000, y: -15000, width: 320, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        func sliders(_ view: NSView) -> [DoubleClickResetNSSlider] {
            if let slider = view as? DoubleClickResetNSSlider { return [slider] }
            return view.subviews.flatMap { sliders($0) }
        }
        let controls = sliders(host).sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        XCTAssertEqual(controls.count, expectedCount)
        guard controls.count == expectedCount else { return }

        func drag(_ slider: NSSlider, to fraction: CGFloat, clickCount: Int = 1) throws {
            let cell = try XCTUnwrap(slider.cell as? NSSliderCell)
            let radius = cell.knobRect(flipped: slider.isFlipped).width / 2
            let rect = slider.convert(slider.bounds.insetBy(dx: radius, dy: 0), to: nil)
            func event(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: rect.minX + rect.width * x, y: rect.midY),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: clickCount,
                    pressure: type == .leftMouseUp ? 0 : 1
                ))
            }
            app.postEvent(try event(.leftMouseUp, fraction), atStart: true)
            app.postEvent(try event(.leftMouseDragged, fraction), atStart: true)
            app.postEvent(try event(.leftMouseDragged, (fraction + 0.5) / 2), atStart: true)
            app.postEvent(try event(.leftMouseDown, 0.5), atStart: true)
            let down = try XCTUnwrap(app.nextEvent(matching: .leftMouseDown, until: .distantPast,
                                                   inMode: .default, dequeue: true))
            app.sendEvent(down)
            host.layoutSubtreeIfNeeded()
        }
        try test(controls, drag)
    }
}
