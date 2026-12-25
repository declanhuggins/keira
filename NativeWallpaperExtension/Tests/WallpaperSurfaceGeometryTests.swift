import QuartzCore
import AVFoundation

@main
struct WallpaperSurfaceGeometryTests {
    static func main() {
        let root = CALayer()
        WallpaperSurfaceGeometry.update(root, size: CGSize(width: 800, height: 600), scale: 1)
        let video = AVSampleBufferDisplayLayer()
        let still = CALayer()
        for child in [video, still] {
            WallpaperSurfaceGeometry.fit(child, to: root)
            root.addSublayer(child)
        }
        // A retained startup surface is reacquired at the final Retina size.
        for size in [CGSize(width: 1800, height: 1169), CGSize(width: 900, height: 1600), CGSize(width: 800, height: 600)] {
            WallpaperSurfaceGeometry.update(root, size: size, scale: 2)
            precondition(root.frame == CGRect(origin: .zero, size: size))
            precondition(root.anchorPoint == CGPoint(x: 0.5, y: 0.5))
            precondition(root.position == CGPoint(x: size.width / 2, y: size.height / 2))
            for child in [video, still] {
                precondition(child.frame == root.bounds)
                precondition(child.contentsScale == 2)
                precondition(child.superlayer === root)
            }
        }
        // Core Animation can also resize a hosted root between XPC acquires.
        root.bounds = CGRect(x: 0, y: 0, width: 1280, height: 720)
        root.layoutIfNeeded()
        for child in [video, still] {
            precondition(child.frame == root.bounds)
        }
        let validBounds = root.bounds
        WallpaperSurfaceGeometry.update(root, size: .zero, scale: 2)
        precondition(root.bounds == validBounds)
        WallpaperSurfaceGeometry.update(root, size: CGSize(width: CGFloat.infinity, height: 10), scale: 2)
        precondition(root.bounds == validBounds)
        let crop = WallpaperSurfaceGeometry.framingTransform(
            bounds: root.bounds, free: true, horizontal: 0.25, vertical: -0.5, zoom: 2, flipped: true
        )
        precondition(crop.tx == 320 && crop.ty == -360 && crop.a == -2 && crop.d == 2)
        let scene = CAMetalLayer()
        for position in [0.0, 0.25, 0.5, 0.99, 1, 1, -0.5, -1, -1, 0] {
            WallpaperSurfaceGeometry.layoutScene(scene, frame: root.bounds)
            scene.setAffineTransform(WallpaperSurfaceGeometry.framingTransform(
                bounds: root.bounds, free: true, horizontal: position, vertical: -position,
                zoom: 1, flipped: false
            ))
            precondition(abs(scene.frame.minX - root.bounds.width * position) < 0.0001)
            precondition(abs(scene.frame.minY + root.bounds.height * position) < 0.0001)
            if position == -1 { precondition(scene.frame.maxX == root.bounds.minX) }
            if position == 1 { precondition(scene.frame.minX == root.bounds.maxX) }
        }
        let reset = WallpaperSurfaceGeometry.framingTransform(
            bounds: root.bounds, free: false, horizontal: 0.25, vertical: -0.5, zoom: 2, flipped: false
        )
        precondition(reset.isIdentity)
        // An old video finishing after a Scene (or a later video startup)
        // cannot overwrite that content or invalidate the newer claim.
        var startup = WallpaperVideoStartup()
        let first = startup.begin()!
        precondition(startup.begin() == nil)
        startup.invalidate()
        precondition(!startup.finish(first))
        let second = startup.begin()!
        precondition(!startup.finish(first))
        precondition(startup.finish(second))
        precondition(!startup.finish(second))
        testLockScreenUpdateWithoutReacquire()
        testDisplayModeBackingScale()
        testChildLayoutUsesFinalGeometryAndParent()
        testFreshPublication()
        testStablePresentationRecovery()
        testHostResizeKeepsViewportOrigin()
        testPreviewAndExplicitDestinations()
        print("WallpaperSurfaceGeometryTests passed")
    }

