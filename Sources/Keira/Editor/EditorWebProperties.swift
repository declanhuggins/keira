import Foundation

/// A binding belongs to its layer. Reordering or renaming a layer keeps the
/// published keys stable, while copying a layer gives all its controls new keys.
struct EditorWebBinding: Codable, Equatable, Identifiable, Sendable {
    enum Field: String, Codable, CaseIterable, Sendable {
        case visible, color, text, shape, particle, count, size, speed, wind, strength
        case mediaField, style, channel, bars, gain, gap, smoothing
        case opacity, offsetX, offsetY, blend, crop, glow, parallax

        var label: String {
            switch self {
            case .visible: "Visibility"
            case .mediaField: "Music details"
            case .style: "Layout"
            case .gap: "Spacing"
            case .particle: "Emitter"
            case .size: "Radius"
            case .offsetX: "X offset (%)"
            case .offsetY: "Y offset (%)"
            default: rawValue.capitalized
            }
        }

        func applies(to layer: EditorLayer) -> Bool {
            switch self {
            case .color: !layer.usesTexture
            case .text: layer.kind == .text
            case .mediaField: layer.kind == .nowPlaying
            case .style, .channel, .bars, .gain, .gap, .smoothing: layer.kind == .spectrum
            case .shape: layer.kind == .shape
            case .particle, .count, .size, .wind: layer.kind == .particles
            case .strength: layer.usesTexture && !layer.fragment.isEmpty
            case .speed: [.particles, .model, .shader].contains(layer.kind) || (layer.usesTexture && !layer.fragment.isEmpty)
            default: true
            }
        }

        var limits: ClosedRange<Double>? {
            switch self {
            case .count: 1...2_000
            case .bars: 4...64
            case .gain: 0.1...8
            case .gap: 0...0.9
            case .smoothing: 0...0.95
            case .speed: -5...5
            case .size: 0.1...50
            case .wind: -1...1
            case .strength, .opacity: 0...1
            case .offsetX, .offsetY: -100...100
            case .glow: 0...50
            case .parallax: 0...20
            default: nil
            }
        }

        var options: [String] {
            switch self {
            case .mediaField: EditorMediaField.allCases.map(\.rawValue)
            case .style: EditorSpectrum.Style.allCases.map(\.rawValue)
            case .channel: EditorSpectrum.Channel.allCases.map(\.rawValue)
            case .shape: EditorLayer.Shape.allCases.map(\.rawValue)
            case .particle: EditorLayer.Particle.allCases.map(\.rawValue)
            case .blend: EditorLayer.Blend.allCases.map(\.rawValue)
            case .crop: EditorLayer.Crop.allCases.map(\.rawValue)
            default: []
            }
        }

        var integer: Bool { self == .count || self == .bars }

        var kind: WallpaperPropertyKind {
            switch self {
            case .visible: .bool
            case .color: .color
            case .text: .text
            case .shape, .particle, .blend, .crop, .mediaField, .style, .channel: .combo
            default: .slider
            }
        }

        func value(for layer: EditorLayer) -> JSONValue {
            switch self {
            case .visible: .bool(layer.visible)
            case .color: .string([16, 8, 0].map { String(Double((layer.color >> $0) & 255) / 255) }.joined(separator: " "))
            case .text: .string(layer.text)
            case .mediaField: .string(layer.trackInformation.rawValue)
            case .style: .string(layer.visualization.style.rawValue)
            case .channel: .string(layer.visualization.channel.rawValue)
            case .bars: .number(Double(layer.visualization.bars))
            case .gain: .number(layer.visualization.gain)
            case .gap: .number(layer.visualization.gap)
            case .smoothing: .number(layer.visualization.smoothing)
            case .shape: .string(layer.shape.rawValue)
            case .particle: .string(layer.particle.rawValue)
            case .count: .number(Double(layer.count))
            case .size: .number(layer.size)
            case .speed: .number(layer.speed)
            case .wind: .number(layer.wind)
            case .strength: .number(layer.strength)
            // An animated opacity control multiplies the sampled track.
            case .opacity: .number(layer.keys.isEmpty ? layer.pose.opacity : 1)
            case .offsetX, .offsetY: .number(0)
            case .blend: .string(layer.blend.rawValue)
            case .crop: .string(layer.crop.rawValue)
            case .glow: .number(layer.glow)
            case .parallax: .number(layer.parallax)
            }
        }
    }

