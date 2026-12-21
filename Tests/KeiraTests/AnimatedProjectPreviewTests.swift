import AppKit
import SwiftUI
import XCTest
@testable import Keira

final class AnimatedProjectPreviewTests: XCTestCase {
    func testFallbackRequestExpiresWhenTheSameProjectGetsArtworkOrChangesSource() throws {
        let root = URL(fileURLWithPath: "/tmp/project", isDirectory: true)
        func request(kind: WallpaperKind = .video, entry: String = "first.mov",
                     preview: URL? = nil) -> ProjectPreviewFallbackRequestID? {
            let project = WallpaperProject(
                id: "same", directoryURL: root, title: "Same", kind: kind,
                entryURL: root.appendingPathComponent(entry), previewURL: preview
            )
            return ProjectPreviewFallbackRequestID(project: project, contentRevision: 1)
        }

        let pending = try XCTUnwrap(request())
        XCTAssertEqual(pending, request())
        XCTAssertNil(request(preview: root.appendingPathComponent("preview.gif")))
        XCTAssertNil(request(kind: .image, entry: "still.jpg"))
        XCTAssertNotEqual(pending, request(entry: "second.mov"))
        XCTAssertNotEqual(pending, request(kind: .web))
    }

    func testGIFPreviewUsesAnimatedPresentationPathCaseInsensitively() {
        XCTAssertTrue(
            ProjectPreviewAnimationPolicy.supportsAnimation(
                at: URL(fileURLWithPath: "/tmp/preview.GIF")
            )
        )
        XCTAssertFalse(
            ProjectPreviewAnimationPolicy.supportsAnimation(
                at: URL(fileURLWithPath: "/tmp/preview.jpg")
            )
        )
    }

    @MainActor
    func testAnimatedPreviewImageViewEnablesAppKitFrameAnimation() {
        let imageView = AnimatedProjectPreviewImageView()

        XCTAssertTrue(imageView.animates)
        XCTAssertEqual(imageView.imageScaling, .scaleProportionallyUpOrDown)
        XCTAssertNil(imageView.hitTest(.zero))
    }

    @MainActor
    func testAnimatedPreviewAspectFillsAShrinkingSwiftUIProposal() throws {
        let sourceURL = try makeGIF(width: 640, height: 320)
        defer { try? FileManager.default.removeItem(at: sourceURL) }

        let hostingView = NSHostingView(
            rootView: AnimatedProjectPreview(sourceURL: sourceURL)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 320, height: 320)
        hostingView.layoutSubtreeIfNeeded()

        let imageView = try XCTUnwrap(
            firstDescendant(of: AnimatedProjectPreviewImageView.self, in: hostingView)
        )
        XCTAssertEqual(imageView.frame.origin.x, -160, accuracy: 0.5)
        XCTAssertEqual(imageView.frame.size.width, 640, accuracy: 0.5)
        XCTAssertEqual(imageView.frame.size.height, 320, accuracy: 0.5)

        hostingView.frame.size = NSSize(width: 128, height: 128)
        hostingView.layoutSubtreeIfNeeded()

        XCTAssertEqual(imageView.frame.origin.x, -64, accuracy: 0.5)
        XCTAssertEqual(imageView.frame.size.width, 256, accuracy: 0.5)
        XCTAssertEqual(imageView.frame.size.height, 128, accuracy: 0.5)
    }

    @MainActor
    func testWideStillDoesNotMoveTheAnimatedPreviewOutsideItsViewport() throws {
        let url = try makeGIF(width: 640, height: 320)
        defer { try? FileManager.default.removeItem(at: url) }
        let project = WallpaperProject(id: "wide", directoryURL: url.deletingLastPathComponent(),
                                       title: "Wide", kind: .scene, previewURL: url)
        let continuity = ProjectPreviewContinuity()
        continuity.retain(try makeImage(color: .blue, width: 120, height: 480),
                          sourceURL: url.deletingLastPathComponent().appendingPathComponent("previous.png"),
                          quality: .high)
        let policy = ProjectPreviewLoadingPolicy(
            permitsHighResolution: true, permitsAnimatedMount: true, pausesAnimatedPlayback: false,
            mountsAnimatedPreviewSynchronously: true, animatedMountDelayMilliseconds: 0
        )
        let host = NSHostingView(rootView: ProjectPreview(
            project: project, retentionPolicy: .pinned, loadingPolicy: policy, continuity: continuity
        ).frame(width: 200, height: 200))
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        host.layoutSubtreeIfNeeded()
        let preview = try XCTUnwrap(firstDescendant(of: CrossfadingAnimatedProjectPreviewView.self, in: host))
        XCTAssertEqual(preview.convert(preview.bounds, to: host), host.bounds)
        let image = try XCTUnwrap(firstDescendant(of: AnimatedProjectPreviewImageView.self, in: preview))
        XCTAssertEqual(image.convert(image.bounds, to: host), CGRect(x: -100, y: 0, width: 400, height: 200))
    }