    static func testChildLayoutUsesFinalGeometryAndParent() {
        let content = CALayer()
        WallpaperSurfaceGeometry.update(content, size: CGSize(width: 800, height: 600), scale: 1)
        let media = LayoutCachingLayer()
        WallpaperSurfaceGeometry.fit(media, to: content)
        content.addSublayer(media)
        let presentation = WallpaperPresentation(contentRoot: content)
        let finalSize = CGSize(width: 1800, height: 1169)
        WallpaperSurfaceGeometry.update(content, size: finalSize, scale: 2)
        precondition(media.cachedFrame == CGRect(origin: .zero, size: finalSize))
        precondition(media.cachedScale == 2, "Media laid out before its final backing scale")
        // Reproduce a stale renderer-owned layout cache while the public model
        // geometry is already correct. Equal-value geometry must still repair it.
        media.cachedFrame = CGRect(x: 900, y: 584.5, width: 900, height: 584.5)
        media.cachedScale = 1
        WallpaperSurfaceGeometry.update(content, size: finalSize, scale: 2)
        precondition(media.cachedFrame == CGRect(origin: .zero, size: finalSize))
        precondition(media.cachedScale == 2)
        let oldParent = presentation.hostingRoot
        let replacement = presentation.refresh()
        // Geometry repair during refresh runs while content is detached; the
        // publication path must perform another layout after final reparenting.
        WallpaperSurfaceGeometry.layoutContent(content)
        precondition(replacement !== oldParent)
        precondition(media.cachedPresentationRoot === replacement,
                     "Media layout ran before its final presentation root was attached")
        precondition(media.cachedFrame == content.bounds && media.cachedScale == 2)
    }

    final class LayoutCachingLayer: CALayer {
        var cachedFrame = CGRect.zero
        var cachedScale: CGFloat = 0
        weak var cachedPresentationRoot: CALayer?

        override func layoutSublayers() {
            super.layoutSublayers()
            cachedFrame = frame
            cachedScale = contentsScale
            cachedPresentationRoot = superlayer?.superlayer
        }
    }

    static func testDisplayModeBackingScale() {
        let retinaSize = CGSize(width: 1800, height: 1169)
        // Actual reported values on the affected Mac: CGDisplayPixelsWide is
        // 1800 too, but the current mode's backing pixels are 3600 by 2338.
        let retina = WallpaperSurfaceGeometry.displayGeometry(
            size: retinaSize, modeSize: retinaSize,
            pixelSize: CGSize(width: 3600, height: 2338)
        )!
        precondition(retina.size == retinaSize && retina.scale == 2)
        let content = CALayer()
        WallpaperSurfaceGeometry.update(content, size: retinaSize, scale: 2)
        let video = AVSampleBufferDisplayLayer()
        WallpaperSurfaceGeometry.fit(video, to: content)
        content.addSublayer(video)
        let presentation = WallpaperPresentation(contentRoot: content)
        for _ in 0..<20 {
            // Workspace wake arrives before the explicit XPC destination. The
            // fallback must never transiently downgrade a valid 2x video layer.
            precondition(WallpaperSurfaceGeometry.reconcile(
                content, request: ModeUpdate(presentationMode: "locked"), isPreview: false,
                displaySize: retina.size, displayScale: retina.scale
            ))
            _ = presentation.refresh()
            precondition(content.contentsScale == 2 && video.contentsScale == 2)
        }
        let standardSize = CGSize(width: 1920, height: 1080)
        precondition(WallpaperSurfaceGeometry.displayGeometry(
            size: standardSize, modeSize: standardSize, pixelSize: standardSize
        )?.scale == 1)
        let rotated = WallpaperSurfaceGeometry.displayGeometry(
            size: CGSize(width: 1169, height: 1800), modeSize: retinaSize,
            pixelSize: CGSize(width: 3600, height: 2338)
        )!
        precondition(rotated.size == CGSize(width: 1169, height: 1800) && rotated.scale == 2)
        for invalidModeSize in [CGSize.zero, CGSize(width: CGFloat.infinity, height: 1169)] {
            precondition(WallpaperSurfaceGeometry.displayGeometry(
                size: retinaSize, modeSize: invalidModeSize, pixelSize: CGSize(width: 3600, height: 2338)
            ) == nil)
        }
        precondition(WallpaperSurfaceGeometry.displayGeometry(
            size: retinaSize, modeSize: retinaSize, pixelSize: .zero
        ) == nil)
        precondition(WallpaperSurfaceGeometry.displayGeometry(
            size: retinaSize, modeSize: retinaSize, pixelSize: CGSize(width: 3600, height: 1169)
        ) == nil)
        // An unavailable display mode leaves the verified layer geometry intact.
        precondition(!WallpaperSurfaceGeometry.reconcile(
            content, request: nil, isPreview: false, displaySize: nil, displayScale: nil
        ))
        precondition(content.bounds.size == retinaSize && content.contentsScale == 2)
        // Explicit host destinations remain authoritative over the display mode.
        precondition(WallpaperSurfaceGeometry.reconcile(
            content, request: DestinationUpdate(destination: Destination(size: standardSize, scaleFactor: 1)),
            isPreview: false, displaySize: retina.size, displayScale: retina.scale
        ))
        precondition(content.bounds.size == standardSize && content.contentsScale == 1)
    }