    let field: Field
    var label = ""
    var minimum: Double?
    var maximum: Double?
    var id: Field { field }

    func isValid(for layer: EditorLayer) -> Bool {
        guard field.applies(to: layer), label.utf8.count <= 128 else { return false }
        guard let limits = field.limits else { return minimum == nil && maximum == nil }
        let low = minimum ?? limits.lowerBound, high = maximum ?? limits.upperBound
        guard limits.contains(low), limits.contains(high), low < high else { return false }
        return !field.integer || (low.rounded() == low && high.rounded() == high)
    }

    func title(for layer: EditorLayer) -> String {
        let custom = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        let name = layer.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return field.label }
        return field == .visible ? name : "\(name) · \(field.label)"
    }

    /// A new layer default can move outside a previously narrowed slider.
    /// Expand the effective limits so resets always restore the authored value.
    func range(for layer: EditorLayer) -> ClosedRange<Double>? {
        guard let limits = field.limits, let value = field.value(for: layer).doubleValue else { return nil }
        return min(minimum ?? limits.lowerBound, value)...max(maximum ?? limits.upperBound, value)
    }

    func control(for layer: EditorLayer) -> EditorWebControl {
        let key = "layer" + layer.id.uuidString.replacingOccurrences(of: "-", with: "")
        // Keep the original visibility key so existing presets still work.
        let id = field == .visible ? key : key.lowercased() + "_" + field.rawValue.lowercased()
        let range = range(for: layer)
        var metadata: [String: JSONValue] = [:]
        if range != nil {
            let integer = field.integer
            metadata = ["step": .number(integer ? 1 : 0.01), "fraction": .bool(!integer),
                        "precision": .number(integer ? 0 : 3)]
        }
        let property = WallpaperProperty(id: id, title: title(for: layer), kind: field.kind,
            value: field.value(for: layer), minimum: range?.lowerBound, maximum: range?.upperBound,
            options: field.options.map { option in
                let label = field == .mediaField ? EditorMediaField(rawValue: option)?.label : nil
                return WallpaperPropertyOption(label: label ?? option.capitalized, value: .string(option))
            },
            rawConfiguration: metadata)
        return EditorWebControl(layer: layer.id, field: field, property: property)
    }
}

/// The editor's property tester, manifest and offline player share this schema.
struct EditorWebControl: Encodable, Identifiable, Sendable {
    let layer: UUID
    let field: EditorWebBinding.Field
    let property: WallpaperProperty
    var id: String { property.id }

    func manifest(order: Int) -> JSONValue {
        var fields = property.rawConfiguration
        fields["type"] = .string(property.kind.rawValue)
        fields["value"] = property.value
        fields["text"] = .string(property.title)
        fields["order"] = .number(Double(order))
        if let low = property.minimum, let high = property.maximum {
            fields["min"] = .number(low)
            fields["max"] = .number(high)
        }
        if !property.options.isEmpty {
            fields["options"] = .array(property.options.map { .object(["label": .string($0.label), "value": $0.value]) })
        }
        return .object(fields)
    }
}

extension EditorLayer {
    var bindings: [EditorWebBinding] {
        get { webBindings ?? (exposesVisibility ? [.init(field: .visible)] : []) }
        set {
            exposesVisibility = newValue.contains { $0.field == .visible }
            webBindings = newValue.isEmpty ? nil : newValue
        }
    }

    var hasValidBindings: Bool {
        let entries = bindings
        return entries.count <= EditorWebBinding.Field.allCases.count
            && Set(entries.map(\.field)).count == entries.count
            && exposesVisibility == entries.contains { $0.field == .visible }
            && entries.allSatisfy { $0.isValid(for: self) }
    }
}

extension EditorScene {
    var webControls: [EditorWebControl] {
        layers.flatMap { layer in layer.bindings.map { $0.control(for: layer) } }
    }

    var controlCount: Int {
        // Include the project-wide motion control.
        layers.reduce(1) { $0 + $1.bindings.count }
    }
}
