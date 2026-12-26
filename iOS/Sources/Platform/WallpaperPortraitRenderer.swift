import SwiftUI
import UIKit

enum WallpaperPortraitRenderer {
    enum RenderError: Error {
        case unreadableImage
        case encodingFailed
    }

    @MainActor
    static func writePortraitJPEG(
        from sourceURL: URL,
        to outputURL: URL,
        crop: WallpaperCrop = .default
    ) async throws {
        guard let sourceImage = await SafeImageLoader.image(
            at: sourceURL,
            maximumPixelSize: 4_096
        ) else {
            throw RenderError.unreadableImage
        }
        try writePortraitJPEG(sourceImage, to: outputURL, crop: crop)
    }

    @MainActor
    static func writePortraitJPEG(
        from sourceData: Data,
        to outputURL: URL,
        crop: WallpaperCrop = .default
    ) async throws {
        guard let sourceImage = await SafeImageLoader.image(
            data: sourceData,
            maximumPixelSize: 4_096
        ) else {
            throw RenderError.unreadableImage
        }
        try writePortraitJPEG(sourceImage, to: outputURL, crop: crop)
    }

    @MainActor
    private static func writePortraitJPEG(
        _ sourceImage: UIImage,
        to outputURL: URL,
        crop: WallpaperCrop
    ) throws {
        let native = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState != .unattached })?
            .screen.nativeBounds.size ?? CGSize(width: 1_206, height: 2_622)
        let target = CGSize(width: min(native.width, native.height), height: max(native.width, native.height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = render(sourceImage, targetSize: target, crop: crop, format: format)
        guard let data = image.jpegData(compressionQuality: 0.94) else {
            throw RenderError.encodingFailed
        }
        try data.write(to: outputURL, options: .atomic)
    }

    @MainActor
    static func render(
        _ sourceImage: UIImage,
        targetSize: CGSize,
        crop: WallpaperCrop,
        format: UIGraphicsImageRendererFormat? = nil
    ) -> UIImage {
        let rendererFormat = format ?? {
            let value = UIGraphicsImageRendererFormat()
            value.scale = 1
            value.opaque = true
            return value
        }()
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: rendererFormat)
        return renderer.image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: targetSize))
            sourceImage.draw(in: crop.drawRect(sourceSize: sourceImage.size, targetSize: targetSize))
        }
    }
}