    static func testFreshPublication() {
        // Cold launch must publish correct geometry before any UPDATE, wake or
        // recovery callback. Exercise independent new roots at each destination.
        for (size, scale) in [(CGSize(width: 1800, height: 1169), CGFloat(2)),
                              (CGSize(width: 1920, height: 1080), CGFloat(1)),
                              (CGSize(width: 900, height: 1600), CGFloat(2))] {
            let content = CALayer()
            WallpaperSurfaceGeometry.update(content, size: size, scale: scale)
            let presentation = WallpaperPresentation(contentRoot: content)
            let video = AVSampleBufferDisplayLayer()
            WallpaperSurfaceGeometry.fit(video, to: content)
            content.addSublayer(video)
            assertOriginAnchored(presentation.hostingRoot, size: size)
            precondition(content.frame == CGRect(origin: .zero, size: size))
            precondition(video.frame == content.bounds && video.contentsScale == scale)
            precondition(presentation.hostingRoot.sublayers?.first === content)
        }
    }

    static func testHostResizeKeepsViewportOrigin() {
        let content = CALayer()
        WallpaperSurfaceGeometry.update(content, size: CGSize(width: 900, height: 584.5), scale: 2)
        let poster = AVSampleBufferDisplayLayer()
        WallpaperSurfaceGeometry.fit(poster, to: content)
        content.addSublayer(poster)
        // The incoming Scene and the poster coexist until the first GPU copy.
        let scene = WallpaperSceneLayer()
        let pixels = CGSize(width: 1920, height: 1080)
        scene.drawableSize = pixels
        scene.scaling = "fill"
        content.addSublayer(scene)
        let presentation = WallpaperPresentation(contentRoot: content)
        // WallpaperAgent's CALayerHost enables resizesHostedContext. Its resize
        // can precede our next XPC update, so the exported coordinate origin
        // must remain fixed when the host changes only the outer bounds.
        for size in [CGSize(width: 1800, height: 1169), CGSize(width: 1920, height: 1080),
                     CGSize(width: 900, height: 584.5), CGSize(width: 1800, height: 1169)] {
            presentation.hostingRoot.bounds = CGRect(origin: .zero, size: size)
            precondition(presentation.hostingRoot.frame.origin == .zero,
                         "Host resize translated the wallpaper by half the viewport")
            precondition(content.frame == presentation.hostingRoot.bounds,
                         "The content must fill the host before another XPC update")
            precondition(poster.frame == content.bounds && poster.contentsScale == 2)
            precondition(poster.position == CGPoint(x: size.width / 2, y: size.height / 2))
            precondition(scene.frame.contains(content.bounds) && scene.drawableSize == pixels)
            precondition(abs(scene.frame.midX - content.bounds.midX) <= 0.5)
            precondition(abs(scene.frame.midY - content.bounds.midY) <= 0.5)
        }
        scene.scaling = "free"
        scene.horizontal = 0.25
        scene.zoom = 2
        scene.flipped = true
        content.sublayerTransform = CATransform3DMakeAffineTransform(WallpaperSurfaceGeometry.framingTransform(
            bounds: content.bounds, free: true, horizontal: 0.25, vertical: 0, zoom: 2, flipped: true
        ))
        presentation.hostingRoot.bounds = CGRect(x: 0, y: 0, width: 1280, height: 720)
        precondition(scene.affineTransform() == CGAffineTransform(a: -2, b: 0, c: 0, d: 2, tx: 320, ty: 0))
        precondition(CATransform3DGetAffineTransform(content.sublayerTransform) == scene.affineTransform())
        precondition(scene.drawableSize == pixels)
        content.sublayerTransform = CATransform3DIdentity
        scene.scaling = "center"
        scene.flipped = false
        WallpaperSurfaceGeometry.update(content, size: content.bounds.size, scale: 1)
        precondition(scene.frame == CGRect(x: -320, y: -180, width: 1920, height: 1080))
        precondition(poster.contentsScale == 1)
    }

