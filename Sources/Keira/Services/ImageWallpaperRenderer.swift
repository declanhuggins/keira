import AppKit
import ImageIO

struct DecodedImageWallpaper {
    let image: NSImage
    let animates: Bool
}

enum ImageWallpaperDecoder {
    private static let staticImageContainerExtensions: Set<String> = ["heic", "heif"]

    @MainActor
    static func decode(url: URL, frame: Int? = nil) -> DecodedImageWallpaper? {
        let fileExtension = url.pathExtension.lowercased()
        if staticImageContainerExtensions.contains(fileExtension),
           let source = CGImageSourceCreateWithURL(url as CFURL, [
               kCGImageSourceShouldCacheImmediately: true,
           ] as CFDictionary) {
            let imageCount = CGImageSourceGetCount(source)
            guard imageCount > 0 else { return nil }
            let primaryIndex = frame.flatMap { (0..<imageCount).contains($0) ? $0 : nil }
                ?? min(CGImageSourceGetPrimaryImageIndex(source), imageCount - 1)
            if let image = CGImageSourceCreateImageAtIndex(source, primaryIndex, [
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary) {
                return DecodedImageWallpaper(
                    image: NSImage(
                        cgImage: image,
                        size: NSSize(width: image.width, height: image.height)
                    ),
                    animates: false
                )
            }
        }

        guard let image = NSImage(contentsOf: url) else { return nil }
        return DecodedImageWallpaper(image: image, animates: true)
    }
}

@MainActor
final class ImageWallpaperRenderer: WallpaperRenderer {
    private let imageView: ImageWallpaperView
    var view: NSView { imageView }

    private var monitor: ApplePictureMonitor?
    private var frameTask: Task<Void, Never>?

    init(url: URL, scaling: WallpaperScaling, pictureMode: ApplePictureMode? = nil) throws {
        monitor = pictureMode.flatMap { ApplePictureMonitor(url: url, mode: $0) }
        guard let decodedImage = ImageWallpaperDecoder.decode(url: url, frame: monitor?.index) else {
            throw WallpaperRendererError.unreadableImage(url)
        }

        let imageView = ImageWallpaperView(decodedImage: decodedImage)
        self.imageView = imageView
        setScaling(scaling)
        monitor?.onChange = { [weak self] index in self?.showFrame(index, in: url) }
    }

    func setPictureMode(_ mode: ApplePictureMode) {
        monitor?.mode = mode
    }

    private func showFrame(_ index: Int, in url: URL) {
        frameTask?.cancel()
        // Keep the previous frame visible until its full-size replacement is ready.
        frameTask = Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) {
                AppleDynamicPicture.frame(at: index, in: url)
            }.value
            guard !Task.isCancelled, let image, let self, monitor?.index == index else { return }
            imageView.imageView.image = NSImage(cgImage: image, size: .zero)
            imageView.needsLayout = true
        }
    }

    func play() {}
    func pause() {}
    func stopAndRelease() {
        frameTask?.cancel()
        monitor = nil
    }
    func setMuted(_ muted: Bool) {}
    func setScaling(_ scaling: WallpaperScaling) {
        imageView.scaling = scaling
    }
    func applyUserProperties(_ properties: [String: JSONValue]) {}
}

@MainActor
final class ImageWallpaperView: NSView {
    let imageView = NSImageView()
    var scaling: WallpaperScaling = .fill {
        didSet {
            needsLayout = true
        }
    }

    init(decodedImage: DecodedImageWallpaper) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true

        imageView.image = decodedImage.image
        imageView.imageAlignment = .alignCenter
        imageView.imageScaling = .scaleAxesIndependently
        imageView.animates = decodedImage.animates
        addSubview(imageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        guard let image = imageView.image else {
            imageView.frame = bounds
            return
        }
        imageView.frame = Self.destinationRect(
            sourceSize: image.size,
            targetRect: bounds,
            scaling: scaling
        )
    }

    static func destinationRect(
        sourceSize: CGSize,
        targetRect: CGRect,
        scaling: WallpaperScaling
    ) -> CGRect {
        guard sourceSize.width > 0,
              sourceSize.height > 0,
              targetRect.width > 0,
              targetRect.height > 0 else {
            return targetRect
        }

        let widthScale = targetRect.width / sourceSize.width
        let heightScale = targetRect.height / sourceSize.height
        let outputSize: CGSize = switch scaling {
        case .fill:
            sourceSize.applying(CGAffineTransform(
                scaleX: max(widthScale, heightScale),
                y: max(widthScale, heightScale)
            ))
        case .free, .fit:
            sourceSize.applying(CGAffineTransform(
                scaleX: min(widthScale, heightScale),
                y: min(widthScale, heightScale)
            ))
        case .stretch:
            targetRect.size
        case .center:
            sourceSize
        }

        return CGRect(
            x: targetRect.midX - outputSize.width / 2,
            y: targetRect.midY - outputSize.height / 2,
            width: outputSize.width,
            height: outputSize.height
        ).integral
    }
}
