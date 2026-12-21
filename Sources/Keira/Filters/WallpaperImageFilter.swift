// SPDX-License-Identifier: MIT
import Foundation

/// Stable identifiers shared by saved presentations and the Scene protocol.
enum WallpaperImageFilter: String, CaseIterable, Codable, Sendable, Identifiable {
    case none
    case vibrantContrast = "k23_b"
    case vibrantDarkness = "lutx32_adventure"
    case colorBoost = "lutx32_coloration"
    case shadowBoost = "simple_film"
    case moonLight = "lutx32_bluenavy"
    case lateNight = "80s_post-apocalyptic_action"
    case desert = "desert_4"
    case middaySun = "desperado"
    case sunrise = "lutx32_dusk"
    case honey = "lutx32_honeyb"
    case autumn = "lutx32_sandyskyd"
    case sepiaModern = "lutx32_slate"
    case western = "lutx32_westernf"
    case sunset = "setting_sun"
    case colorCrush = "tower"
    case amber = "lutx32_amber"
    case toxicGreen = "aliens_2"
    case daisy = "lutx32_daisy"
    case emerald = "lutx32_emeraldd"
    case overcast = "lutx32_ferne"
    case blueshift = "lutx32_backsea"
    case beach = "lutx32_beach"
    case studioLighting = "lutx32_studio"
    case wasteland = "sharp_wasteland"
    case retroHandheld = "gamebob_2"

    case hybridThermal = "keira_hybrid_thermal"
    case nightVision = "keira_night_vision"
    case neonTrace = "keira_neon_trace"
    case inkPrint = "keira_ink_print"
    case glassMosaic = "keira_glass_mosaic"
    case dreamBloom = "keira_dream_bloom"
    case silverScreen = "keira_silver_screen"
    case softFocus = "keira_soft_focus"

    var isKeiraEffect: Bool { rawValue.hasPrefix("keira_") }
    static let keiraEffects = allCases.filter(\.isKeiraEffect)
    static let wallpaperEngineFilters = allCases.filter { $0 != .none && !$0.isKeiraEffect }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "None"
        case .vibrantContrast: "Vibrant Contrast"
        case .vibrantDarkness: "Vibrant Darkness"
        case .colorBoost: "Color Boost"
        case .shadowBoost: "Shadow Boost"
        case .moonLight: "Moon Light"
        case .lateNight: "Late Night"
        case .desert: "Desert"
        case .middaySun: "Midday Sun"
        case .sunrise: "Sunrise"
        case .honey: "Honey"
        case .autumn: "Autumn"
        case .sepiaModern: "Sepia Modern"
        case .western: "Western"
        case .sunset: "Sunset"
        case .colorCrush: "Color Crush"
        case .amber: "Amber"
        case .toxicGreen: "Toxic Green"
        case .daisy: "Daisy"
        case .emerald: "Emerald"
        case .overcast: "Overcast"
        case .blueshift: "Blueshift"
        case .beach: "Beach"
        case .studioLighting: "Studio Lighting"
        case .wasteland: "Wasteland"
        case .retroHandheld: "Retro Handheld"
        case .hybridThermal: "Hybrid Thermal"
        case .nightVision: "Night Vision"
        case .neonTrace: "Neon Trace"
        case .inkPrint: "Ink Print"
        case .glassMosaic: "Glass Mosaic"
        case .dreamBloom: "Dream Bloom"
        case .silverScreen: "Silver Screen"
        case .softFocus: "Soft Focus"
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if let value = Self(rawValue: raw) {
            self = value
            return
        }
        // Migrate Keira's short-lived pre-parity filter vocabulary.
        self = switch raw {
        case "vivid", "chrome": .vibrantContrast
        case "dramatic", "noir": .vibrantDarkness
        case "sepia": .sepiaModern
        case "fade", "tonal": .overcast
        case "instant", "process", "transfer": .colorBoost
        case "mono", "grayscale": .shadowBoost
        case "bloom": .studioLighting
        case "gloom": .lateNight
        case "sharpen", "unsharpMask", "edges", "edgeWork", "lineOverlay": .wasteland
        case "invert", "posterize", "comic", "crystallize", "pointillize": .colorCrush
        default: .none
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
