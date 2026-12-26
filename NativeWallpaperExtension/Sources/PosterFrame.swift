// SPDX-License-Identifier: MIT
import AVFoundation
import CoreImage
import IOSurface
import QuartzCore

/// Still display and snapshot export share one BGRA conversion. Crop only
/// for export. The live layer continues to track the host's changing bounds.
enum PosterFrame {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func pixels(_ image: CGImage, viewport: CGSize? = nil, entry: PublishedWallpaper) -> CVPixelBuffer? {
        var input = CIImage(cgImage: image)
        let size = viewport ?? input.extent.size
        guard (1...16_384).contains(size.width), (1...16_384).contains(size.height),
              size.width * size.height <= 100_000_000 else { return nil }
        let canvas = CGRect(origin: .zero, size: size)
        if viewport != nil {
            let x = size.width / input.extent.width
            let y = size.height / input.extent.height
            let fit = ["fit", "free", "center"].contains(entry.scaling ?? "")
            let factor = fit ? min(x, y) : max(x, y)
            let stretch = entry.scaling == "stretch"
            var transform = WallpaperSurfaceGeometry.framingTransform(
                bounds: canvas, free: entry.scaling == "free", horizontal: entry.horizontalPosition ?? 0,
                vertical: entry.verticalPosition ?? 0, zoom: entry.zoom ?? 1, flipped: entry.isFlippedHorizontally == true
            )
            transform.tx += canvas.midX
            transform.ty += canvas.midY
            transform = transform.scaledBy(x: stretch ? x : factor, y: stretch ? y : factor)
            input = input.transformed(by: transform.translatedBy(x: -input.extent.midX, y: -input.extent.midY))
            for filter in RemoteSceneRenderer.colorAdjustmentFilters(for: entry) {
                filter.setValue(input, forKey: kCIInputImageKey)
                if let result = filter.outputImage { input = result }
            }
            input = input.composited(over: CIImage(color: .black)).cropped(to: canvas)
        }
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary
        guard CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                                  attributes, &buffer) == kCVReturnSuccess, let buffer else { return nil }
        context.render(input, to: buffer, bounds: canvas, colorSpace: CGColorSpaceCreateDeviceRGB())
        return buffer
    }

    @MainActor static func install(_ image: CGImage, entry: PublishedWallpaper, on root: CALayer) -> Bool {
        guard let buffer = pixels(image, entry: entry),
              let format = try? CMVideoFormatDescription(imageBuffer: buffer) else { return false }
        let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        guard let sample = try? CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: timing)
        else { return false }
        sample.sampleAttachments[0][.displayImmediately] = true
        let layer = AVSampleBufferDisplayLayer()
        layer.sampleBufferRenderer.enqueue(sample)
        guard layer.sampleBufferRenderer.status != .failed else { return false }
        display(layer, entry: entry, on: root)
        return true
    }

    @MainActor static func display(_ layer: AVSampleBufferDisplayLayer, entry: PublishedWallpaper, on root: CALayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        WallpaperSurfaceGeometry.fit(layer, to: root)
        root.sublayers = [layer]
        RemoteSceneRenderer.updateMediaFraming(entry, in: root)
        WallpaperSurfaceGeometry.layoutContent(root)
        CATransaction.commit()
        CATransaction.flush()
    }

    static func snapshot(_ image: CGImage, entry: PublishedWallpaper, viewport: CGSize) -> AnyObject? {
        guard let buffer = pixels(image, viewport: viewport, entry: entry),
              let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return nil }
        return WallpaperKit.snapshot(surface as IOSurface)
    }
}
