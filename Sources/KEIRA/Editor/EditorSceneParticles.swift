import SwiftUI

/// Overrides belong to this emitter instance. Two layers may share the same
/// particle file, so changing its initializers would affect both.
struct EditorSceneParticles: Sendable, Equatable {
    typealias Parameter = EditorSceneEffects.Parameter
    typealias Object = [String: Any]

    enum Field: String, CaseIterable {
        case count, rate, lifetime, speed, size, alpha, brightness

        var label: String {
            switch self {
            case .count: "Emission"
            case .rate: "Time Scale"
            case .alpha: "Opacity"
            default: rawValue.capitalized
            }
        }

        var range: ClosedRange<Double> {
            switch self {
            case .speed: -100...100
            case .alpha: 0...1
            case .size: 0...1_000
            default: 0...100
            }
        }
    }

    private var original: EditorParticleComponents?
    private(set) var canReplace = false
    var replacement: EditorSceneAsset?
    var system: EditorParticleComponents? { replacement?.particleComponents ?? original }

    var enabled: Parameter?
    var fields = [Field: Parameter]()
    var color: Parameter?
    var points = [Parameter]()

    private static func instance(_ object: Object) -> Object? {
        guard let particle = object["particle"], !(particle is NSNull) else { return nil }
        guard let value = object["instanceoverride"], !(value is NSNull) else { return [:] }
        return value as? Object
    }

    init(object: Object) {
        guard let instance = Self.instance(object) else { return }
        canReplace = object["particle"] is String
        original = EditorParticleComponents.decode(object)
        func read(_ key: String, _ value: Any, count: Int = 1) -> Parameter? {
            guard let parameter = Parameter(pass: 0, name: key, raw: value), parameter.values.count == count else {
                return nil
            }
            return parameter
        }
        enabled = read("enabled", instance["enabled"] ?? true)
        for field in Field.allCases {
            if let parameter = read(field.rawValue, instance[field.rawValue] ?? 1),
               parameter.format != .boolean, field.range.contains(parameter.values[0]) {
                fields[field] = parameter
            }
        }
        let key = instance["color"] != nil && instance["colorn"] == nil ? "color" : "colorn"
        color = read(key, instance[key] ?? "1 1 1", count: 3)
        // Point zero always follows the emitter's origin.
        for index in 1..<8 {
            let key = "controlpoint\(index)"
            if let raw = instance[key], let point = read(key, raw, count: 3) { points.append(point) }
        }
    }

    func inputRange(for field: Field) -> ClosedRange<Double> {
        guard let system else { return field.range }
        switch field {
        case .lifetime: return 0.0001...min(100, 600 / system.lifetime.high)
        case .size: return 0...min(1000, 65536 / (system.diameter.high * max(1, system.endSize)))
        default: return field.range
        }
    }

    func validateComponents() throws {
        guard let system, enabled?.values.first != 0 else { return }
        let diameter = (fields[.size]?.values.first ?? 1) * system.diameter.high * max(1, system.endSize)
        guard diameter <= 65536 else { throw EditorFailure("Reduce the particle size or its instance override.") }
        let lifetime = (fields[.lifetime]?.values.first ?? 1) * system.lifetime.high
        guard lifetime > 0, lifetime <= 600 else {
            throw EditorFailure("Adjust the lifetime override so particles live for more than 0 and at most 600 seconds.")
        }
    }

    func apply(to object: inout Object) throws {
        guard var instance = Self.instance(object) else { return }
        try validateComponents()
        if let replacement {
            let next = replacement.object
            guard canReplace, next["particle"] != nil, next["keiraparticles"] != nil else {
                throw EditorFailure("This particle system cannot be replaced.")
            }
            object["particle"] = next["particle"]
            object["keiraparticles"] = next["keiraparticles"]
        }
        var changed = false
        func set(_ parameter: Parameter?) throws {
            guard let parameter, parameter.initial != parameter.values else { return }
            if let field = Field(rawValue: parameter.name), parameter.values.first.map(field.range.contains) != true {
                throw EditorFailure("Choose a value in range for \(field.label).")
            }
            EditorSceneEffects.set(try parameter.encoded(), for: parameter.name, in: &instance)
            changed = true
        }
        try set(enabled)
        try set(color)
        for parameter in fields.values { try set(parameter) }
        for point in points { try set(point) }
        if changed { object["instanceoverride"] = instance }
    }
}

struct EditorSceneParticleInspector: View {
    @Binding var particles: EditorSceneParticles
    private var active: Bool { particles.enabled?.values.first != 0 }

    var body: some View {
        Section("Instance Overrides") {
            if particles.enabled != nil {
                Toggle("Override Emitter", isOn: Binding(get: { active }, set: {
                    particles.enabled?.values = [$0 ? 1 : 0]
                }))
            }
            if active {
                ForEach(EditorSceneParticles.Field.allCases, id: \.self) { field in
                    if let parameter = particles.fields[field] {
                        let range = particles.inputRange(for: field)
                        let value = Binding<Double>(get: { particles.fields[field]?.values.first ?? 1 }, set: {
                            if range.contains($0) { particles.fields[field]?.values = [$0] }
                        })
                        let upper = min(range.upperBound, max(parameter.initial[0], field == .alpha ? 1 : 4))
                        let lower = field == .speed ? min(-4, parameter.initial[0]) : range.lowerBound
                        EditorSliderRow(field.label, value: value, in: lower...upper, percent: field == .alpha,
                                        inputRange: range, linked: parameter.bound)
                    }
                }
                if let color = particles.color {
                    let scale: Double = color.initial.contains(where: { $0 > 1 }) ? 255 : 1
                    ColorPicker("Tint", selection: Binding(get: {
                        let rgb = color.values
                        return Color(.sRGB, red: rgb[0] / scale, green: rgb[1] / scale, blue: rgb[2] / scale)
                    }, set: { value in
                        guard let rgb = NSColor(value).usingColorSpace(.sRGB) else { return }
                        particles.color?.values = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
                            .map { min(1, max(0, $0)) * scale }
                    }), supportsOpacity: false)
                }
                ForEach(particles.points.indices, id: \.self) { index in
                    VStack(alignment: .leading) {
                        Text("Control Point \(String(particles.points[index].name.suffix(1)))")
                        HStack {
                            ForEach(0..<3) { axis in
                                let label = ["X", "Y", "Z"][axis]
                                let value = Binding<Double>(get: {
                                    guard particles.points.indices.contains(index) else { return 0 }
                                    return particles.points[index].values[axis]
                                }, set: {
                                    guard particles.points.indices.contains(index), abs($0) <= 16_777_216 else { return }
                                    particles.points[index].values[axis] = $0
                                })
                                TextField(label, value: value, format: .number.precision(.fractionLength(0...3)))
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                    }
                }
            }
        }
    }
}
