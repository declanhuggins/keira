import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Keira

@MainActor
final class AppleDynamicPictureTests: XCTestCase {
    private func plist(_ payload: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0)
    }

    func testAppleNamesIgnoreTranslationsEvenWhenAWorkshopTitleMatches() async throws {
        let url = URL(fileURLWithPath: "/example")
        let apple = WallpaperProject(id: "macos-picture:catalina", directoryURL: url,
                                     title: "Catalina", kind: .image, sourceHint: .macOS)
        let other = WallpaperProject(id: "other", directoryURL: url, title: apple.title, kind: .image)
        let index = WallpaperTitleIndex()
        await index.update(titles: [other.title], configuration: .init(target: "en", revision: 1),
                           translate: { _ in "cow pat" }, onChange: {})?.value
        XCTAssertEqual(apple.displayTitle(translations: index.translations), "Catalina")
        XCTAssertFalse(index.matches(apple, query: "cow pat"))
        XCTAssertTrue(index.matches(apple, query: "Catalina"))
        XCTAssertTrue(index.matches(other, query: "cow pat"))
    }

    func testDaylightCycleAndFixedFramesFollowMetadataNotFileOrder() throws {
        let solar = try XCTUnwrap(AppleDynamicPicture(key: "solar", data: plist([
            "si": [["i": 3, "a": 0, "z": 90], ["i": 2, "a": 75, "z": 180],
                   ["i": 0, "a": 0, "z": 270], ["i": 1, "a": -60, "z": 0]]
        ]), count: 4))
        XCTAssertEqual([0.0, 0.25, 0.5, 0.75, 0.99].map {
            solar.index(mode: .automatic, isDark: true, fraction: $0)
        }, [1, 3, 2, 0, 1])
        XCTAssertEqual(solar.index(mode: .system, isDark: false, fraction: 0), 2)
        XCTAssertEqual(solar.index(mode: .dark, isDark: false, fraction: 0.5), 1)

        let timed = try XCTUnwrap(AppleDynamicPicture(key: "h24", data: plist([
            "ap": ["l": 1, "d": 2],
            "ti": [["i": 0, "t": 0.25], ["i": 1, "t": 0.4], ["i": 2, "t": 0.8]]
        ]), count: 3))
        XCTAssertEqual(timed.index(mode: .automatic, isDark: false, fraction: 0.24), 2)
        XCTAssertEqual(timed.index(mode: .automatic, isDark: true, fraction: 0.25), 0)
        XCTAssertEqual(timed.index(mode: .system, isDark: true, fraction: 0.25), 2)
        XCTAssertEqual(timed.index(mode: .light, isDark: true, fraction: 0.25), 1)
    }

    func testInvalidMetadataFallsBackAndOldSettingsDefaultToAutomatic() throws {
        XCTAssertNil(AppleDynamicPicture(key: "apr", data: try plist(["l": 0, "d": 2]), count: 2))
        XCTAssertNil(AppleDynamicPicture(key: "solar", data: Data(), count: 10))
        let decoder = JSONDecoder()
        var value = try decoder.decode(WallpaperPresentation.self, from: Data("{}".utf8))
        XCTAssertEqual(value.pictureMode, .automatic)
        value.pictureMode = .dark
        XCTAssertEqual(try decoder.decode(WallpaperPresentation.self, from: JSONEncoder().encode(value)), value)
    }

    func testTwoFrameHEICDiscoveryLiveSwitchAndSystemHandoff() async throws {
        try await withTemporaryDirectory { root in
            let url = root.appendingPathComponent("iMac Blue.heic")
            try writePicture(url)
            let library = MacOSWallpaperLibrary(roots: .init(
                desktopPictures: root, idleAssets: root.appendingPathComponent("idle"), additionalMedia: []
            ))
            let project = try XCTUnwrap(library.discover().first)
            XCTAssertEqual(project.title, "iMac Blue")
            XCTAssertTrue(project.isDynamicPicture)
            XCTAssertFalse(project.hasPictureSchedule)
            let picture = try XCTUnwrap(AppleDynamicPicture.read(url))
            XCTAssertEqual(picture.index(mode: .automatic, isDark: true, fraction: 0.5), 1)
            XCTAssertEqual(picture.index(mode: .automatic, isDark: false, fraction: 0), 0)
            let renderer = try ImageWallpaperRenderer(url: url, scaling: .fill, pictureMode: .light)
            defer { renderer.stopAndRelease() }
            let view = try XCTUnwrap(renderer.view as? ImageWallpaperView)
            let initial = try XCTUnwrap(view.imageView.image)
            XCTAssertGreaterThan(try brightness(initial), 0.9)
            renderer.setPictureMode(.dark)
            let deadline = ContinuousClock.now + .seconds(3)
            while initial === view.imageView.image && ContinuousClock.now < deadline { await Task.yield() }
            XCTAssertLessThan(try brightness(XCTUnwrap(view.imageView.image)), 0.1)
            let sync = SystemWallpaperSynchronizer(cacheDirectoryURL: root.appendingPathComponent("snapshots"))
            let dark = try await sync.pictureSnapshotURL(for: url, projectID: project.id, index: 1)
            let light = try await sync.pictureSnapshotURL(for: url, projectID: project.id, index: 0)
            XCTAssertNotEqual(light, dark)
            XCTAssertLessThan(try brightness(XCTUnwrap(NSImage(contentsOf: dark))), 0.1)
            XCTAssertGreaterThan(try brightness(XCTUnwrap(NSImage(contentsOf: light))), 0.9)
        }
    }

    private func brightness(_ image: NSImage) throws -> CGFloat {
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let pixel = NSBitmapImageRep(cgImage: cg).colorAt(x: 8, y: 8)
        return try XCTUnwrap(pixel?.usingColorSpace(.deviceRGB)).redComponent
    }

    private func writePicture(_ url: URL) throws {
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.heic.identifier as CFString, 2, nil))
        let metadata = CGImageMetadataCreateMutable()
        XCTAssertTrue(CGImageMetadataRegisterNamespaceForPrefix(
            metadata, "http://ns.apple.com/namespace/1.0/" as CFString, "apple_desktop" as CFString, nil))
        let encoded = try plist(["l": 0, "d": 1]).base64EncodedString()
        XCTAssertTrue(CGImageMetadataSetValueWithPath(
            metadata, nil, "apple_desktop:apr" as CFString, encoded as CFString))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for level: CGFloat in [1, 0] {
            ctx.setFillColor(red: level, green: level, blue: level, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            CGImageDestinationAddImageAndMetadata(destination, try XCTUnwrap(ctx.makeImage()), metadata, nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}
