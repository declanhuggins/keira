import SwiftUI

/// Both flat "light":"point" and nested "light":{"type":"point"} exports
/// occur in authored Scenes. Color and transforms always live on the layer.
struct EditorSceneLight: Sendable, Equatable {
    typealias Object = [String: Any]
    enum Kind: String, CaseIterable {
        case point, directional, spot, tube
        var title: String { rawValue.capitalized + " Light" }
    }

    var kind: Kind = .point
    var tint = SIMD3<Double>(repeating: 1)
    var intensity = 1.0
    var range = 500.0
    var angle = 45.0
    var innerCone = 0.0
    var falloff = 2.0
    var depth = 0.0
    var pitch = 0.0
    var yaw = 0.0
    var endpoint = SIMD3<Double>.zero
    var shadow = 0.0
    var volume = 0.0
    private(set) var linked = Set<String>()
    private(set) var supported = true

    init(object: Object = [:], angleUnit: Double = 1) {
        guard let light = object["light"] else { return }
        let source = light as? Object ?? object
        let name = light as? String ?? source["type"] as? String ?? "point"
        switch name.lowercased() {
        case "directional", "ldirectional", "sun": kind = .directional
        case "point", "lpoint": kind = .point
        case "spot", "spotlight", "lspot": kind = .spot
        case "tube", "ltube": kind = .tube
        default: supported = false
        }
        func number(_ key: String, _ fallback: Double) -> Double {
            let raw = Self.value(source[key])
            let number = raw as? Double ?? (raw as? String).flatMap(Double.init)
            return number.flatMap { $0.isFinite ? $0 : nil } ?? fallback
        }
        let rangeKey = source["radius"] == nil ? "range" : "radius"
        tint = EditorSceneColor.read(object["color"], fallback: SIMD3(repeating: 1))
        intensity = number("intensity", 1)
        range = number(rangeKey, 500)
        let usesCones = source["outercone"] != nil || source["innercone"] != nil
        angle = usesCones ? number("outercone", 22.5) * 2 : number("angle", 45)
        innerCone = number("innercone", 0)
        falloff = number("exponent", 2)
        shadow = number("shadowstrength", number("castshadow", number("castshadows", 0)) != 0 ? 0.5 : 0)
        let castsVolume = number("castvolumetrics", number("volumetric", 0)) != 0
        volume = number("density", number("volumetricstrength", castsVolume ? 0.5 : 0))
        depth = Self.vector(object["origin"]).z
        let angles = Self.vector(object["angles"])
        pitch = angles.x / angleUnit
        yaw = angles.y / angleUnit
        endpoint = Self.vector(source["controlpoint"])
        for key in ["intensity", rangeKey, "angle", "shadowstrength", "volumetricstrength", "controlpoint"] {
            if source[key] is Object { linked.insert(key) }
        }
        for key in ["color", "origin", "angles"] where object[key] is Object { linked.insert(key) }
    }

    private static func value(_ raw: Any?) -> Any? { (raw as? Object)?["value"] ?? raw }

    private static func vector(_ raw: Any?) -> SIMD3<Double> {
        let value = Self.value(raw)
        let numbers: [Double]
        if let list = value as? [NSNumber], list.count <= 4 { numbers = list.map(\.doubleValue) }
        else if let text = value as? String, text.utf8.count <= 256 {
            numbers = text.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
        } else { return .zero }
        guard numbers.count >= 2, numbers.prefix(3).allSatisfy(\.isFinite) else { return .zero }
        return SIMD3(numbers[0], numbers[1], numbers.count >= 3 ? numbers[2] : 0)
    }

