import AppKit
import CoreImage

struct DesktopPointerEvent {
    enum Phase: String {
        case move
        case leftDown
        case leftUp
        case rightDown
        case rightUp
    }

    var phase: Phase
    /// Unit coordinates with an upper-left origin, matching browser client coordinates.
    var normalizedLocation: CGPoint
    var clickCount: Int
    var modifiers: NSEvent.ModifierFlags
}

@MainActor
protocol WallpaperRenderer: AnyObject {
    var view: NSView { get }

    func play()
    func pause()
    func stopAndRelease()
    func setMuted(_ muted: Bool)
    func setScaling(_ scaling: WallpaperScaling)
    func setVolume(_ volume: Double)
    func setPlaybackRate(_ rate: Double)
    func applyUserProperties(_ properties: [String: JSONValue])
    func handleDesktopPointerEvent(_ event: DesktopPointerEvent)
    func captureRepresentativeImageData() async -> Data?
}

extension WallpaperRenderer {
    func setScaling(_ scaling: WallpaperScaling) {}
    func setVolume(_ volume: Double) {}
    func setPlaybackRate(_ rate: Double) {}
    func handleDesktopPointerEvent(_ event: DesktopPointerEvent) {}
    func captureRepresentativeImageData() async -> Data? { nil }
}

@MainActor
final class RendererHostView: NSView {
    private var renderer: WallpaperRenderer?

