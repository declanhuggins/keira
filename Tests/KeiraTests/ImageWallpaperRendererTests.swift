import AppKit
import XCTest
@testable import Keira

@MainActor
final class ImageWallpaperRendererTests: XCTestCase {
    func testHEICContainerDecodesAsStillImageWallpaper() throws {
        try withTemporaryDirectory { root in
            let imageURL = root.appendingPathComponent("dynamic.heic")
            try Self.tinyPNGData().write(to: imageURL)

            let decoded = try XCTUnwrap(ImageWallpaperDecoder.decode(url: imageURL))

            XCTAssertFalse(decoded.animates)
            XCTAssertEqual(Int(decoded.image.size.width), 1)
            XCTAssertEqual(Int(decoded.image.size.height), 1)
        }
    }

    func testOrdinaryImagePreservesExistingAnimationPolicy() throws {
        try withTemporaryDirectory { root in
            let imageURL = root.appendingPathComponent("wallpaper.png")
            try Self.tinyPNGData().write(to: imageURL)

            let decoded = try XCTUnwrap(ImageWallpaperDecoder.decode(url: imageURL))

            XCTAssertTrue(decoded.animates)
        }
    }

    func testRendererFreezesHEICImageViewAnimation() throws {
        try withTemporaryDirectory { root in
            let imageURL = root.appendingPathComponent("dynamic.heic")
            try Self.tinyPNGData().write(to: imageURL)

            let renderer = try ImageWallpaperRenderer(url: imageURL, scaling: .fill)
            let imageView = try XCTUnwrap((renderer.view as? ImageWallpaperView)?.imageView)

            XCTAssertFalse(imageView.animates)
            XCTAssertNotNil(imageView.image)
        }
    }

    func testImageWallpaperViewUsesAspectFillForFillScaling() throws {
        try withTemporaryDirectory { root in
            let imageURL = root.appendingPathComponent("wallpaper.png")
            try Self.tinyPNGData().write(to: imageURL)
            let decoded = try XCTUnwrap(ImageWallpaperDecoder.decode(url: imageURL))
            let view = ImageWallpaperView(decodedImage: decoded)

            view.frame = CGRect(x: 0, y: 0, width: 1_000, height: 500)
            view.scaling = .fill
            view.layoutSubtreeIfNeeded()

            XCTAssertEqual(view.imageView.frame.minX, 0, accuracy: 0.001)
            XCTAssertEqual(view.imageView.frame.minY, -250, accuracy: 0.001)
            XCTAssertEqual(view.imageView.frame.width, 1_000, accuracy: 0.001)
            XCTAssertEqual(view.imageView.frame.height, 1_000, accuracy: 0.001)
        }
    }

    func testImageWallpaperViewUsesAspectFitForFitScaling() throws {
        try withTemporaryDirectory { root in
            let imageURL = root.appendingPathComponent("wallpaper.png")
            try Self.tinyPNGData().write(to: imageURL)
            let decoded = try XCTUnwrap(ImageWallpaperDecoder.decode(url: imageURL))
            let view = ImageWallpaperView(decodedImage: decoded)

            view.frame = CGRect(x: 0, y: 0, width: 1_000, height: 500)
            view.scaling = .fit
            view.layoutSubtreeIfNeeded()

            XCTAssertEqual(view.imageView.frame.minX, 250, accuracy: 0.001)
            XCTAssertEqual(view.imageView.frame.minY, 0, accuracy: 0.001)
            XCTAssertEqual(view.imageView.frame.width, 500, accuracy: 0.001)
            XCTAssertEqual(view.imageView.frame.height, 500, accuracy: 0.001)
        }
    }

    func testImageWallpaperViewFreeScalingPreservesEntireCanvasBeforeFraming() throws {
        try withTemporaryDirectory { root in
            let imageURL = root.appendingPathComponent("wallpaper.png")
            try Self.tinyPNGData().write(to: imageURL)
            let decoded = try XCTUnwrap(ImageWallpaperDecoder.decode(url: imageURL))
            let view = ImageWallpaperView(decodedImage: decoded)

            view.frame = CGRect(x: 0, y: 0, width: 1_000, height: 500)
            view.scaling = .free
            view.layoutSubtreeIfNeeded()

            XCTAssertEqual(view.imageView.frame.minX, 250, accuracy: 0.001)
            XCTAssertEqual(view.imageView.frame.minY, 0, accuracy: 0.001)
            XCTAssertEqual(view.imageView.frame.width, 500, accuracy: 0.001)
            XCTAssertEqual(view.imageView.frame.height, 500, accuracy: 0.001)
        }
    }

    private nonisolated static func tinyPNGData() throws -> Data {
        try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        ))
    }
}
