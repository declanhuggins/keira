// SPDX-License-Identifier: MIT
import CoreImage
import Foundation
import ImageIO
import KeiraFilters
import Metal
import SceneDrawing
import SceneInput
import UniformTypeIdentifiers

/// A graph and its filters have one owner at a time. Replacement graphs are
/// warmed on a worker and transferred to the main actor only after a GPU read.
final class SceneFrames {
    let composition: SceneComposition
    private(set) var config: Launch
    private var filters: [CIFilter] = []
    private var tint: CIImage?

    init(config: Launch, commandQueue: MTLCommandQueue? = nil) throws {
        self.config = config
        let archive = try SceneArchive(manifestURL: config.project, assetsURL: config.assets,
                                       generateNoiseFields: true)
        composition = try SceneComposition(archive: archive, properties: config.properties,
                                           sceneScriptEnabled: config.scripts, postProcessing: config.postProcessing,
                                           shadows: config.shadows, reflections: config.reflections,
                                           volumetrics: config.volumetrics, useSavedScriptValues: true,
                                           instancedParticles: true, commandQueue: commandQueue,
                                           sampling: config.sampling)
        if composition.disabledScriptCount > 0 {
            let count = composition.disabledScriptCount
            let message = "Using saved values for \(count) SceneScript binding\(count == 1 ? "" : "s").\n"
            FileHandle.standardError.write(Data(message.utf8))
        }
        configure(config)
    }

    func configure(_ new: Launch) {
        config = new
        // The extension owns color and (unless requested) viewport transforms
        // for a native surface. Applying them here too doubles their strength.
        guard new.session == nil else { return }
        filters = WallpaperFilterPipeline.filters(
            forPreset: new.filter, strength: new.filterStrength, brightness: new.adjustments.brightness,
            contrast: new.adjustments.contrast, saturation: new.adjustments.saturation, hueShift: new.hue
        )
        let rgb = new.tint
        tint = new.tintStrength > 0.001 ? CIImage(color: CIColor(
            red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: new.tintStrength
        )) : nil
    }

    func mute(_ muted: Bool) { config.muted = muted }

    struct Frame {
        let source: CIImage
        let inputSize: CGSize
        let viewport: CGRect
        let presentation: CGAffineTransform
    }

    func image(at seconds: Double, bounds: CGRect, scale: Double, pointer: CGPoint?,
               spectrum: [Float], consumingQueue: MTLCommandQueue? = nil) throws -> CIImage {
        try image(for: frame(at: seconds, bounds: bounds, scale: scale, pointer: pointer,
                             spectrum: spectrum, consumingQueue: consumingQueue), bounds: bounds)
    }

    func frame(at seconds: Double, bounds: CGRect, scale: Double, pointer: CGPoint?,
               spectrum: [Float], pointerDown: Bool = false, consumingQueue: MTLCommandQueue?) throws -> Frame {
        let canvas = composition.canvasSize
        let fit = min(bounds.width / canvas.width, bounds.height / canvas.height)
        let fitted = CGSize(width: max(1, (canvas.width * fit).rounded()),
                            height: max(1, (canvas.height * fit).rounded()))
        let stretch = config.scaling == 0 && !composition.requiresLinearColor
        let target = config.scaling == 2 || stretch ? bounds.size : fitted
        let extent = CGSize(width: max(1, (target.width * scale).rounded()),
                            height: max(1, (target.height * scale).rounded()))
        let output = config.scaling == 1 ? target : bounds.size
        let viewport = CGRect(x: (bounds.width - output.width) / 2, y: (bounds.height - output.height) / 2,
                              width: output.width, height: output.height)
        let presentation = config.session == nil || config.framePixels ? config.transform(in: bounds.size) : .identity
        let localPointer = pointer.map { point in
            // Host input is top-left normalized. Undo the bottom-left CI
            // presentation first, then the fitted rectangle. Keep positions
            // outside the artwork out of range so bars cannot trigger hits.
            guard (0...1).contains(point.x), (0...1).contains(point.y),
                  output != bounds.size || !presentation.isIdentity else { return point }
            let pixel = CGPoint(x: point.x * bounds.width, y: (1 - point.y) * bounds.height)
                .applying(presentation.inverted())
            return CGPoint(x: (pixel.x - viewport.minX) / viewport.width,
                           y: (viewport.maxY - pixel.y) / viewport.height)
        }
        let image = try composition.frame(at: seconds, size: extent, pointer: pointer, spectrum: spectrum,
                                         screenSize: bounds.size, stretch: stretch, fitWorkingSet: true, pointerDown: pointerDown,
                                         hitPointer: localPointer, consumingQueue: consumingQueue)
        return Frame(source: image, inputSize: image.extent.size, viewport: viewport, presentation: presentation)
    }

