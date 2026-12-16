import AVFoundation
import AppKit
import CoreGraphics
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

enum DesktopMobileRenditionError: Error, LocalizedError {
    case missingSource
    case unsupportedType
    case renderFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingSource:
            "The original wallpaper media is unavailable."
        case .unsupportedType:
            "This wallpaper type cannot be rendered for iPhone."
        case .renderFailed(let message):
            message
        }
    }
}

/// Produces the asset that iOS will actually install. Every branch reads the
/// original project and renders it on a phone-shaped canvas; Workshop previews
/// are never accepted as a rendition source.
@MainActor
final class DesktopMobileRenditionRenderer {
    nonisolated static let pixelWidth = 1_206
    nonisolated static let pixelHeight = 2_622
    nonisolated static var pixelSize: CGSize {
        CGSize(width: pixelWidth, height: pixelHeight)
    }
    private let outputRoot: URL
    private let renditionGate = MobileRenditionGate()

    init(paths: KEIRAFileSystemPaths = .current) {
        outputRoot = paths.systemWallpaperSnapshotsDirectory
            .appendingPathComponent("MobileRenditions", isDirectory: true)
    }

    func renderStill(
        project: WallpaperProject,
        presentation: WallpaperPresentation,
        userProperties: [String: JSONValue],
        sceneConfiguration: SceneMobileRenditionConfiguration?
    ) async throws -> NativeCompanionMobileRendition {
        await renditionGate.acquire()
        do {
            let rendition = try await renderStillUnlocked(
                project: project,
                presentation: presentation,
                userProperties: userProperties,
                sceneConfiguration: sceneConfiguration
            )
            await renditionGate.release()
            return rendition
        } catch {
            await renditionGate.release()
            throw error
        }
    }

    /// Produces a desktop-shaped, uncropped frame for the iPhone crop editor.
    /// The phone applies its own portrait framing to this image, so pixels
    /// outside the old centered phone rendition remain available to pan into.
    func renderFullResolutionPreview(
        project: WallpaperProject,
        presentation: WallpaperPresentation,
        userProperties: [String: JSONValue],
        sceneConfiguration: SceneMobileRenditionConfiguration?
    ) async throws -> Data {
        await renditionGate.acquire()
        do {
            let pixelSize = Self.desktopPreviewPixelSize()
            let data: Data
            switch project.kind {
            case .image:
                guard let source = project.entryURL else { throw DesktopMobileRenditionError.missingSource }
                data = try Self.readSafeImageData(source)
            case .video:
                guard let source = project.entryURL else { throw DesktopMobileRenditionError.missingSource }
                data = try await Self.renderVideoFrameSource(source)
            case .web:
                data = try await renderWeb(
                    project: project,
                    presentation: presentation,
                    userProperties: userProperties,
                    pixelSize: pixelSize,
                    contentScale: 2
                )
            case .scene:
                guard let sceneConfiguration else {
                    throw DesktopMobileRenditionError.renderFailed(
                        "Scene Runtime is not configured, so Keira cannot render this Scene for iPhone."
                    )
                }
                data = try await renderScene(
                    project: project,
                    presentation: presentation,
                    userProperties: userProperties,
                    configuration: sceneConfiguration,
                    pixelSize: pixelSize
                )
            case .application, .unknown:
                throw DesktopMobileRenditionError.unsupportedType
            }
            let preview = try Self.encodeFullResolutionJPEG(data)
            await renditionGate.release()
            return preview
        } catch {
            await renditionGate.release()
            throw error
        }
    }

    private func renderStillUnlocked(
        project: WallpaperProject,
        presentation: WallpaperPresentation,
        userProperties: [String: JSONValue],
        sceneConfiguration: SceneMobileRenditionConfiguration?
    ) async throws -> NativeCompanionMobileRendition {
        let data: Data
        switch project.kind {
        case .image:
            guard let source = project.entryURL else { throw DesktopMobileRenditionError.missingSource }
            data = try await Self.renderImageFile(source, scaling: presentation.scaling)
        case .video:
            guard let source = project.entryURL else { throw DesktopMobileRenditionError.missingSource }
            data = try await Self.renderVideoFrame(source, scaling: presentation.scaling)
        case .web:
            data = try await renderWeb(
                project: project,
                presentation: presentation,
                userProperties: userProperties,
                pixelSize: Self.pixelSize,
                contentScale: 3
            )
        case .scene:
            guard let sceneConfiguration else {
                throw DesktopMobileRenditionError.renderFailed(
                    "Scene Runtime is not configured, so Keira cannot render this Scene for iPhone."
                )
            }
            data = try await renderScene(
                project: project,
                presentation: presentation,
                userProperties: userProperties,
                configuration: sceneConfiguration,
                pixelSize: Self.pixelSize
            )
        case .application, .unknown:
            throw DesktopMobileRenditionError.unsupportedType
        }

        let normalized = try Self.encodePortraitJPEG(data, scaling: presentation.scaling)
        let url = try persist(normalized, projectID: project.id)
        return NativeCompanionMobileRendition(mediaURL: url, kind: .image)
    }

