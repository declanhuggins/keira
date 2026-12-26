import AVFoundation
import SwiftUI
import UIKit

struct WallpaperCropPreview: View {
    let project: WallpaperProject
    let sourceData: Data?
    @Binding var crop: WallpaperCrop

    @State private var image: UIImage?
    @GestureState private var dragTranslation = CGSize.zero
    @GestureState private var magnification: CGFloat = 1

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                if let image {
                    cropImage(image, targetSize: proxy.size)
                } else {
                    ArtworkPlaceholder(kind: project.kind)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                freeDrag(sourceSize: image?.size ?? .zero, targetSize: proxy.size),
                including: crop.mode == .free ? .all : .subviews
            )
            .simultaneousGesture(
                freeMagnification,
                including: crop.mode == .free ? .all : .subviews
            )
            .accessibilityLabel("Crop preview of \(project.title)")
            .accessibilityHint(crop.mode == .free ? "Drag to position and pinch to zoom" : "Choose Free to position the wallpaper")
        }
        .task(id: previewSourceID) {
            image = await loadPreviewImage()
        }
    }

    @ViewBuilder
    private func cropImage(_ image: UIImage, targetSize: CGSize) -> some View {
        let previewCrop = transientCrop(
            sourceSize: image.size,
            targetSize: targetSize
        )
        let rect = previewCrop.drawRect(sourceSize: image.size, targetSize: targetSize)
        Image(uiImage: image)
            .resizable()
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
    }

    private var previewSourceID: String {
        if let sourceData {
            return "desktop:\(sourceData.count)"
        }
        if project.kind == .video, let entryURL = project.entryURL {
            return "video:\(entryURL.path)"
        }
        return "image:\((project.preferredStillURL ?? project.previewURL)?.path ?? "missing")"
    }

    private func loadPreviewImage() async -> UIImage? {
        if let sourceData,
           let image = await SafeImageLoader.image(data: sourceData, maximumPixelSize: 4_096) {
            return image
        }
        if project.kind == .video, let entryURL = project.entryURL,
           let frame = await videoFrame(at: entryURL) {
            return frame
        }
        guard let url = project.preferredStillURL ?? project.previewURL else { return nil }
        return await SafeImageLoader.image(at: url, maximumPixelSize: 2_048)
    }

    private func videoFrame(at url: URL) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        do {
            let duration = try await asset.load(.duration)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 2_048, height: 2_048)
            let seconds = max(0, min(1.5, duration.seconds / 2))
            let result = try await generator.image(
                at: CMTime(seconds: seconds, preferredTimescale: 600)
            )
            return UIImage(cgImage: result.image)
        } catch {
            return nil
        }
    }

    private func transientCrop(sourceSize: CGSize, targetSize: CGSize) -> WallpaperCrop {
        var value = crop
        guard value.mode == .free else { return value }
        value.zoom = (value.zoom * magnification).clamped(to: 1 ... 4)
        return value.applyingDrag(
            dragTranslation,
            sourceSize: sourceSize,
            targetSize: targetSize
        )
    }

    private func freeDrag(sourceSize: CGSize, targetSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .updating($dragTranslation) { value, state, _ in
                guard crop.mode == .free else { return }
                state = value.translation
            }
            .onEnded { value in
                guard crop.mode == .free else { return }
                crop = crop.applyingDrag(
                    value.translation,
                    sourceSize: sourceSize,
                    targetSize: targetSize
                )
            }
    }

    private var freeMagnification: some Gesture {
        MagnifyGesture()
            .updating($magnification) { value, state, _ in
                guard crop.mode == .free else { return }
                state = value.magnification
            }
            .onEnded { value in
                guard crop.mode == .free else { return }
                crop.zoom = (crop.zoom * value.magnification).clamped(to: 1 ... 4)
            }
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
