import AVFoundation
import CoreMedia
@preconcurrency import IOSurface

/// Create a WallpaperSnapshotXPC containing an IOSurface with a video frame.
///
/// - Parameters:
///   - target: The acquired surface that WallpaperAgent asked us to snapshot.
///   - currentTime: If provided, captures the frame at this time (e.g. from an
///     active renderer's timebase). Falls back to a random time within the video.
func createSnapshotViaRuntime(
    target: WallpaperSnapshotTarget?,
    currentTime: CMTime? = nil
) async -> AnyObject? {
    let choiceID = target?.videoID ?? WallpaperState.shared.currentVideoID
    if let choiceID,
       let entry = VideoLibrary.shared.entry(for: choiceID),
       let image = RemoteSceneBridge.image(for: entry) {
        return renderSnapshotToIOSurface(image: image, target: target, scaling: entry.scaling)
    }
    guard let videoURL = VideoLibrary.shared.videoURL(forChoice: choiceID) else {
        extensionLog("  [Snapshot] No video file found")
        return nil
    }

    let asset = AVURLAsset(url: videoURL)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true

    let requestTime: CMTime
    if let currentTime, currentTime.isValid, currentTime.seconds > 0 {
        requestTime = currentTime
    } else {
        do {
            let duration = try await asset.load(.duration)
            if duration.isValid, duration.seconds > 0 {
                let randomOffset = Double.random(in: 0 ..< duration.seconds)
                requestTime = CMTime(seconds: randomOffset, preferredTimescale: duration.timescale)
            } else {
                requestTime = .zero
            }
        } catch {
            requestTime = .zero
        }
    }

    let image: CGImage
    do {
        let result = try await generator.image(at: requestTime)
        image = result.image
    } catch {
        extensionLog("  [Snapshot] Failed to get video frame: \(error)")
        if let choiceID,
           let entry = VideoLibrary.shared.entry(for: choiceID),
           let fallback = VideoLibrary.shared.fullQualityFallbackImage(for: entry) {
            return renderSnapshotToIOSurface(
                image: fallback,
                target: target,
                scaling: entry.scaling
            )
        }
        return nil
    }

    let scaling = choiceID.flatMap { VideoLibrary.shared.entry(for: $0)?.scaling }
    guard let snapshotXPC = renderSnapshotToIOSurface(image: image, target: target, scaling: scaling) else {
        return nil
    }

    traceLog("  [Snapshot] Created WallpaperSnapshotXPC for \(choiceID ?? "fallback")")
    return snapshotXPC
}

/// Render a CGImage to an IOSurface and wrap it in a WallpaperSnapshotXPC.
/// Synchronous to avoid async Sendable constraints on IOSurface's `[Key: Any]` dictionary.
private func renderSnapshotToIOSurface(
    image: CGImage,
    target: WallpaperSnapshotTarget?,
    scaling: String?
) -> AnyObject? {
    let requestedWidth = target?.pixelWidth ?? image.width
    let requestedHeight = target?.pixelHeight ?? image.height
    // Dimensions originate from WallpaperAgent, but keep allocation bounded if a
    // future OS sends malformed geometry through the private API.
    guard requestedWidth > 0, requestedHeight > 0,
          requestedWidth <= 16_384, requestedHeight <= 16_384,
          Int64(requestedWidth) * Int64(requestedHeight) <= 100_000_000
    else {
        extensionLog("  [Snapshot] Rejected invalid surface size \(requestedWidth)x\(requestedHeight)")
        return nil
    }
    let width = requestedWidth
    let height = requestedHeight

    let surfaceProps: [IOSurfacePropertyKey: any Sendable] = [
        .width: width,
        .height: height,
        .bytesPerElement: 4,
        .pixelFormat: 0x4247_5241, // 'BGRA'
    ]
    guard let surface = IOSurface(properties: surfaceProps) else {
        extensionLog("  [Snapshot] Failed to create IOSurface")
        return nil
    }

    surface.lock(options: [], seed: nil)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    if let ctx = CGContext(
        data: surface.baseAddress,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: surface.bytesPerRow,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue,
    ) {
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: snapshotDestinationRect(
            sourceWidth: image.width,
            sourceHeight: image.height,
            targetWidth: width,
            targetHeight: height,
            scaling: scaling
        ))
    } else {
        extensionLog("  [Snapshot] Failed to create CGContext for IOSurface")
        surface.unlock(options: [], seed: nil)
        return nil
    }
    surface.unlock(options: [], seed: nil)

    traceLog("  [Snapshot] Rendered \(image.width)x\(image.height) into \(width)x\(height), scaling=\(scaling ?? "fill")")

    return createSnapshotXPC(surface: surface)
}

private func snapshotDestinationRect(
    sourceWidth: Int,
    sourceHeight: Int,
    targetWidth: Int,
    targetHeight: Int,
    scaling: String?
) -> CGRect {
    let source = CGSize(width: sourceWidth, height: sourceHeight)
    let target = CGSize(width: targetWidth, height: targetHeight)

    if scaling == "stretch" {
        return CGRect(origin: .zero, size: target)
    }
    if scaling == "center" {
        return CGRect(
            x: (target.width - source.width) / 2,
            y: (target.height - source.height) / 2,
            width: source.width,
            height: source.height
        )
    }

    let widthScale = target.width / source.width
    let heightScale = target.height / source.height
    let preservesFullCanvas = scaling == "free" || scaling == "fit"
    let scale = preservesFullCanvas ? min(widthScale, heightScale) : max(widthScale, heightScale)
    let size = CGSize(width: source.width * scale, height: source.height * scale)
    return CGRect(
        x: (target.width - size.width) / 2,
        y: (target.height - size.height) / 2,
        width: size.width,
        height: size.height
    )
}
