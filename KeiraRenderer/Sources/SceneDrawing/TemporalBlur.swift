// SPDX-License-Identifier: MIT
import CoreImage

/// A two-pass motion trail refers to its own prior output. Never look up
/// arbitrary framebuffer names, and never keep the lazy CI graph across ticks.
final class TemporalBlur {
    private let rate: Track
    private let mask: Texture?
    private let renderer: SurfaceRenderer
    private var historyPixels = 0
    private var time: Double?
    private var current: CIImage?
    private var history: CIImage?
    private var bounds = CGRect.zero
    private var elapsed = 0.0

    init(_ passes: [Object], bindings: Bindings, resources: SceneResources) throws {
        guard passes.count == 2, Set(passes[1].keys).isSubset(of: ["id"]) else {
            throw SceneDrawingError.unsupported("motion trail passes")
        }
        let pass = passes[0]
        try pass.rejectActive(["command", "target", "bind"])
        let values = pass["constantshadervalues"] as? Object ?? [:]
        rate = try bindings.track(values, "rate", Vector(repeating: 0.8))
        guard let slots = (pass["textures"] ?? []) as? [Any], slots.count <= 3 else {
            throw SceneDrawingError.invalid("motion trail inputs")
        }
        var image: Texture?
        for (i, slot) in slots.enumerated() {
            if slot is NSNull || slot as? String == "" { continue }
            guard let path = slot as? String else { throw SceneDrawingError.invalid("motion trail input") }
            if i == 1, path.lowercased().wholeMatch(of: /_rt_fullcompobuffer1(_fullscreen)?(_[0-9]{1,12}){0,2}/) != nil {
                continue
            }
            guard i == 2, !path.lowercased().hasPrefix("_rt_") else {
                throw SceneDrawingError.invalid("motion trail sampler")
            }
            image = try resources.image(path)
        }
        mask = image
        renderer = try resources.surfaceRenderer()
    }

    func apply(to input: CIImage, at seconds: Double) throws -> CIImage {
        let rect = input.extent
        if let time, seconds < time || seconds - time > 0.5 || bounds != rect {
            current = nil
            history = nil
        }
        if seconds != time || rect != bounds {
            elapsed = seconds - (time ?? seconds)
            history = current
            time = seconds
            bounds = rect
        }
        var result = input
        func fit(_ image: CIImage) -> CIImage {
            let scale = CGAffineTransform(scaleX: rect.width / image.extent.width, y: rect.height / image.extent.height)
            return image.transformed(by: scale).transformed(by: .init(translationX: rect.minX, y: rect.minY))
        }
        if let history {
            // Accumulation rate weights the incoming image. At 1 the
            // previous image must disappear entirely on the next tick.
            let retention = pow(1 - rate.at(seconds).x.clamped(to: 0.001...1), 60 * elapsed)
            let mixed = input.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: fit(history), kCIInputTimeKey: retention
            ]).cropped(to: rect)
            if let mask {
                result = mixed.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: input, kCIInputMaskImageKey: fit(mask.frame(at: seconds))
                ]).cropped(to: rect)
            } else { result = mixed }
        }
        current = try renderer.historyImage(result, reservation: &historyPixels)
        return result
    }
}
