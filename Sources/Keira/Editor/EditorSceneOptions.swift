import Foundation

/// Only the fields exposed in the Scene inspector participate in an edit.
/// The original JSON remains the source of truth for all other settings,
/// including the metadata on scripted and user-controlled values.
struct EditorSceneOptions: Equatable, Sendable {
    enum Field: String, CaseIterable {
        case parallax = "cameraparallax", amount = "cameraparallaxamount"
        case delay = "cameraparallaxdelay", influence = "cameraparallaxmouseinfluence"
        case shake = "camerashake", amplitude = "camerashakeamplitude", speed = "camerashakespeed"
        case bloom, strength = "bloomstrength", threshold = "bloomthreshold"
        case hdr = "bloomhdr", hdrStrength = "bloomhdrstrength", hdrThreshold = "bloomhdrthreshold"
        case scatter = "bloomhdrscatter", levels = "bloomhdriterations"

        var title: String {
            switch self {
            case .parallax: "Camera Parallax"
            case .amount: "Amount"
            case .delay: "Delay"
            case .influence: "Mouse Influence"
            case .shake: "Camera Shake"
            case .amplitude: "Amplitude"
            case .speed: "Speed"
            case .bloom: "Bloom"
            case .hdr: "HDR"
            case .strength, .hdrStrength: "Strength"
            case .threshold, .hdrThreshold: "Threshold"
            case .scatter: "Scatter"
            case .levels: "Levels"
            }
        }

        var limits: ClosedRange<Double> {
            switch self {
            case .amount, .delay: 0...2
            case .influence: -1...1
            case .speed: 0...5
            case .strength, .hdrStrength: 0...8
            case .threshold, .hdrThreshold: 0...32
            case .levels: 1...6
            default: 0...1
            }
        }

        var fallback: Double {
            switch self {
            case .amount, .influence, .amplitude, .speed, .strength, .hdrStrength, .hdrThreshold: 1
            case .threshold: 0.7
            case .scatter: 0.65
            case .levels: 4
            default: 0
            }
        }

        var isToggle: Bool { self == .parallax || self == .shake || self == .bloom || self == .hdr }
    }

    private var values: [Field: Double] = [:]
    private(set) var linked = Set<String>()
    var background: SIMD3<Double>
    var bloomTint: SIMD3<Double>

    subscript(_ field: Field) -> Double {
        get { values[field] ?? field.fallback }
        set { values[field] = newValue }
    }

    subscript(enabled field: Field) -> Bool {
        get { self[field] != 0 }
        set { self[field] = newValue ? 1 : 0 }
    }

    init(general: [String: Any]) {
        background = EditorSceneColor.read(general["clearcolor"], fallback: .zero)
        bloomTint = EditorSceneColor.read(general["bloomtint"], fallback: SIMD3(repeating: 1))
        for field in Field.allCases {
            let raw = general[field.rawValue]
            let value = (raw as? [String: Any])?["value"] ?? raw
            let number = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
            let n = number.flatMap { $0.isFinite ? $0 : nil } ?? field.fallback
            self[field] = field.isToggle ? (n == 0 ? 0 : 1) : min(field.limits.upperBound, max(field.limits.lowerBound, n))
        }
        if general["bloom"] == nil { self[enabled: .bloom] = self[enabled: .hdr] }
        for key in Field.allCases.map(\.rawValue) + ["clearcolor", "bloomtint"] {
            if let wrapper = general[key] as? [String: Any],
               wrapper["user"] != nil || wrapper["script"] != nil || wrapper["animation"] != nil {
                linked.insert(key)
            }
        }
    }

    func apply(to general: inout [String: Any]) throws {
        let original = Self(general: general)
        func set(_ key: String, _ value: Any) {
            if var wrapper = general[key] as? [String: Any] {
                wrapper["value"] = value
                general[key] = wrapper
            } else { general[key] = value }
        }
        for field in Field.allCases {
            // When bloom is implicit, toggling HDR alone would also toggle bloom.
            let explicitBloom = field == .bloom && general["bloom"] == nil && original[.hdr] != self[.hdr]
            guard self[field] != original[field] || explicitBloom else { continue }
            let n = self[field]
            guard field.limits.contains(n), field != .levels || n.rounded() == n else {
                throw EditorFailure("Check the \(field.title) value in Scene Options.")
            }
            if field.isToggle { set(field.rawValue, n != 0) }
            else { set(field.rawValue, n) }
        }
        if background != original.background {
            set("clearcolor", try EditorSceneColor.encode(background, replacing: general["clearcolor"]))
        }
        if bloomTint != original.bloomTint {
            set("bloomtint", try EditorSceneColor.encode(bloomTint, replacing: general["bloomtint"]))
        }
    }
}

enum EditorSceneColor {
    static func read(_ raw: Any?, fallback: SIMD3<Double>) -> SIMD3<Double> {
        let value = (raw as? [String: Any])?["value"] ?? raw
        let numbers: [Double]
        if let values = value as? [Double] { numbers = values }
        else if let text = value as? String, text.utf8.count <= 256 {
            numbers = text.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
        } else { return fallback }
        guard numbers.count >= 3, numbers.prefix(3).allSatisfy(\.isFinite) else { return fallback }
        return SIMD3(numbers[0], numbers[1], numbers[2])
            .clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 1))
    }

    static func encode(_ color: SIMD3<Double>, replacing raw: Any?) throws -> Any {
        let rgb = [color.x, color.y, color.z]
        guard rgb.allSatisfy({ (0...1).contains($0) }) else { throw EditorFailure("Choose a valid color.") }
        let value = (raw as? [String: Any])?["value"] ?? raw
        if let array = value as? [Any] { return rgb.map { $0 as Any } + array.dropFirst(3) }
        var parts = rgb.map { String($0) }
        if let text = value as? String, text.utf8.count <= 256 {
            parts += text.split(whereSeparator: \.isWhitespace).dropFirst(3).map(String.init)
        }
        return parts.joined(separator: " ")
    }
}