    @MainActor
    func testFailedGIFReplacementClearsTheOutgoingAnimation() throws {
        let first = try makeGIF()
        defer { try? FileManager.default.removeItem(at: first) }
        let preview = CrossfadingAnimatedProjectPreviewView()
        preview.setSourceURL(first, kind: .scene, animated: false)
        XCTAssertEqual(preview.sourceURL, first)
        preview.setSourceURL(first.appendingPathExtension("missing.gif"), kind: .scene, animated: true)
        XCTAssertNil(preview.sourceURL)
        XCTAssertTrue(preview.subviews.isEmpty)
    }

    @MainActor
    func testStillPreviewAspectFillsAndClipsSquareSurface() throws {
        let sourceURL = URL(fileURLWithPath: "/tmp/portrait-preview.jpg")
        let previewView = CrossfadingAnimatedProjectPreviewView()
        previewView.frame = NSRect(x: 0, y: 0, width: 200, height: 200)
        previewView.setImage(
            try makeImage(color: .systemBlue, width: 200, height: 400),
            sourceURL: sourceURL,
            kind: .image,
            animated: false
        )
        previewView.layoutSubtreeIfNeeded()

        let imageView = try XCTUnwrap(
            firstDescendant(of: AnimatedProjectPreviewImageView.self, in: previewView)
        )
        XCTAssertEqual(imageView.frame.origin.y, -100, accuracy: 0.5)
        XCTAssertEqual(imageView.frame.size.width, 200, accuracy: 0.5)
        XCTAssertEqual(imageView.frame.size.height, 400, accuracy: 0.5)
        XCTAssertEqual(imageView.superview?.layer?.masksToBounds, true)
    }

    @MainActor
    func testAnimatedPreviewCrossfadeKeepsOutgoingGIFAlive() throws {
        let firstURL = try makeGIF()
        let secondURL = try makeGIF()
        defer {
            try? FileManager.default.removeItem(at: firstURL)
            try? FileManager.default.removeItem(at: secondURL)
        }

        let previewView = CrossfadingAnimatedProjectPreviewView()
        previewView.frame = NSRect(x: 0, y: 0, width: 320, height: 320)
        previewView.setSourceURL(firstURL, kind: .scene, animated: false)
        previewView.setSourceURL(secondURL, kind: .video, animated: true)
        previewView.layoutSubtreeIfNeeded()

        let imageViews = descendants(
            of: AnimatedProjectPreviewImageView.self,
            in: previewView
        )
        XCTAssertEqual(imageViews.count, 2)
        XCTAssertEqual(Set(imageViews.compactMap(\.sourceURL)), Set([firstURL, secondURL]))
        XCTAssertTrue(imageViews.allSatisfy(\.animates))
        XCTAssertEqual(previewView.sourceURL, secondURL)

        previewView.stopAnimating()
    }

    @MainActor
    func testAnimatedPreviewCanPauseWithoutReplacingOrReloadingItsImage() throws {
        let sourceURL = try makeGIF()
        defer { try? FileManager.default.removeItem(at: sourceURL) }

        let previewView = CrossfadingAnimatedProjectPreviewView()
        previewView.setSourceURL(sourceURL, kind: .scene, animated: false)
        let imageView = try XCTUnwrap(
            firstDescendant(of: AnimatedProjectPreviewImageView.self, in: previewView)
        )
        let originalImage = try XCTUnwrap(imageView.image)

        previewView.setAnimatedPlaybackPaused(true)
        XCTAssertFalse(imageView.animates)
        XCTAssertEqual(imageView.sourceURL, sourceURL)
        XCTAssertTrue(imageView.image === originalImage)

        previewView.setAnimatedPlaybackPaused(false)
        XCTAssertTrue(imageView.animates)
        XCTAssertEqual(imageView.sourceURL, sourceURL)
        XCTAssertTrue(imageView.image === originalImage)

        previewView.stopAnimating()
    }