    static func testLockScreenUpdateWithoutReacquire() {
        let root = CALayer()
        WallpaperSurfaceGeometry.update(root, size: CGSize(width: 800, height: 600), scale: 1)
        let video = AVSampleBufferDisplayLayer()
        WallpaperSurfaceGeometry.fit(video, to: root)
        root.addSublayer(video)
        // Model the retained, offset surface before a mode-only Lock Screen
        // update. No acquire and no renderer replacement occurs in this test.
        root.position = CGPoint(x: 900, y: 584.5)
        let request = ModeUpdate(presentationMode: "locked")
        precondition(WallpaperSurfaceGeometry.reconcile(
            root, request: request, isPreview: false,
            displaySize: CGSize(width: 1800, height: 1169), displayScale: 2
        ))
        precondition(root.frame == CGRect(x: 0, y: 0, width: 1800, height: 1169))
        precondition(video.frame == root.bounds && video.contentsScale == 2)
        precondition(root.sublayers?.first === video)
    }

    static func testStablePresentationRecovery() {
        let content = CALayer()
        WallpaperSurfaceGeometry.update(content, size: CGSize(width: 1800, height: 1169), scale: 2)
        let video = AVSampleBufferDisplayLayer()
        let still = CALayer()
        for layer in [video, still] {
            WallpaperSurfaceGeometry.fit(layer, to: content)
            content.addSublayer(layer)
        }
        let presentation = WallpaperPresentation(contentRoot: content)
        // A renderer preparing asynchronously must still be able to attach to
        // its original root after any number of presentation recoveries.
        let retainedByPresenter = content
        for index in 0..<100 {
            let old = presentation.hostingRoot
            old.transform = CATransform3DMakeTranslation(900, 584.5, 0)
            old.sublayerTransform = CATransform3DMakeScale(0.5, 0.5, 1)
            // A host can adopt a viewport while moving between displays. Even
            // without a container refresh, reconciliation must restore the
            // origin-anchored viewport while retaining screen-sized content.
            old.bounds = content.bounds
            old.position = CGPoint(x: 900, y: 584.5)
            old.masksToBounds = true
            let size = index.isMultiple(of: 2) ? CGSize(width: 1800, height: 1169) : CGSize(width: 1920, height: 1080)
            let scale: CGFloat = index.isMultiple(of: 2) ? 2 : 1
            WallpaperSurfaceGeometry.update(content, size: size, scale: scale)
            assertOriginAnchored(old, size: size)
            let root = presentation.refresh()
            precondition(root !== old && old.sublayers?.isEmpty != false)
            precondition(root.sublayers?.count == 1 && root.sublayers?.first === retainedByPresenter)
            precondition(content.sublayers?.count == 2 && content.sublayers?.first === video)
            assertOriginAnchored(root, size: size)
            precondition(content.frame == CGRect(origin: .zero, size: size))
            precondition(content.masksToBounds && video.frame == content.bounds)
            precondition(CATransform3DIsIdentity(root.transform) && CATransform3DIsIdentity(root.sublayerTransform))
            precondition(video.contentsScale == scale)
        }
        let lateLayer = CALayer()
        retainedByPresenter.addSublayer(lateLayer)
        precondition(presentation.hostingRoot.sublayers?.first?.sublayers?.last === lateLayer)
        testRecoveryLifecycle()
    }