    private weak var rendererView: NSView?
    private let presentationView = NSView(frame: .zero)
    private let tintView = NSView(frame: .zero)
    private var presentation = WallpaperPresentation.default

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        presentationView.wantsLayer = true
        presentationView.translatesAutoresizingMaskIntoConstraints = false
        tintView.wantsLayer = true
        tintView.translatesAutoresizingMaskIntoConstraints = false
        tintView.isHidden = true
        addSubview(presentationView)
        addSubview(tintView)
        NSLayoutConstraint.activate([
            presentationView.leadingAnchor.constraint(equalTo: leadingAnchor),
            presentationView.trailingAnchor.constraint(equalTo: trailingAnchor),
            presentationView.topAnchor.constraint(equalTo: topAnchor),
            presentationView.bottomAnchor.constraint(equalTo: bottomAnchor),
            tintView.leadingAnchor.constraint(equalTo: leadingAnchor),
            tintView.trailingAnchor.constraint(equalTo: trailingAnchor),
            tintView.topAnchor.constraint(equalTo: topAnchor),
            tintView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func install(
        _ renderer: WallpaperRenderer, playing: Bool, presentation: WallpaperPresentation = .default
    ) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // A reused window can still have the previous project's pan/zoom.
        // Clear it before AppKit lays out the new view, then frame before play.
        self.presentation = presentation
        presentationView.layer?.sublayerTransform = CATransform3DIdentity
        self.renderer?.stopAndRelease()
        presentationView.subviews.forEach { $0.removeFromSuperview() }

        self.renderer = renderer
        let rendererView = renderer.view
        self.rendererView = rendererView
        // The wrapper transforms its children. Keep even a plain NSView on
        // its own backing layer so it participates in the same transform.
        rendererView.wantsLayer = true
        rendererView.translatesAutoresizingMaskIntoConstraints = false
        presentationView.addSubview(rendererView)
        NSLayoutConstraint.activate([
            rendererView.leadingAnchor.constraint(equalTo: presentationView.leadingAnchor),
            rendererView.trailingAnchor.constraint(equalTo: presentationView.trailingAnchor),
            rendererView.topAnchor.constraint(equalTo: presentationView.topAnchor),
            rendererView.bottomAnchor.constraint(equalTo: presentationView.bottomAnchor),
        ])
        // Finish the display-sized constraint pass before playback can publish
        // a frame. This keeps every renderer hidden behind the host's black
        // backing until its root view and nested content have stable geometry.
        layoutSubtreeIfNeeded()
        rendererView.layoutSubtreeIfNeeded()
        configurePresentation(presentation)
        if playing {
            renderer.play()
        } else {
            renderer.pause()
        }
    }

    func play() {
        renderer?.play()
    }

    func pause() {
        renderer?.pause()
    }

    func stopAndRelease() {
        renderer?.stopAndRelease()
        renderer = nil
        rendererView = nil
        presentationView.subviews.forEach { $0.removeFromSuperview() }
    }

    func setWebMediaIntegration(_ enabled: Bool) {
        (renderer as? WebWallpaperRenderer)?.setMediaIntegration(enabled)
    }

    func setMuted(_ muted: Bool) {
        renderer?.setMuted(muted)
    }

    func applyPresentation(_ presentation: WallpaperPresentation) {
        // Rate-only edits must leave the layer tree and video framing intact.
        var previous = self.presentation
        previous.playbackRate = presentation.playbackRate
        if presentation == previous {
            self.presentation = presentation
            renderer?.setPlaybackRate(presentation.playbackRate)
            return
        }
        configurePresentation(presentation)
    }

    private func configurePresentation(_ presentation: WallpaperPresentation) {
        self.presentation = presentation
        renderer?.setScaling(presentation.scaling)
        (renderer as? ImageWallpaperRenderer)?.setPictureMode(presentation.pictureMode)
        renderer?.setVolume(presentation.audioVolume)
        renderer?.setPlaybackRate(presentation.playbackRate)
        applyPresentationTransform(updateFilters: true)
    }

    func applyUserProperties(_ properties: [String: JSONValue]) {
        renderer?.applyUserProperties(properties)
    }

    func handleDesktopPointerEvent(_ event: DesktopPointerEvent) {
        renderer?.handleDesktopPointerEvent(event)
    }

    func captureRepresentativeImageData() async -> Data? {
        await renderer?.captureRepresentativeImageData()
    }

    override func layout() {
        super.layout()
        applyPresentationTransform()
    }

    private func applyPresentationTransform(updateFilters: Bool = false) {
        guard rendererView != nil else { return }
        let usesFreeFraming = presentation.scaling == .free
        let zoom = usesFreeFraming ? presentation.zoom : 1
        let horizontalScale = zoom * (presentation.isFlippedHorizontally ? -1 : 1)
        // Pan is a fraction of the full viewport, independent of zoom and flip.
        let horizontalTranslation = (usesFreeFraming ? presentation.horizontalPosition : 0) * bounds.width
        let verticalTranslation = (usesFreeFraming ? presentation.verticalPosition : 0) * bounds.height
        // Compensate only for the distance from the actual layer anchor to
        // the viewport center. Reused layers need not have an origin anchor.
        let anchor = presentationView.layer?.anchorPoint ?? .zero
        let center = CGPoint(x: (0.5 - anchor.x) * bounds.width, y: (0.5 - anchor.y) * bounds.height)
        let transform = CGAffineTransform(
            a: horizontalScale,
            b: 0,
            c: 0,
            d: zoom,
            tx: horizontalTranslation + center.x * (1 - horizontalScale),
            ty: verticalTranslation + center.y * (1 - zoom)
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // AppKit owns the backing layer's frame and can reset its affine
        // transform on the first display pass. Keep the wrapper display-sized
        // and frame only its contents, leaving the tint in viewport space.
        presentationView.layer?.sublayerTransform = CATransform3DMakeAffineTransform(transform)
        if updateFilters {
            presentationView.layer?.filters = presentation.makeCoreImageFilters()
        }

        let tint = NSColor(keiraHex: presentation.tintHex) ?? .black
        tintView.layer?.backgroundColor = tint
            .withAlphaComponent(presentation.tintStrength)
            .cgColor
        tintView.isHidden = presentation.tintStrength <= 0.001
        CATransaction.commit()
    }

    deinit {
        MainActor.assumeIsolated {
            renderer?.stopAndRelease()
        }
    }
}

extension WallpaperPresentation {
    func makeCoreImageFilters() -> [CIFilter] {
        WallpaperFilterPipeline.filters(
            forPreset: imageFilter.rawValue, strength: imageFilterStrength,
            brightness: brightness, contrast: contrast, saturation: saturation, hueShift: hueShift
        )
    }
}

private extension NSColor {
    convenience init?(keiraHex value: String) {
        guard value.count == 7, value.first == "#",
              let rgb = UInt32(value.dropFirst(), radix: 16) else { return nil }
        self.init(
            calibratedRed: CGFloat((rgb >> 16) & 0xff) / 255,
            green: CGFloat((rgb >> 8) & 0xff) / 255,
            blue: CGFloat(rgb & 0xff) / 255,
            alpha: 1
        )
    }
}

enum WallpaperRendererError: LocalizedError {
    case missingEntryFile
    case unreadableImage(URL)
    case unplayableVideo(URL)
    case videoWallpaperFailed(URL, String)
    case webWallpaperFailed(URL, String)
    case unsupportedType(String)

    var errorDescription: String? {
        switch self {
        case .missingEntryFile:
            "This wallpaper does not contain a usable entry file."
        case let .unreadableImage(url):
            "The image could not be read at \(url.lastPathComponent)."
        case let .unplayableVideo(url):
            "AVFoundation cannot play the video at \(url.lastPathComponent), and no safe preview image is available."
        case let .videoWallpaperFailed(url, reason):
            "The video wallpaper \(url.lastPathComponent) stopped: \(reason)."
        case let .webWallpaperFailed(url, reason):
            "The web wallpaper \(url.lastPathComponent) could not load: \(reason)"
        case let .unsupportedType(type):
            "\(type) wallpapers do not have an available renderer."
        }
    }
}