    @MainActor
    func testAnimatedPreviewUsesAdaptiveWindowBackgroundWithoutKindGradient() throws {
        let sourceURL = try makeGIF()
        defer { try? FileManager.default.removeItem(at: sourceURL) }

        let darkAppearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let previewView = CrossfadingAnimatedProjectPreviewView()
        previewView.appearance = darkAppearance
        previewView.frame = NSRect(x: 0, y: 0, width: 320, height: 320)
        previewView.setSourceURL(sourceURL, kind: .video, animated: false)
        previewView.layoutSubtreeIfNeeded()

        let imageView = try XCTUnwrap(
            firstDescendant(of: AnimatedProjectPreviewImageView.self, in: previewView)
        )
        let backingView = try XCTUnwrap(imageView.superview)
        XCTAssertFalse(
            backingView.layer?.sublayers?.contains { $0 is CAGradientLayer } ?? false,
            "Animated previews must not restore the pink/purple kind gradient"
        )

        let darkBackground = try XCTUnwrap(backingView.layer?.backgroundColor)
        XCTAssertEqual(
            darkBackground,
            resolvedWindowBackgroundColor(for: darkAppearance)
        )

        let lightAppearance = try XCTUnwrap(NSAppearance(named: .aqua))
        previewView.appearance = lightAppearance
        backingView.viewDidChangeEffectiveAppearance()

        let lightBackground = try XCTUnwrap(backingView.layer?.backgroundColor)
        XCTAssertEqual(
            lightBackground,
            resolvedWindowBackgroundColor(for: lightAppearance)
        )
        XCTAssertNotEqual(lightBackground, darkBackground)

        previewView.stopAnimating()
    }

    @MainActor
    func testStillCrossfadeDoesNotCompositeTheKindGradient() throws {
        let firstURL = URL(fileURLWithPath: "/tmp/first-preview.jpg")
        let secondURL = URL(fileURLWithPath: "/tmp/second-preview.jpg")
        let previewView = CrossfadingAnimatedProjectPreviewView()
        previewView.frame = NSRect(x: 0, y: 0, width: 320, height: 320)

        previewView.setImage(
            try makeImage(color: .systemBlue),
            sourceURL: firstURL,
            kind: .scene,
            animated: false
        )
        previewView.setImage(
            try makeImage(color: .systemGreen),
            sourceURL: secondURL,
            kind: .video,
            animated: true
        )
        previewView.layoutSubtreeIfNeeded()

        let imageViews = descendants(
            of: AnimatedProjectPreviewImageView.self,
            in: previewView
        )
        XCTAssertEqual(imageViews.count, 2)
        XCTAssertTrue(imageViews.allSatisfy { !$0.animates })
        XCTAssertTrue(
            imageViews.allSatisfy { imageView in
                imageView.superview?.layer?.sublayers?.isEmpty != false
            },
            "Static fade layers must not contain the pink/purple kind gradient"
        )

        previewView.stopAnimating()
    }

    @MainActor
    func testAnimatedToStillCrossfadeKeepsTheLiveGIFUntilTheStillArrives() throws {
        let animatedURL = try makeGIF()
        let stillURL = URL(fileURLWithPath: "/tmp/still-preview.jpg")
        defer { try? FileManager.default.removeItem(at: animatedURL) }

        let previewView = CrossfadingAnimatedProjectPreviewView()
        previewView.frame = NSRect(x: 0, y: 0, width: 320, height: 320)
        previewView.setSourceURL(animatedURL, kind: .scene, animated: false)
        previewView.setImage(
            try makeImage(color: .systemGreen),
            sourceURL: stillURL,
            kind: .video,
            animated: true
        )
        previewView.layoutSubtreeIfNeeded()

        let imageViews = descendants(
            of: AnimatedProjectPreviewImageView.self,
            in: previewView
        )
        XCTAssertEqual(imageViews.count, 2)
        XCTAssertEqual(imageViews.filter(\.animates).map(\.sourceURL), [animatedURL])
        XCTAssertEqual(imageViews.filter { !$0.animates }.map(\.sourceURL), [stillURL])

        previewView.stopAnimating()
    }

    private func makeGIF(width: Int = 320, height: Int = 320) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Keira-AnimatedPreview-\(UUID().uuidString).gif")
        let representation = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        let data = try XCTUnwrap(representation.representation(using: .gif, properties: [:]))
        try data.write(to: url)
        return url
    }

    private func makeImage(
        color: NSColor,
        width: Int = 320,
        height: Int = 320
    ) throws -> CGImage {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private func resolvedWindowBackgroundColor(for appearance: NSAppearance) -> CGColor {
        var color = NSColor.windowBackgroundColor.cgColor
        appearance.performAsCurrentDrawingAppearance {
            color = NSColor.windowBackgroundColor.cgColor
        }
        return color
    }

    @MainActor
    private func firstDescendant<View: NSView>(
        of type: View.Type,
        in root: NSView
    ) -> View? {
        if let match = root as? View { return match }
        for subview in root.subviews {
            if let match = firstDescendant(of: type, in: subview) {
                return match
            }
        }
        return nil
    }

    @MainActor
    private func descendants<View: NSView>(of type: View.Type, in root: NSView) -> [View] {
        var matches = root.subviews.compactMap { $0 as? View }
        for subview in root.subviews {
            matches.append(contentsOf: descendants(of: type, in: subview))
        }
        return matches
    }
}
