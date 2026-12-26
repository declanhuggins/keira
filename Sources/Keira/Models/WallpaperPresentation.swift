import Foundation

/// Keira-owned presentation controls that are stored independently for each wallpaper.
/// Wallpaper Engine user properties remain untouched and continue to be forwarded verbatim.
struct WallpaperPresentation: Codable, Equatable, Sendable {
    var scaling: WallpaperScaling = .fill
    // Older saved presentations always specified a concrete scale. Only new
    // presentations explicitly marked as inherited follow the playback default.
    var inheritsScaling: Bool?
    var muteOverride: Bool?

    static func inheriting(scale: WallpaperScaling) -> Self {
        var value = Self(scaling: scale)
        value.inheritsScaling = true
        return value
    }

    func resolved(scale: WallpaperScaling) -> Self {
        var value = self
        if inheritsScaling == true { value.scaling = scale }
        return value
    }

    func audioMuted(defaultMuted: Bool) -> Bool {
        (muteOverride ?? defaultMuted) || audioVolume <= 0.001
    }

    var pictureMode: ApplePictureMode = .automatic
    var audioVolume = 1.0
    var playbackRate = 1.0
    var horizontalPosition = 0.0
    var verticalPosition = 0.0
    var zoom = 1.0
    var isFlippedHorizontally = false
    var imageFilter: WallpaperImageFilter = .none
    var imageFilterStrength = 1.0
    var tintHex = "#000000"
    var tintStrength = 0.0
    var brightness = 0.0
    var contrast = 1.0
    var saturation = 1.0
    var hueShift = 0.0

    static let `default` = WallpaperPresentation()

    var isDefault: Bool { self == .default }

    mutating func normalize() {
        audioVolume = audioVolume.clamped(to: 0 ... 1)
        playbackRate = playbackRate.clamped(to: 0.25 ... 2)
        horizontalPosition = horizontalPosition.clamped(to: -1 ... 1)
        verticalPosition = verticalPosition.clamped(to: -1 ... 1)
        zoom = zoom.clamped(to: 0.1 ... 4)
        imageFilterStrength = imageFilterStrength.isFinite ? imageFilterStrength.clamped(to: 0 ... 1) : 1
        tintStrength = tintStrength.clamped(to: 0 ... 1)
        brightness = brightness.clamped(to: -1 ... 1)
        contrast = contrast.clamped(to: 0 ... 2)
        saturation = saturation.clamped(to: 0 ... 2)
        hueShift = hueShift.clamped(to: -180 ... 180)
        if !Self.isValidHexColor(tintHex) { tintHex = Self.default.tintHex }
    }

    init(
        scaling: WallpaperScaling = .fill,
        audioVolume: Double = 1,
        playbackRate: Double = 1,
        horizontalPosition: Double = 0,
        verticalPosition: Double = 0,
        zoom: Double = 1,
        isFlippedHorizontally: Bool = false,
        imageFilter: WallpaperImageFilter = .none,
        imageFilterStrength: Double = 1,
        tintHex: String = "#000000",
        tintStrength: Double = 0,
        brightness: Double = 0,
        contrast: Double = 1,
        saturation: Double = 1,
        hueShift: Double = 0
    ) {
        self.scaling = scaling
        self.audioVolume = audioVolume
        self.playbackRate = playbackRate
        self.horizontalPosition = horizontalPosition
        self.verticalPosition = verticalPosition
        self.zoom = zoom
        self.isFlippedHorizontally = isFlippedHorizontally
        self.imageFilter = imageFilter
        self.imageFilterStrength = imageFilterStrength
        self.tintHex = tintHex
        self.tintStrength = tintStrength
        self.brightness = brightness
        self.contrast = contrast
        self.saturation = saturation
        self.hueShift = hueShift
    }

    private enum CodingKeys: String, CodingKey {
        case inheritsScaling, muteOverride
        case scaling, pictureMode, audioVolume, playbackRate, horizontalPosition, verticalPosition, zoom
        case isFlippedHorizontally, imageFilter, imageFilterStrength, tintHex, tintStrength
        case brightness, contrast, saturation, hueShift
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        inheritsScaling = try values.decodeIfPresent(Bool.self, forKey: .inheritsScaling)
        muteOverride = try values.decodeIfPresent(Bool.self, forKey: .muteOverride)
        scaling = try values.decodeIfPresent(WallpaperScaling.self, forKey: .scaling) ?? .fill
        pictureMode = try values.decodeIfPresent(ApplePictureMode.self, forKey: .pictureMode) ?? .automatic
        audioVolume = try values.decodeIfPresent(Double.self, forKey: .audioVolume) ?? 1
        playbackRate = try values.decodeIfPresent(Double.self, forKey: .playbackRate) ?? 1
        horizontalPosition = try values.decodeIfPresent(Double.self, forKey: .horizontalPosition) ?? 0
        verticalPosition = try values.decodeIfPresent(Double.self, forKey: .verticalPosition) ?? 0
        zoom = try values.decodeIfPresent(Double.self, forKey: .zoom) ?? 1
        isFlippedHorizontally = try values.decodeIfPresent(Bool.self, forKey: .isFlippedHorizontally) ?? false
        imageFilter = try values.decodeIfPresent(WallpaperImageFilter.self, forKey: .imageFilter) ?? .none
        imageFilterStrength = try values.decodeIfPresent(Double.self, forKey: .imageFilterStrength) ?? 1
        tintHex = try values.decodeIfPresent(String.self, forKey: .tintHex) ?? "#000000"
        tintStrength = try values.decodeIfPresent(Double.self, forKey: .tintStrength) ?? 0
        brightness = try values.decodeIfPresent(Double.self, forKey: .brightness) ?? 0
        contrast = try values.decodeIfPresent(Double.self, forKey: .contrast) ?? 1
        saturation = try values.decodeIfPresent(Double.self, forKey: .saturation) ?? 1
        hueShift = try values.decodeIfPresent(Double.self, forKey: .hueShift) ?? 0
    }

    private static func isValidHexColor(_ value: String) -> Bool {
        guard value.count == 7, value.first == "#" else { return false }
        return value.dropFirst().allSatisfy(\.isHexDigit)
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, self))
    }
}