    func apply(to object: inout Object, original: Self?, angleUnit: Double) throws {
        guard supported, original != self else { return }
        let nested = object["light"] as? Object
        var source = nested ?? object
        func set(_ key: String, _ next: Any, in dictionary: inout Object) {
            if var wrapper = dictionary[key] as? Object {
                wrapper["value"] = next
                dictionary[key] = wrapper
            } else { dictionary[key] = next }
        }
        func put(_ key: String, _ value: Double, _ prior: Double?, _ interval: ClosedRange<Double>) throws {
            guard value != prior else { return }
            guard interval.contains(value) else { throw EditorFailure("Choose a valid light \(key).") }
            set(key, value, in: &source)
        }
        func encode(_ vector: SIMD3<Double>, _ raw: Any?) throws -> Any {
            let numbers = [vector.x, vector.y, vector.z]
            guard numbers.allSatisfy({ abs($0) <= 16_777_216 }) else { throw EditorFailure("Choose a valid light vector.") }
            if Self.value(raw) is [Any] { return numbers }
            return numbers.map { String($0) }.joined(separator: " ")
        }
        if original?.kind != kind {
            source[nested == nil ? "light" : "type"] = kind.rawValue
        }
        try put("intensity", intensity, original?.intensity, 0...1024)
        try put(source["radius"] == nil ? "range" : "radius", range, original?.range, 0.001...16_777_216)
        if (original?.angle != angle || original?.innerCone != innerCone),
           source["outercone"] != nil || source["innercone"] != nil || innerCone != 0 {
            try put("outercone", angle / 2, nil, 0.05...89.95)
            try put("innercone", innerCone, original?.innerCone, 0...89.95)
        }
        try put("angle", angle, original?.angle, 0.1...179.9)
        try put("exponent", falloff, original?.falloff, 0...32)
        try put("shadowstrength", shadow, original?.shadow, 0...1)
        try put("volumetricstrength", volume, original?.volume, 0...8)
        if original?.shadow != shadow {
            set(source["castshadows"] == nil ? "castshadow" : "castshadows", shadow > 0, in: &source)
        }
        if original?.volume != volume {
            set(source["volumetric"] == nil ? "castvolumetrics" : "volumetric", volume > 0, in: &source)
            if source["density"] != nil { set("density", volume, in: &source) }
        }
        if original?.endpoint != endpoint {
            set("controlpoint", try encode(endpoint, source["controlpoint"]), in: &source)
        }
        if nested == nil { object = source } else { object["light"] = source }
        if original?.tint != tint {
            set("color", try EditorSceneColor.encode(tint, replacing: object["color"]), in: &object)
        }
        if original?.depth != depth {
            var point = Self.vector(object["origin"])
            point.z = depth
            set("origin", try encode(point, object["origin"]), in: &object)
        }
        if original?.pitch != pitch || original?.yaw != yaw {
            guard (-360...360).contains(pitch), (-360...360).contains(yaw) else {
                throw EditorFailure("Keep light angles between −360° and 360°.")
            }
            let vector = SIMD3(pitch * angleUnit, yaw * angleUnit, Self.vector(object["angles"]).z)
            set("angles", try encode(vector, object["angles"]), in: &object)
        }
    }
}

extension EditorSceneLayout {
    func newLight(id: Int, objectID: Int, kind: EditorSceneLight.Kind) -> Layer {
        var light = EditorSceneLight()
        light.kind = kind
        light.range = max(500, max(size.width, size.height))
        light.depth = light.range * 0.2
        light.endpoint.x = size.width * 0.25
        light.intensity = 1.5
        return Layer(id: id, name: kind.title, sourceIndex: nil, objectID: objectID,
                     parentID: nil, kind: "light", dimensions: nil, linkedFields: [], angleUnit: angleUnit,
                     rotation: 0, pointSize: nil, brightness: 1, effects: EditorSceneEffects(object: [:]),
                     textStyle: EditorSceneTextStyle(object: [:]), audio: EditorSceneAudio(object: [:]),
                     particles: EditorSceneParticles(object: [:]), animation: EditorSceneAnimation(object: [:]),
                     child: false, origin: CGPoint(x: size.width / 2, y: size.height / 2),
                     scale: CGPoint(x: 1, y: 1), visible: true, alpha: 1, text: nil,
                     parallaxDepth: CGPoint(x: 1, y: 1), light: light)
    }
}

struct EditorSceneLightInspector: View {
    @Binding var light: EditorSceneLight

    var body: some View {
        if light.supported {
            Section("Light") {
                Picker("Type", selection: $light.kind) {
                    ForEach(EditorSceneLight.Kind.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                EditorSceneColorPicker(label: "Color", color: $light.tint, linked: light.linked.contains("color"))
                number("Intensity", $light.intensity, 0...1024)
                if light.kind != .directional {
                    number("Z Position", $light.depth, -16_777_216...16_777_216)
                    number("Range", $light.range, 0.001...16_777_216)
                    number("Falloff", $light.falloff, 0...32)
                }
                if light.kind == .spot {
                    number("Cone Angle (°)", $light.angle, 0.1...179.9)
                    number("Inner Half-Angle (°)", $light.innerCone, 0...89.95)
                }
                if light.kind != .point {
                    number("Pitch (°)", $light.pitch, -360...360)
                    number("Yaw (°)", $light.yaw, -360...360)
                }
                if light.kind == .tube {
                    number("End X", $light.endpoint.x, -16_777_216...16_777_216)
                    number("End Y", $light.endpoint.y, -16_777_216...16_777_216)
                    number("End Z", $light.endpoint.z, -16_777_216...16_777_216)
                }
                number("Shadow Strength", $light.shadow, 0...1)
                if light.kind != .directional {
                    number("Volumetric Strength", $light.volume, 0...8)
                }
                Text("Use a lit material. Falloff, inner cones, shadows and volumetric lighting depend on renderer support and quality.")
                    .font(.caption).foregroundStyle(.secondary)
                if !light.linked.isEmpty {
                    Text("Linked properties edit fallback values.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func number(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        TextField(label, value: Binding(get: { value.wrappedValue }, set: {
            if range.contains($0) { value.wrappedValue = $0 }
        }), format: .number.precision(.fractionLength(0...4)))
    }
}
