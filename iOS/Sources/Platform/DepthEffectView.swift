import CoreImage
import CoreMotion
import SwiftUI
import UIKit
import Vision

struct DepthLayers: @unchecked Sendable {
    let background: UIImage
    let foreground: UIImage
}

enum DepthSubjectMaskError: Error {
    case unreadableImage
    case noSubject
}

struct DepthSubjectMask: @unchecked Sendable {
    let sourceImage: UIImage
    let cgImage: CGImage
    let pixelBuffer: CVPixelBuffer
}

/// One segmentation boundary feeds both the interactive parallax preview and
/// the exported HEIC disparity map. Keeping those consumers on the same mask
/// prevents the on-device layers from disagreeing with the saved result.
enum DepthSubjectMaskBuilder {
    static func build(from url: URL, maximumPixelSize: Int) throws -> DepthSubjectMask {
        guard !Task.isCancelled else { throw CancellationError() }
        guard let image = SafeImageLoader.imageSynchronously(
            at: url,
            maximumPixelSize: maximumPixelSize
        ), let cgImage = image.cgImage else {
            throw DepthSubjectMaskError.unreadableImage
        }
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard !Task.isCancelled else { throw CancellationError() }
        guard let observation = request.results?.first,
              !observation.allInstances.isEmpty else {
            throw DepthSubjectMaskError.noSubject
        }
        return DepthSubjectMask(
            sourceImage: image,
            cgImage: cgImage,
            pixelBuffer: try observation.generateScaledMaskForImage(
                forInstances: observation.allInstances,
                from: handler
            )
        )
    }
}

enum DepthLayerBuilder {
    static func build(from url: URL) async -> DepthLayers? {
        let work = Task<DepthLayers?, Never>.detached(priority: .userInitiated) {
            do {
                guard !Task.isCancelled else { return nil }
                let subject = try DepthSubjectMaskBuilder.build(
                    from: url,
                    maximumPixelSize: 3_072
                )
                guard !Task.isCancelled else { return nil }
                let source = CIImage(cgImage: subject.cgImage)
                let scaledMask = CIImage(cvPixelBuffer: subject.pixelBuffer)
                    .transformed(by: CGAffineTransform(
                        scaleX: source.extent.width
                            / CGFloat(CVPixelBufferGetWidth(subject.pixelBuffer)),
                        y: source.extent.height
                            / CGFloat(CVPixelBufferGetHeight(subject.pixelBuffer))
                    ))
                    .cropped(to: source.extent)
                let edgeMask = scaledMask
                    .clampedToExtent()
                    .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 1.35])
                    .cropped(to: source.extent)
                let clear = CIImage(color: .clear).cropped(to: source.extent)

                guard let foregroundBlend = CIFilter(name: "CIBlendWithMask") else { return nil }
                foregroundBlend.setValue(source, forKey: kCIInputImageKey)
                foregroundBlend.setValue(clear, forKey: kCIInputBackgroundImageKey)
                foregroundBlend.setValue(edgeMask, forKey: kCIInputMaskImageKey)
                guard let foregroundCI = foregroundBlend.outputImage else { return nil }

                // A transparent foreground alone is not enough for parallax:
                // moving it would reveal a duplicate subject in the source
                // image. Replace an expanded subject region with a bounded
                // blurred fill so the background and foreground are genuinely
                // independent layers. Authored Scene/Web depth is unavailable
                // in a static preview, so this is a deterministic mobile
                // fallback rather than a claim to reconstruct its 3D scene.
                let repairRadius = min(36, max(16, source.extent.width * 0.018))
                let expandedMask = edgeMask
                    .applyingFilter("CIMorphologyMaximum", parameters: [
                        kCIInputRadiusKey: min(24, max(10, repairRadius * 0.55)),
                    ])
                    .cropped(to: source.extent)
                let repairedFill = source
                    .clampedToExtent()
                    .applyingFilter("CIGaussianBlur", parameters: [
                        kCIInputRadiusKey: repairRadius,
                    ])
                    .cropped(to: source.extent)
                guard let backgroundBlend = CIFilter(name: "CIBlendWithMask") else { return nil }
                backgroundBlend.setValue(repairedFill, forKey: kCIInputImageKey)
                backgroundBlend.setValue(source, forKey: kCIInputBackgroundImageKey)
                backgroundBlend.setValue(expandedMask, forKey: kCIInputMaskImageKey)
                guard let backgroundCI = backgroundBlend.outputImage else { return nil }
                guard !Task.isCancelled else { return nil }

                let context = CIContext(options: [.cacheIntermediates: true])
                guard let foregroundCG = context.createCGImage(foregroundCI, from: source.extent),
                      let backgroundCG = context.createCGImage(backgroundCI, from: source.extent) else {
                    return nil
                }
                return DepthLayers(
                    background: UIImage(cgImage: backgroundCG, scale: 1, orientation: .up),
                    foreground: UIImage(cgImage: foregroundCG, scale: 1, orientation: .up)
                )
            } catch {
                return nil
            }
        }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }
}

