import QuartzCore

/// Remote surfaces use display-local points, independent of the screen's global
/// origin. Reapply geometry on every acquire: login and wake can reuse a context
/// that was created before the final display size/backing scale was available.
enum WallpaperSurfaceGeometry {
    /// Match Keira's desktop viewport units. Translation must stay independent
    /// of the current zoom, flip, and all preceding drag positions.
    static func framingTransform(
        bounds: CGRect, free: Bool, horizontal: Double, vertical: Double, zoom: Double, flipped: Bool
    ) -> CGAffineTransform {
        let scale = free ? min(4, max(0.1, zoom)) : 1
        return CGAffineTransform(
            a: flipped ? -scale : scale, b: 0, c: 0, d: scale,
            tx: free ? min(1, max(-1, horizontal)) * bounds.width : 0,
            ty: free ? min(1, max(-1, vertical)) * bounds.height : 0
        )
    }

    /// CALayer.frame includes its transform. Assigning a new frame with the
    /// old translation still installed subtracts the preceding slider sample.
    static func layoutScene(_ layer: CALayer, frame: CGRect) {
        layer.setAffineTransform(.identity)
        layer.frame = frame.integral
    }

    /// CoreGraphics' legacy display pixel dimensions are logical mode dimensions
    /// on HiDPI displays. Dividing them by display bounds produces 1 on a 2x
    /// display and overwrites the valid XPC scale during every wake. Obtain both
    /// logical and backing dimensions from one current display-mode snapshot.
    /// If that snapshot is unavailable while displays settle, retain geometry.
    static func displayGeometry(for displayID: CGDirectDisplayID) -> (size: CGSize, scale: CGFloat)? {
        guard CGDisplayIsActive(displayID) != 0,
              let mode = CGDisplayCopyDisplayMode(displayID) else { return nil }
        return displayGeometry(
            size: CGDisplayBounds(displayID).size,
            modeSize: CGSize(width: mode.width, height: mode.height),
            pixelSize: CGSize(width: mode.pixelWidth, height: mode.pixelHeight)
        )
    }

    /// Pure conversion for regression coverage, including rotated displays whose
    /// global bounds have swapped axes relative to the mode's native dimensions.
    static func displayGeometry(
        size: CGSize, modeSize: CGSize, pixelSize: CGSize
    ) -> (size: CGSize, scale: CGFloat)? {
        guard modeSize.width.isFinite, modeSize.height.isFinite,
              pixelSize.width.isFinite, pixelSize.height.isFinite,
              modeSize.width > 0, modeSize.height > 0,
              pixelSize.width > 0, pixelSize.height > 0 else { return nil }
        let horizontalScale = pixelSize.width / modeSize.width
        let verticalScale = pixelSize.height / modeSize.height
        guard abs(horizontalScale - verticalScale) < 0.001,
              isValid(size: size, scale: horizontalScale) else { return nil }
        return (size, horizontalScale)
    }

    /// Updates can carry a new destination without another acquire. Decode the
    /// boxed/optional private-framework value without depending on its nesting.
    static func destination(in request: Any?) -> (size: CGSize, scale: CGFloat)? {
        guard let request,
              let destination = property("destination", in: request),
              let size = property("size", in: destination) as? CGSize,
              let scale = property("scaleFactor", in: destination) as? CGFloat,
              isValid(size: size, scale: scale) else { return nil }
        return (size, scale)
    }

    /// A live surface can recover from the current display geometry when a
    /// mode-only update omits its destination. Never enlarge a Settings preview
    /// to the physical display size, or borrow another surface's dimensions.
    @discardableResult
    static func reconcile(
        _ root: CALayer,
        request: Any?,
        isPreview: Bool,
        displaySize: CGSize?,
        displayScale: CGFloat?
    ) -> Bool {
        let geometry = destination(in: request) ?? {
            guard !isPreview, let size = displaySize, let scale = displayScale,
                  isValid(size: size, scale: scale) else { return nil }
            return (size: size, scale: scale)
        }()
        guard let geometry else { return false }
        update(root, size: geometry.size, scale: geometry.scale)
        return true
    }