    private func renderWeb(
        project: WallpaperProject,
        presentation: WallpaperPresentation,
        userProperties: [String: JSONValue],
        pixelSize: CGSize,
        contentScale: CGFloat
    ) async throws -> Data {
        guard let entryURL = project.entryURL else { throw DesktopMobileRenditionError.missingSource }
        let pointSize = CGSize(
            width: pixelSize.width / contentScale,
            height: pixelSize.height / contentScale
        )
        let renderer = WebWallpaperRenderer(
            entryURL: entryURL,
            projectDirectoryURL: project.directoryURL,
            frameRate: 30,
            muted: true,
            userProperties: userProperties,
            propertyDefinitions: project.properties,
            initialViewportSize: pointSize,
            contentScale: contentScale,
            supportsAudioResponse: project.supportsAudioResponse,
            systemAudioCaptureEnabled: false,
            mediaIntegrationEnabled: false
        )
        let host = RendererHostView(frame: CGRect(origin: .zero, size: pointSize))
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: pointSize),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.alphaValue = 0
        window.contentView = host
        host.install(renderer, playing: true)
        window.orderBack(nil)
        defer {
            host.stopAndRelease()
            window.orderOut(nil)
        }
        guard let data = await host.captureRepresentativeImageData() else {
            throw DesktopMobileRenditionError.renderFailed(
                "Keira's Web renderer did not produce a complete iPhone frame."
            )
        }
        _ = presentation
        return data
    }

    private func renderScene(
        project: WallpaperProject,
        presentation: WallpaperPresentation,
        userProperties: [String: JSONValue],
        configuration: SceneMobileRenditionConfiguration,
        pixelSize: CGSize
    ) async throws -> Data {
        let runtime = SceneRuntimeManager()
        defer { runtime.stopAndRelease() }
        try await runtime.apply(
            project: project,
            runtimePath: configuration.runtimePath,
            assetsPath: configuration.assetsPath,
            customLibraryRoots: configuration.customLibraryRoots,
            frameRate: configuration.frameRate,
            quality: configuration.quality,
            sceneQualityOptions: configuration.sceneQualityOptions,
            renderResolutionScale: .native,
            scaling: presentation.scaling,
            muted: true,
            allowsInteraction: false,
            allowsAudioResponse: false,
            allowsSceneScripts: configuration.allowsSceneScripts,
            userProperties: userProperties,
            presentation: presentation,
            renditionPixelSize: pixelSize
        )
        guard let data = runtime.takeRenderedSnapshotData() else {
            throw DesktopMobileRenditionError.renderFailed(
                "Keira's Scene engine did not return its rendered iPhone frame."
            )
        }
        return data
    }

    private func persist(_ data: Data, projectID: String) throws -> URL {
        try FileManager.default.createDirectory(
            at: outputRoot,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let values = try outputRoot.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw DesktopMobileRenditionError.renderFailed(
                "Keira's mobile rendition cache is not a safe directory."
            )
        }
        let key = SHA256.hash(data: Data(projectID.utf8)).map { String(format: "%02x", $0) }.joined()
        let destination = outputRoot.appendingPathComponent("\(key).jpg")
        let temporary = outputRoot.appendingPathComponent(".\(UUID().uuidString).jpg")
        try data.write(to: temporary, options: [.atomic, .completeFileProtection])
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
        return destination
    }

    nonisolated private static func renderImageFile(
        _ url: URL,
        scaling: WallpaperScaling
    ) async throws -> Data {
        let data = try readSafeImageData(url)
        return try encodePortraitJPEG(data, scaling: scaling)
    }

    nonisolated private static func readSafeImageData(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
        ])
        guard values.isRegularFile == true,
              values.isSymbolicLink != true,
              let fileSize = values.fileSize,
              fileSize > 0,
              fileSize <= 128 * 1_024 * 1_024 else {
            throw DesktopMobileRenditionError.renderFailed(
                "The original image exceeds Keira's safe rendition limit."
            )
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    nonisolated private static func renderVideoFrame(
        _ url: URL,
        scaling: WallpaperScaling
    ) async throws -> Data {
        let data = try await renderVideoFrameSource(url)
        return try encodePortraitJPEG(data, scaling: scaling)
    }

    nonisolated private static func renderVideoFrameSource(_ url: URL) async throws -> Data {
        let image: CGImage = try await Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 4_096, height: 4_096)
            return try generator.copyCGImage(at: CMTime(seconds: 1, preferredTimescale: 600), actualTime: nil)
        }.value
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.png.identifier as CFString, 1, nil
        ) else { throw DesktopMobileRenditionError.renderFailed("Keira could not encode the video frame.") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw DesktopMobileRenditionError.renderFailed("Keira could not encode the video frame.")
        }
        return output as Data
    }

    private static func desktopPreviewPixelSize() -> CGSize {
        let screen = NSScreen.main
        let points = screen?.frame.size ?? CGSize(width: 1_920, height: 1_080)
        let backingScale = screen?.backingScaleFactor ?? 2
        let native = CGSize(width: points.width * backingScale, height: points.height * backingScale)
        let downscale = min(1, 4_096 / max(native.width, native.height))
        return CGSize(
            width: max(1, (native.width * downscale).rounded()),
            height: max(1, (native.height * downscale).rounded())
        )
    }

    nonisolated private static func encodeFullResolutionJPEG(_ data: Data) throws -> Data {
        guard data.count <= 128 * 1_024 * 1_024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary),
              image.width <= 16_384, image.height <= 16_384 else {
            throw DesktopMobileRenditionError.renderFailed(
                "Keira could not decode the full rendered frame safely."
            )
        }
        let scale = min(1, 4_096 / CGFloat(max(image.width, image.height)))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw DesktopMobileRenditionError.renderFailed("Keira could not create the crop-preview canvas.")
        }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let rendered = context.makeImage() else {
            throw DesktopMobileRenditionError.renderFailed("Keira could not finish the crop preview.")
        }
        for quality in [0.92, 0.82, 0.72] {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output, UTType.jpeg.identifier as CFString, 1, nil
            ) else { continue }
            CGImageDestinationAddImage(
                destination,
                rendered,
                [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
            )
            if CGImageDestinationFinalize(destination), output.length <= 12 * 1_024 * 1_024 {
                return output as Data
            }
        }
        throw DesktopMobileRenditionError.renderFailed(
            "The full crop preview could not fit within Keira's safe transfer limit."
        )
    }

    nonisolated private static func encodePortraitJPEG(
        _ data: Data,
        scaling: WallpaperScaling
    ) throws -> Data {
        guard data.count <= 128 * 1_024 * 1_024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary),
              image.width <= 16_384, image.height <= 16_384 else {
            throw DesktopMobileRenditionError.renderFailed(
                "Keira could not decode the original rendered frame safely."
            )
        }
        let width = Int(pixelSize.width)
        let height = Int(pixelSize.height)
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw DesktopMobileRenditionError.renderFailed("Keira could not create the iPhone canvas.") }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(origin: .zero, size: pixelSize))
        let sourceSize = CGSize(width: image.width, height: image.height)
        let widthScale = pixelSize.width / sourceSize.width
        let heightScale = pixelSize.height / sourceSize.height
        let scale: CGFloat = switch scaling {
        case .fit, .free: min(widthScale, heightScale)
        case .center: 1
        case .stretch: 0
        case .fill: max(widthScale, heightScale)
        }
        let rect: CGRect
        if scaling == .stretch {
            rect = CGRect(origin: .zero, size: pixelSize)
        } else {
            let size = CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
            rect = CGRect(
                x: (pixelSize.width - size.width) / 2,
                y: (pixelSize.height - size.height) / 2,
                width: size.width,
                height: size.height
            )
        }
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        guard let rendered = context.makeImage() else {
            throw DesktopMobileRenditionError.renderFailed("Keira could not finish the iPhone frame.")
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil
        ) else { throw DesktopMobileRenditionError.renderFailed("Keira could not create the iPhone encoder.") }
        CGImageDestinationAddImage(
            destination,
            rendered,
            [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw DesktopMobileRenditionError.renderFailed("Keira could not encode the iPhone frame.")
        }
        return output as Data
    }
}

private actor MobileRenditionGate {
    private var isOccupied = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !isOccupied {
            isOccupied = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if waiters.isEmpty {
            isOccupied = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

struct SceneMobileRenditionConfiguration {
    let runtimePath: String
    let assetsPath: String
    let customLibraryRoots: [URL]
    let frameRate: Int
    let quality: PlaybackQuality
    let sceneQualityOptions: SceneQualityOptions
    let allowsSceneScripts: Bool
}