    static func assertOriginAnchored(_ root: CALayer, size: CGSize) {
        precondition(root.bounds == CGRect(origin: .zero, size: size))
        precondition(root.position == .zero && root.frame == root.bounds)
        precondition(root.anchorPoint == .zero)
        precondition(!root.masksToBounds && root.contentsScale == 1)
        precondition(CATransform3DIsIdentity(root.transform) && CATransform3DIsIdentity(root.sublayerTransform))
    }

    static func testRecoveryLifecycle() {
        var recovery = WallpaperPresentationRecovery()
        precondition(recovery.transition(mode: "locked", activity: "suspended"))
        let startup = recovery.request(reason: "lock-during-startup")
        precondition(recovery.takeImmediate(ready: false, now: 0) == nil)
        precondition(recovery.takeSettled(revision: startup, ready: false, now: 1) == nil)
        precondition(recovery.pendingReason != nil)
        precondition(recovery.takeImmediate(ready: true, now: 2) == "lock-during-startup")
        precondition(recovery.takeSettled(revision: startup, ready: true, now: 3) == "lock-during-startup-settled")
        precondition(recovery.pendingReason == nil)
        precondition(!recovery.transition(mode: nil, activity: nil))
        precondition(recovery.transition(mode: nil, activity: "active"))
        precondition(!recovery.transition(mode: "locked", activity: "active"))

        // One surface history is shared by every XPC connection. Another
        // display/Space gets independent history and independent pending work.
        var second = WallpaperPresentationRecovery()
        precondition(second.transition(mode: "locked", activity: "active"))
        precondition(!recovery.transition(mode: "locked", activity: "active"))
        var refreshes = 0
        var latest: UInt64 = 0
        for index in 0..<100 {
            latest = recovery.request(reason: "display-\(index)")
            if recovery.takeImmediate(ready: true, now: 4 + Double(index) * 0.001) != nil { refreshes += 1 }
        }
        precondition(refreshes == 1)
        precondition(recovery.takeSettled(revision: latest - 1, ready: true, now: 5) == nil)
        precondition(recovery.takeSettled(revision: latest, ready: true, now: 5) == "display-99-settled")
        precondition(recovery.takeSettled(revision: latest, ready: true, now: 6) == nil)
        let released = recovery.request(reason: "released")
        recovery.cancel()
        let reacquired = recovery.request(reason: "reacquired")
        precondition(reacquired != released)
        precondition(recovery.takeSettled(revision: released, ready: true, now: 7) == nil)
        precondition(recovery.takeSettled(revision: reacquired, ready: true, now: 7) == "reacquired-settled")
    }

    static func testPreviewAndExplicitDestinations() {
        let root = CALayer()
        WallpaperSurfaceGeometry.update(root, size: CGSize(width: 320, height: 200), scale: 1)
        precondition(!WallpaperSurfaceGeometry.reconcile(
            root, request: ModeUpdate(presentationMode: "idle"), isPreview: true,
            displaySize: CGSize(width: 1800, height: 1169), displayScale: 2
        ))
        precondition(root.bounds.size == CGSize(width: 320, height: 200))
        let request = Box(rawValue: DestinationUpdate(destination: Destination(
            size: CGSize(width: 480, height: 300), scaleFactor: 2
        )))
        precondition(WallpaperSurfaceGeometry.reconcile(
            root, request: request, isPreview: true,
            displaySize: CGSize(width: 1800, height: 1169), displayScale: 2
        ))
        precondition(root.bounds.size == CGSize(width: 480, height: 300))
        precondition(root.contentsScale == 2)
        // An unknown/disconnected display cannot overwrite a retained surface.
        precondition(!WallpaperSurfaceGeometry.reconcile(
            root, request: nil, isPreview: false, displaySize: nil, displayScale: nil
        ))
        let invalid = DestinationUpdate(destination: Destination(
            size: CGSize(width: 100_000, height: 100_000), scaleFactor: 2
        ))
        precondition(WallpaperSurfaceGeometry.destination(in: invalid) == nil)
    }

    struct ModeUpdate { let presentationMode: String }
    struct Destination { let size: CGSize; let scaleFactor: CGFloat }
    struct DestinationUpdate { let destination: Destination? }
    struct Box { let rawValue: DestinationUpdate }

}