    private static func property(_ name: String, in value: Any, depth: Int = 0) -> Any? {
        guard depth < 8 else { return nil }
        for child in Mirror(reflecting: value).children {
            if child.label == name { return unwrap(child.value) }
            if let found = property(name, in: child.value, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func unwrap(_ value: Any) -> Any? {
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            return mirror.children.first.flatMap { unwrap($0.value) }
        }
        return value
    }

    private static func isValid(size: CGSize, scale: CGFloat) -> Bool {
        size.width.isFinite && size.height.isFinite && scale.isFinite
            && size.width > 0 && size.height > 0 && scale > 0
            && size.width * scale <= 16_384 && size.height * scale <= 16_384
            && size.width * size.height * scale * scale <= 100_000_000
    }

    static func update(_ root: CALayer, size: CGSize, scale: CGFloat) {
        guard isValid(size: size, scale: scale) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Also repair detached content and same-size acquisitions.
        resizeContent(root, size: size, scale: scale)
        if let parent = root.superlayer, parent.name == WallpaperPresentation.layerName {
            WallpaperPresentation.updateHostingRoot(parent, size: size)
        }
        CATransaction.commit()
    }

    /// Keep the root centered in display-local points. Preserve the user's
    /// sublayer transform while a poster is on screen during a host resize.
    static func resizeContent(_ root: CALayer, size: CGSize, scale: CGFloat) {
        guard isValid(size: size, scale: scale) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.contentsScale = scale
        root.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        root.transform = CATransform3DIdentity
        // The poster's free-position offsets are fractions of the viewport,
        // converted to points when the media was installed.
        let previous = root.bounds.size
        if previous != size, previous.width > 0, previous.height > 0,
           !CATransform3DIsIdentity(root.sublayerTransform) {
            var framing = root.sublayerTransform
            framing.m41 *= size.width / previous.width
            framing.m42 *= size.height / previous.height
            root.sublayerTransform = framing
        }
        root.bounds = CGRect(origin: .zero, size: size)
        root.position = CGPoint(x: size.width / 2, y: size.height / 2)
        root.layoutIfNeeded()
        for child in root.sublayers ?? [] {
            if let scene = child as? WallpaperSceneLayer {
                scene.layout(in: root.bounds, scale: scale)
            } else if child.autoresizingMask.contains([.layerWidthSizable, .layerHeightSizable]) {
                child.frame = root.bounds
                child.contentsScale = scale
            }
        }
        layoutContent(root)
        CATransaction.commit()
    }

    /// AVSampleBufferDisplayLayer can retain a stale internal video transform
    /// after wake even when its public frame/scale already match the viewport.
    /// Equal-value setters do not invalidate that cache. Use public layout after
    /// final geometry, and again after publishing a replacement presentation root.
    static func layoutContent(_ root: CALayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for child in root.sublayers ?? [] where child.autoresizingMask.contains(.layerWidthSizable)
            && child.autoresizingMask.contains(.layerHeightSizable) {
            child.setNeedsLayout()
            child.layoutIfNeeded()
        }
        CATransaction.commit()
    }

    static func fit(_ layer: CALayer, to root: CALayer) {
        layer.frame = root.bounds
        layer.contentsScale = root.contentsScale
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
    }
}

/// The IOSurface and drawable stay at their original pixel size. Only the
/// presentation frame and viewport-relative adjustments follow the display.
final class WallpaperSceneLayer: CAMetalLayer {
    var scaling: String?
    var horizontal = 0.0
    var vertical = 0.0
    var zoom = 1.0
    var flipped = false

    func layout(in bounds: CGRect, scale: CGFloat) {
        let destinationScale = max(scale, 1)
        let sourcePointSize = CGSize(
            width: drawableSize.width / destinationScale,
            height: drawableSize.height / destinationScale
        )
        let frame: CGRect
        switch scaling {
        case "stretch":
            frame = bounds
        case "free", "fit":
            frame = aspectRect(source: sourcePointSize, destination: bounds, fill: false)
        case "center":
            frame = CGRect(
                x: bounds.midX - sourcePointSize.width / 2,
                y: bounds.midY - sourcePointSize.height / 2,
                width: sourcePointSize.width,
                height: sourcePointSize.height
            )
        default:
            frame = aspectRect(source: sourcePointSize, destination: bounds, fill: true)
        }
        WallpaperSurfaceGeometry.layoutScene(self, frame: frame)
        setAffineTransform(WallpaperSurfaceGeometry.framingTransform(
            bounds: bounds, free: scaling == "free", horizontal: horizontal,
            vertical: vertical, zoom: zoom, flipped: flipped
        ))
    }

    private func aspectRect(
        source: CGSize,
        destination: CGRect,
        fill: Bool
    ) -> CGRect {
        guard source.width > 0, source.height > 0,
              destination.width > 0, destination.height > 0 else {
            return destination
        }
        let widthScale = destination.width / source.width
        let heightScale = destination.height / source.height
        let scale = fill ? max(widthScale, heightScale) : min(widthScale, heightScale)
        let size = CGSize(width: source.width * scale, height: source.height * scale)
        return CGRect(
            x: destination.midX - size.width / 2,
            y: destination.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }
}
