// SPDX-License-Identifier: MIT
import Accelerate
public import CoreImage
import os

/// Compiled independently into the Mac host, Scene helper and wallpaper extension.
/// Only immutable color data is cached. Each layer owns its mutable CIFilters.
@objc(KEIRAImageFilters)
public final class WallpaperFilterPipeline: NSObject {
    private static let palettes = OSAllocatedUnfairLock(initialState: [WallpaperImageFilter: [Float]]())

    private static func palette(_ preset: WallpaperImageFilter) -> [Float] {
        if let cached = palettes.withLock({ $0[preset] }) { return cached }
        let samples = preset.makePalette()
        palettes.withLock { $0[preset] = samples }
        return samples
    }

    private static func cube(_ preset: WallpaperImageFilter, strength: Double) -> CIFilter {
        var samples = palette(preset)
        if strength < 1 {
            samples = vDSP.linearInterpolate(palette(.none), samples, using: Float(strength))
        }
        return CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
            "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!,
            "inputCubeDimension": WallpaperImageFilter.paletteDimension,
            "inputCubeData": samples.withUnsafeBytes { Data($0) }
        ])!
    }

    static func presetFilters(
        _ preset: WallpaperImageFilter, strength: Double, radiusScale: Double = 1
    ) -> [CIFilter] {
        guard preset != .none, strength.isFinite, strength > 0 else { return [] }
        let amount = min(1, strength)
        let grade = cube(preset, strength: amount)
        func sharpen(_ sharpness: Double) -> CIFilter {
            CIFilter(name: "CISharpenLuminance", parameters: [kCIInputSharpnessKey: sharpness * amount])!
        }
        func glow(radius: Double, intensity: Double) -> CIFilter {
            CIFilter(name: "CIBloom", parameters: [
                kCIInputRadiusKey: radius * radiusScale, kCIInputIntensityKey: intensity * amount
            ])!
        }

        switch preset {
        case .hybridThermal:
            return [sharpen(0.9), grade, glow(radius: 4, intensity: 0.25)]
        case .nightVision:
            let vignette = CIFilter(name: "CIVignette", parameters: [
                kCIInputIntensityKey: 1.6 * amount, kCIInputRadiusKey: 1.5
            ])!
            return [sharpen(0.65), grade, vignette]
        case .neonTrace:
            // Blend identity into a signed Laplacian. Uniform surfaces approach
            // linear 0.214 (sRGB 0.5), with opposite colors on either side of edges.
            let k = CGFloat(amount * 1.65)
            let weights: [CGFloat] = [0, -k, 0, -k, 4 * k + 1 - amount, -k, 0, -k, 0]
            let detail = CIFilter(name: "CIConvolutionRGB3X3", parameters: [
                kCIInputWeightsKey: CIVector(values: weights, count: weights.count),
                kCIInputBiasKey: 0.214041 * amount
            ])!
            return [detail, grade, glow(radius: 6, intensity: 0.65)]
        case .inkPrint:
            return [sharpen(0.72), grade]
        case .glassMosaic:
            let glass = CIFilter(name: "CICrystallize", parameters: [kCIInputRadiusKey: 1 + 14 * amount * radiusScale])!
            return [glass, grade]
        case .dreamBloom:
            return [grade, glow(radius: 14, intensity: 0.72)]
        case .softFocus:
            let blur = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 12 * amount * radiusScale])!
            return [blur, grade]
        default:
            return [grade]
        }
    }

    @objc(filtersForPreset:strength:brightness:contrast:saturation:hueShift:)
    public static func filters(
        forPreset name: String, strength: Double, brightness: Double,
        contrast: Double, saturation: Double, hueShift: Double
    ) -> [CIFilter] {
        var filters = presetFilters(WallpaperImageFilter(rawValue: name) ?? .none, strength: strength)
        if brightness != 0 || contrast != 1 || saturation != 1 {
            filters.append(CIFilter(name: "CIColorControls", parameters: [
                kCIInputBrightnessKey: min(1, max(-1, brightness)),
                kCIInputContrastKey: min(2, max(0, contrast)),
                kCIInputSaturationKey: min(2, max(0, saturation))
            ])!)
        }
        if hueShift != 0 {
            filters.append(CIFilter(name: "CIHueAdjust", parameters: [
                kCIInputAngleKey: min(180, max(-180, hueShift)) * .pi / 180
            ])!)
        }
        return filters
    }
}