@MainActor
final class MotionParallaxModel: ObservableObject, @unchecked Sendable {
    @Published private(set) var offset: CGSize = .zero
    private let manager = CMMotionManager()

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1 / 30
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let motion else { return }
            self?.offset = CGSize(
                width: max(-1, min(1, motion.attitude.roll)) * 12,
                height: max(-1, min(1, motion.attitude.pitch)) * 12
            )
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        offset = .zero
    }
}

struct DepthEffectView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let imageURL: URL
    /// Keira cannot reproduce Apple's private PosterBoard clock typography or
    /// layout. Callers may opt into a clearly illustrative clock, but the
    /// wallpaper player defaults to an honest artwork-only preview.
    var showsClock = false
    var motionEnabled = true

    @State private var layers: DepthLayers?
    @State private var fallbackImage: UIImage?
    @State private var dragOffset: CGSize = .zero
    @StateObject private var motion = MotionParallaxModel()

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let layers {
                    Image(uiImage: layers.background)
                        .resizable()
                        .scaledToFill()
                        .scaleEffect(1.12)
                        .offset(x: -combinedOffset.width * 0.32, y: -combinedOffset.height * 0.32)
                        .blur(radius: 0.25)
                    if showsClock {
                        MobileLockScreenClockOverlay()
                    }
                    Image(uiImage: layers.foreground)
                        .resizable()
                        .scaledToFill()
                        .scaleEffect(1.075)
                        .offset(x: combinedOffset.width, y: combinedOffset.height)
                        .shadow(color: .black.opacity(0.2), radius: 12, y: 8)
                } else if let image = fallbackImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .scaleEffect(1.04)
                } else {
                    ArtworkPlaceholder(kind: .unknown)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        guard effectiveMotionEnabled else { return }
                        dragOffset = CGSize(
                            width: max(-18, min(18, value.translation.width / 8)),
                            height: max(-18, min(18, value.translation.height / 8))
                        )
                    }
                    .onEnded { _ in
                        withAnimation(.spring(duration: 0.55, bounce: 0.25)) { dragOffset = .zero }
                    }
            )
        }
        .task(id: imageURL) {
            let requestedURL = imageURL
            layers = nil
            fallbackImage = nil
            let builtLayers = await DepthLayerBuilder.build(from: imageURL)
            guard !Task.isCancelled, requestedURL == imageURL else { return }
            layers = builtLayers
            if let builtLayers {
                fallbackImage = builtLayers.background
            } else {
                let fallback = await SafeImageLoader.image(
                    at: requestedURL,
                    maximumPixelSize: 3_072
                )
                guard !Task.isCancelled, requestedURL == imageURL else { return }
                fallbackImage = fallback
            }
        }
        .onAppear { updateMotionState() }
        .onDisappear { motion.stop() }
        .onChange(of: motionEnabled) { _, _ in updateMotionState() }
        .onChange(of: reduceMotion) { _, _ in updateMotionState() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Depth preview")
        .accessibilityHint(
            effectiveMotionEnabled
                ? "Drag the wallpaper to preview foreground separation"
                : "Shows static foreground separation while motion effects are disabled"
        )
    }

    private var combinedOffset: CGSize {
        guard effectiveMotionEnabled else { return .zero }
        return CGSize(
            width: dragOffset.width + motion.offset.width,
            height: dragOffset.height + motion.offset.height
        )
    }

    private var effectiveMotionEnabled: Bool {
        motionEnabled && !reduceMotion
    }

    private func updateMotionState() {
        if effectiveMotionEnabled {
            motion.start()
        } else {
            motion.stop()
            dragOffset = .zero
        }
    }

}

/// A truthful, live Lock Screen composition aid. Apple owns the final
/// PosterBoard typography and may reposition it after export, so Keira labels
/// the containing screen as a preview and uses the current device time rather
/// than presenting a hard-coded marketing clock.
struct MobileLockScreenClockOverlay: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(spacing: -4) {
                Text(context.date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.subheadline.weight(.semibold))
                Text(context.date.formatted(.dateTime.hour().minute()))
                    .font(.system(size: 76, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .tracking(-3)
            }
            .foregroundStyle(.white.opacity(0.92))
            .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 104)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Lock Screen preview")
        }
    }
}