    /// Only the final full-viewport SDR copy and upscale can skip the CI graph.
    /// Native surfaces owned by the extension may already have host-side framing.
    func canPresentDirectly(_ frame: Frame, bounds: CGRect) -> Bool {
        !composition.requiresLinearColor && frame.viewport.size == bounds.size &&
            frame.source.extent == CGRect(origin: .zero, size: frame.inputSize) &&
            filters.isEmpty && tint == nil && frame.presentation.isIdentity
    }

    func image(for frame: Frame, bounds: CGRect) throws -> CIImage {
        var image = frame.source
        let viewport = frame.viewport
        let output = viewport.size, extent = frame.inputSize
        if output != extent {
            let sx = output.width / extent.width
            let sy = output.height / extent.height
            image = image.clampedToExtent()
                .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy])
                .cropped(to: CGRect(origin: .zero, size: output))
        }
        image = image.transformed(by: CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
        if !filters.isEmpty {
            image = image.clampedToExtent()
            for filter in filters {
                filter.setValue(image, forKey: kCIInputImageKey)
                guard let filtered = filter.outputImage else { throw ProviderError.frame }
                image = filtered
            }
            image = image.cropped(to: viewport)
        }
        if !frame.presentation.isIdentity { image = image.transformed(by: frame.presentation) }
        if let tint { image = tint.composited(over: image) }
        let background = config.preview && output != bounds.size ? CIColor.clear : .black
        return image.composited(over: CIImage(color: background)).cropped(to: bounds)
    }
}

/// Lower quality only after a sustained overrun. Recover more slowly than we
/// back off. Timings exclude the time spent idle between frames.
struct RenderBudget {
    private(set) var scale: Double
    let measuresGPU: Bool
    private let frameSeconds: Double
    private var late = 0
    private var early = 0

    init(config: Launch) {
        scale = config.resolution
        measuresGPU = config.adaptive && config.resolution == 1
        frameSeconds = 1 / Double(config.fps)
    }

    mutating func observe(_ duration: Double) {
        guard measuresGPU, duration.isFinite, duration > 0 else { return }
        late = duration > frameSeconds * 1.05 ? late + 1 : 0
        early = duration < frameSeconds * 0.65 ? early + 1 : 0
        if late >= 8 {
            scale = max(0.5, scale - 0.125)
            late = 0
        } else if early >= 90 {
            scale = min(1, scale + 0.125)
            early = 0
        }
    }
}

struct FrozenFrame: Sendable {
    let image: CGImage

    init(_ frame: CIImage, gpu: CIContext, bounds: CGRect) throws {
        guard let result = gpu.createCGImage(frame, from: bounds, format: .RGBA8,
                                            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, deferred: false)
        else { throw ProviderError.frame }
        image = result
    }

    func save(to url: URL) throws {
        let bytes = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { throw ProviderError.output }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer), bytes.length > 0, bytes.length <= 96 * 1024 * 1024
        else { throw ProviderError.output }
        try ProviderDirectory(url.deletingLastPathComponent()).publish(bytes as Data, as: url.lastPathComponent,
                                                                     replace: false)
    }
}
