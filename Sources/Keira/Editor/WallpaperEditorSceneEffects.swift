import SwiftUI

/// Keep the original passes (including texture slots, binding metadata and
/// unsupported shader arguments) opaque. The inspector only patches edited values.
struct EditorSceneEffects: Sendable, Equatable {
    typealias Object = [String: Any]

    struct Parameter: Equatable, Sendable {
        enum Format { case scalar, boolean, string, vector }
        let pass: Int
        let name: String
        let format: Format
        let initial: [Double]
        let bound: Bool
        var values: [Double]
        var added = false
        var unlink = false

        init?(pass: Int, name: String, raw: Any) {
            let wrapper = raw as? Object
            let value = wrapper?["value"] ?? raw
            let components: [Double]
            if let number = value as? NSNumber {
                format = CFGetTypeID(number) == CFBooleanGetTypeID() ? .boolean : .scalar
                components = [number.doubleValue]
            } else if let string = value as? String, string.utf8.count <= 256 {
                let parts = string.split(whereSeparator: \.isWhitespace)
                components = parts.compactMap { Double($0) }
                guard components.count == parts.count else { return nil }
                format = .string
            } else if let vector = value as? [NSNumber], (2...4).contains(vector.count),
                      vector.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() }) {
                format = .vector
                components = vector.map(\.doubleValue)
            } else {
                return nil
            }
            guard (1...4).contains(components.count), components.allSatisfy({ abs($0) <= 16_777_216 }) else { return nil }
            initial = components
            values = components
            self.pass = pass
            self.name = name
            bound = wrapper?["user"] != nil || wrapper?["animation"] != nil || wrapper?["script"] != nil
        }

        var label: String {
            let key = name.replacingOccurrences(of: "ui_editor_properties_", with: "")
            return key.replacingOccurrences(of: "_", with: " ").capitalized
        }

        func encoded() throws -> Any {
            guard values.count == initial.count, values.allSatisfy({ abs($0) <= 16_777_216 }) else {
                throw EditorFailure("Enter a finite value for \(label).")
            }
            switch format {
            case .boolean: return values[0] != 0
            case .scalar: return values[0]
            case .vector: return values
            case .string: return values.map { String($0) }.joined(separator: " ")
            }
        }

        static func read(_ source: Object) -> [Parameter] {
            guard let passes = source["passes"] as? [Any] else { return [] }
            var result = [Parameter]()
            for (index, raw) in passes.prefix(64).enumerated() {
                guard let pass = raw as? Object, let constants = pass["constantshadervalues"] as? Object,
                      constants.count <= 256 else { continue }
                for key in constants.keys.sorted() where key.utf8.count <= 256 {
                    if let value = constants[key], let parameter = Parameter(pass: index, name: key, raw: value) {
                        result.append(parameter)
                        if result.count == 256 { return result }
                    }
                }
            }
            return result
        }

        static func patch(_ parameters: [Parameter], in source: inout Object) throws {
            let changed = parameters.filter { $0.values != $0.initial || $0.added || $0.unlink }
            guard !changed.isEmpty else { return }
            var passes = source["passes"] as? [Any] ?? []
            for (index, updates) in Dictionary(grouping: changed, by: \.pass) {
                if updates.allSatisfy(\.added), index < 64 {
                    while passes.count <= index { passes.append(Object()) }
                }
                guard passes.indices.contains(index), var pass = passes[index] as? Object,
                      var constants = (pass["constantshadervalues"] ?? Object()) as? Object else {
                    throw EditorFailure("The shader pass changed during editing.")
                }
                for parameter in updates {
                    if parameter.unlink, var wrapper = constants[parameter.name] as? Object {
                        for key in ["user", "condition", "animation", "script"] { wrapper.removeValue(forKey: key) }
                        constants[parameter.name] = wrapper
                    }
                    EditorSceneEffects.set(try parameter.encoded(), for: parameter.name, in: &constants)
                }
                pass["constantshadervalues"] = constants
                passes[index] = pass
            }
            source["passes"] = passes
        }
    }

    struct Effect: Equatable, Sendable {
        let source: Data
        let title: String
        let initialVisibility: Bool
        var visible: Bool
        var parameters: [Parameter]
        var available: [Parameter] = []
        var instance: Int?
        var paintedMask: EditorSceneAsset?
        var removeMask = false
        let canPaintMask: Bool
        let originalMask: String?

        init?(_ object: Object) {
            guard let data = try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys) else { return nil }
            source = data
            (canPaintMask, originalMask) = Self.maskSlot(object)
            let path = (object["file"] as? String)?.split(separator: "/")
            let folder = path?.dropLast().last.map { String($0).capitalized }
            let name = (object["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            title = String((name ?? folder ?? "Effect").prefix(100))
            initialVisibility = Parameter(pass: 0, name: "visible", raw: object["visible"] ?? true)?.values.first != 0
            visible = initialVisibility
            parameters = Parameter.read(object)
            instance = object["id"] as? Int
        }

        mutating func addParameter(_ index: Int) {
            guard available.indices.contains(index) else { return }
            var parameter = available.remove(at: index)
            parameter.added = true
            parameters.append(parameter)
            parameters.sort { ($0.pass, $0.name) < ($1.pass, $1.name) }
        }

        func encode() throws -> Object {
            guard var object = try JSONSerialization.jsonObject(with: source) as? Object else {
                throw EditorFailure("Could not read the effect.")
            }
            if let instance, object["id"] as? Int != instance { object["id"] = instance }
            if visible != initialVisibility {
                EditorSceneEffects.set(visible, for: "visible", in: &object)
            }
            try Parameter.patch(parameters, in: &object)
            if paintedMask != nil || removeMask {
                guard canPaintMask, var passes = object["passes"] as? [Object], passes.count == 1 else {
                    throw EditorFailure("This effect does not have an editable mask.")
                }
                if let paintedMask {
                    passes[0]["textures"] = [NSNull(), "\(paintedMask.directory.lastPathComponent)/mask.png"] as [Any]
                } else {
                    passes[0].removeValue(forKey: "textures")
                }
                object["passes"] = passes
            }
            return object
        }
    }

    var stack: [Effect]
    var passes: [Parameter]
    var material: [Parameter]
    let editable: Bool

    init(object: Object) {
        passes = Parameter.read(object)
        material = (object["material"] as? Object).map(Parameter.read) ?? []
        // An unfamiliar or oversized stack is left intact even when another field is saved.
        let source: Any = object["effects"] is NSNull ? [Object]() : object["effects"] ?? [Object]()
        guard let effects = source as? [Object], effects.count <= 64 else {
            stack = []
            editable = false
            return
        }
        stack = effects.compactMap { raw in
            guard var effect = Effect(raw) else { return nil }
            // A project may rely entirely on a stock shader's defaults. Offer
            // explicit overrides, without guessing the asset's current values.
            if let path = raw["file"] as? String, let template = Self.templates[path.lowercased()],
               let passes = (raw["passes"] ?? [Object]()) as? [Object] {
                effect.available = template.parameters.filter { parameter in
                    guard passes.indices.contains(parameter.pass) else { return true }
                    let pass = passes[parameter.pass]
                    guard let constants = (pass["constantshadervalues"] ?? Object()) as? Object else { return false }
                    return constants[parameter.name] == nil
                }
            }
            return effect
        }
        editable = stack.count == effects.count
    }

    static func set(_ value: Any, for key: String, in object: inout Object) {
        if var wrapper = object[key] as? Object {
            wrapper["value"] = value
            object[key] = wrapper
        } else { object[key] = value }
    }

    func apply(to object: inout Object) throws {
        if editable, !stack.isEmpty || object["effects"] is [Object] {
            guard stack.count <= 64, stack.reduce(0, { $0 + $1.source.count }) <= 16_777_216 else {
                throw EditorFailure("This layer has too many effects.")
            }
            object["effects"] = try stack.map { try $0.encode() }
        }
        try Parameter.patch(passes, in: &object)
        if var embedded = object["material"] as? Object {
            try Parameter.patch(material, in: &embedded)
            object["material"] = embedded
        }
    }

    var canAdd: Bool { editable && stack.count < 32 }

    mutating func insert(_ source: Effect, at index: Int) {
        guard canAdd, (0...stack.count).contains(index) else { return }
        var copy = source
        let ids = Set(stack.compactMap(\.instance))
        copy.instance = (1...(ids.count + 1)).first { !ids.contains($0) }
        stack.insert(copy, at: index)
    }

    // Use known stock effect paths and their exported constant names. No
    // shader code is imported or evaluated by the host.
    private static let templates: [String: Effect] = {
        var result = [String: Effect]()
        for effect in presets {
            if let object = try? effect.encode(), let file = object["file"] as? String { result[file] = effect }
        }
        return result
    }()

    static let presets: [Effect] = {
        func effect(_ name: String, _ key: String, _ passes: Object...) -> Effect? {
            var stages: [Object] = passes.map { ["constantshadervalues": $0] }
            // A new Shake has no painted direction field yet. A white
            // map gives a uniform diagonal displacement across the layer.
            if key == "shake" { stages[0]["textures"] = [NSNull(), "util/white"] as [Any] }
            if key == "shine" { stages[3]["combos"] = ["VERTICAL": 1] }
            if key == "localcontrast" { stages[2]["combos"] = ["VERTICAL": 1] }
            return Effect(["name": name, "file": "effects/\(key)/effect.json", "passes": stages])
        }
        return [
            effect("Tint", "tint", ["color": "1 0.65 0.4", "alpha": 0.6]),
            effect("Opacity", "opacity", ["alpha": 0.7]),
            effect("Blur", "blur", ["scale": "3 3"], ["scale": "3 3"]),
            effect("Local Contrast", "localcontrast", [:], ["scale": "1 1"], ["scale": "1 1"], ["strength": 1]),
            effect("Pulse", "pulse", ["speed": 2, "amount": 0.35, "bounds": "0 1"]),
            effect("Shake", "shake", ["speed": 1, "strength": 0.1, "friction": "1 1"]),
            effect("Scroll", "scroll", ["speedx": 0.05, "speedy": 0, "repeat": "1 1"]),
            effect("Spin", "spin", ["speed": 1, "size": 0.4, "center": "0.5 0.5", "ratio": 1,
                                    "angle": 0, "phase": 0, "feather": 0.002]),
            effect("Water Waves", "waterwaves", ["speed": 5, "strength": 0.1, "scale": 200,
                                                  "direction": 0, "exponent": 1]),
            effect("Water Overlay", "wateroverlay", ["animationspeed": 0.5, "strength": 0.3, "scale": 0.666]),
            effect("Water Ripple", "waterripple", ["animationspeed": 0.15, "ripplestrength": 0.1,
                                                     "scale": 1, "scrolldirection": 0, "scrollspeed": 0, "ratio": 1]),
            effect("Water Caustics", "watercaustics", ["speed": 1, "brightness": 1, "granularity": 2,
                                                         "distortion": 1, "glow": 0.5, "alpha": 0.6]),
            effect("Cursor Ripple", "cursorripple", ["ripplescale": 1], ["ripplespeed": 1, "rippledecay": 1],
                   ["ripplestrength": 1]),
            effect("Cloud Motion", "cloudmotion", ["speed": 0.02, "amount": 0.1, "granularity": 2,
                                                   "direction": Double.pi / 2, "granularityhorizontal": 0.5]),
            effect("Foliage Sway", "foliagesway", ["speeduv": 5, "strength": 0.4, "scale": 0.05]),
            effect("Chromatic Aberration", "chromaticaberration", ["strength": 0.05, "centerfalloff": 1, "center": "0.5 0.5"]),
            effect("Fisheye", "fisheye", ["distortion": 0.35, "size": 1, "center": "0.5 0.5"]),
            effect("Twirl", "twirl", ["amount": 0.4, "size": 0.5, "center": "0.5 0.5", "speed": 1, "feather": 0.5]),
            effect("Reflection", "reflection", ["alpha": 1, "direction": 0, "offset": 0]),
            effect("God Rays", "godrays", ["raylength": 0.15, "rayintensity": 1, "raythreshold": 0.4,
                                           "center": "0.5 0.5", "color": "1 1 1", "noisespeed": 0.15]),
            effect("Light Shafts", "lightshafts", ["rayspeed": 0.3, "rayscale": "1 1", "colorwintensity": 0.5,
                                                   "rayfeather": "0.2 0.1", "colorastart": "1 1 1", "colorend": "1 1 1"]),
            effect("Shine", "shine", ["raythreshold": 0.5, "noiseamount": 0.4, "noisescale": 3, "noisespeed": 0.15],
                   ["raylength": 0.1, "rayintensity": 0.25, "direction": 0, "speed": 0, "color": "1 1 1"],
                   ["scale": "1 1"], [:], [:]),
            effect("Shimmer", "shimmer", ["brightness": 1, "color": "1 1 1", "speed": 1, "delay": 2,
                                           "direction": Double.pi / 2, "offset": 0, "granularity": 1]),
            effect("Glitter", "glitter", ["speed": 1, "density": 0.5],
                   ["scale": 1, "alpha": 1, "color": "1 1 1"]),
            effect("Color Key", "colorkey", ["color": "0 1 0", "tolerance": 0.1, "fuzziness": 0.05, "alpha": 0]),
            effect("Perspective", "perspective", ["point0": "0 0", "point1": "1 0", "point2": "0.9 1", "point3": "0.1 1"]),
            effect("VHS", "vhs", ["speed": 1, "strength": 1, "scale": 0.3, "distortionstrength": 1, "chromatic": 0.3]),
            effect("Film Grain", "filmgrain", ["speed": 1, "strength": 0.05, "scale": 1, "exponent": 0.5])
        ].compactMap { $0 }
    }()
}

struct EditorSceneEffectsInspector: View {
    @Binding var effects: EditorSceneEffects
    let state: PackedSceneSession
    let layer: EditorSceneLayout.Layer
    private var library: [EditorSceneEffects] { state.layers.map(\.effects) }
    @State private var selected = 0

    private var reusable: [EditorSceneEffects.Effect] {
        var items = [EditorSceneEffects.Effect]()
        var seen = Set<String>()
        for layer in library {
            for effect in layer.stack where seen.insert(effect.title).inserted {
                items.append(effect)
                if items.count == 64 { return items }
            }
        }
        return items
    }

    private func add(_ effect: EditorSceneEffects.Effect) {
        let destination = effects.stack.count
        effects.insert(effect, at: destination)
        selected = destination
    }

    var body: some View {
        if !effects.passes.isEmpty || !effects.material.isEmpty {
            Section("Material") {
                SceneShaderControls(parameters: $effects.passes)
                SceneShaderControls(parameters: $effects.material)
            }
        }
        if effects.editable {
            Section {
                ForEach(effects.stack.indices, id: \.self) { index in
                    let effect = effects.stack[index]
                    HStack {
                        Button(effect.visible ? "Hide" : "Show", systemImage: effect.visible ? "eye" : "eye.slash") {
                            effects.stack[index].visible.toggle()
                        }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        Button {
                            selected = index
                        } label: {
                            Text(verbatim: effect.title).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(selected == index ? Color.accentColor : .primary)
                        actions(index)
                    }
                }
                Menu("Add Effect", systemImage: "plus") {
                    ForEach(EditorSceneEffects.presets, id: \.title) { effect in
                        Button(effect.title) { add(effect) }
                    }
                    let copied = reusable
                    if !copied.isEmpty {
                        Menu("From This Scene") {
                            ForEach(copied, id: \.title) { effect in
                                Button(effect.title) { add(effect) }
                            }
                        }
                    }
                }.disabled(!effects.canAdd)
            } header: { Text("Effects") }
            if effects.stack.indices.contains(selected) {
                let index = selected
                let effect = effects.stack[index]
                if !effect.parameters.isEmpty || !effect.available.isEmpty {
                    Section(effect.title) {
                        if layer.canPaintMask, effect.canPaintMask {
                            EditorSceneMaskControls(state: state, layer: layer, index: index, effect: effect)
                                .id("\(layer.id)-\(index)")
                        }
                        // The source guards against a late text-field commit after removing or moving a pass.
                        SceneShaderControls(parameters: Binding(get: {
                            guard effects.stack.indices.contains(index),
                                  effects.stack[index].source == effect.source else { return effect.parameters }
                            return effects.stack[index].parameters
                        }, set: { value in
                            guard effects.stack.indices.contains(index),
                                  effects.stack[index].source == effect.source else { return }
                            effects.stack[index].parameters = value
                        }))
                        .id(index)
                        if !effect.available.isEmpty {
                            Menu("Add Parameter") {
                                ForEach(effect.available.indices, id: \.self) { choice in
                                    let argument = effect.available[choice]
                                    let suffix = argument.pass == 0 ? "" : " · Pass \(argument.pass + 1)"
                                    Button(argument.label + suffix) {
                                        guard effects.stack.indices.contains(index) else { return }
                                        effects.stack[index].addParameter(choice)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func actions(_ index: Int) -> some View {
        Menu {
            Button("Move Up", systemImage: "arrow.up") {
                effects.stack.swapAt(index, index - 1)
                selected = index - 1
            }.disabled(index == 0)
            Button("Move Down", systemImage: "arrow.down") {
                effects.stack.swapAt(index, index + 1)
                selected = index + 1
            }.disabled(index + 1 == effects.stack.count)
            Button("Duplicate", systemImage: "plus.square.on.square") {
                effects.insert(effects.stack[index], at: index + 1)
                selected = index + 1
            }.disabled(!effects.canAdd)
            Divider()
            Button("Remove", systemImage: "trash", role: .destructive) {
                effects.stack.remove(at: index)
                selected = max(0, min(index, effects.stack.count - 1))
            }
        } label: { Label("Effect Actions", systemImage: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).labelStyle(.iconOnly).fixedSize()
    }
}

private struct SceneShaderControls: View {
    typealias Argument = EditorSceneEffects.Parameter
    @Binding var parameters: [Argument]

    var body: some View {
        ForEach(parameters.indices, id: \.self) { index in
            let parameter = parameters[index]
            if (parameters.last?.pass ?? 0) > 0 && (index == 0 || parameters[index - 1].pass != parameter.pass) {
                Text("Pass \(parameter.pass + 1)").font(.caption).foregroundStyle(.secondary)
            }
            control(parameter, values: Binding(get: {
                guard parameters.indices.contains(index) else { return parameter.values }
                return parameters[index].values
            }, set: { values in
                guard parameters.indices.contains(index), parameters[index].name == parameter.name,
                      parameters[index].pass == parameter.pass,
                      parameters[index].values.count == values.count else { return }
                parameters[index].values = values
            }))
            if parameter.bound {
                Toggle("Use Constant for \(parameter.label)", isOn: Binding(get: { parameter.unlink }, set: {
                    guard parameters.indices.contains(index), parameters[index].name == parameter.name,
                          parameters[index].pass == parameter.pass else { return }
                    parameters[index].unlink = $0
                }))
                .help("Remove this parameter’s property, script or animation binding in the saved copy.")
            }
        }
    }

    @ViewBuilder
    private func control(_ parameter: Argument, values: Binding<[Double]>) -> some View {
        let label = parameter.label
        if parameter.format == .boolean {
            Toggle(label, isOn: Binding(get: { values.wrappedValue.first != 0 },
                                        set: { values.wrappedValue = [$0 ? 1 : 0] }))
        } else if parameter.values.count == 1 {
            let initial = parameter.initial[0]
            let magnitude = max(1, abs(initial) * (abs(initial) >= 1 ? 2 : 1))
            let low = (initial < 0 || parameter.name.lowercased().contains("speed")) ? -magnitude : 0
            EditorSliderRow(label, value: componentBinding(0, values), in: low...magnitude,
                            inputRange: -16_777_216...16_777_216, precision: 6,
                            linked: parameter.bound && !parameter.unlink,
                            reset: parameter.values == parameter.initial ? nil : { values.wrappedValue = parameter.initial })
        } else {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(verbatim: label).lineLimit(2).help(parameter.name)
                    if parameter.bound && !parameter.unlink {
                        Image(systemName: "link").help("A property, animation or script may override this value.")
                    }
                    Spacer()
                    if parameter.values != parameter.initial {
                        Button("Reset", systemImage: "arrow.counterclockwise") { values.wrappedValue = parameter.initial }
                            .buttonStyle(.borderless).labelStyle(.iconOnly)
                    }
                    if parameter.values.count >= 3,
                       ["color", "tint", "colour"].contains(where: parameter.name.lowercased().contains) {
                        colorPicker(parameter, values)
                    }
                }
                HStack(spacing: 5) {
                    ForEach(parameter.values.indices, id: \.self) { component in
                        let value = componentBinding(component, values)
                        TextField(label, value: value, format: .number.precision(.fractionLength(0...6)).grouping(.never))
                            .labelsHidden().multilineTextAlignment(.trailing).monospacedDigit()
                            .accessibilityLabel("\(label) \(component + 1)")
                    }
                }
            }
        }
    }

    private func componentBinding(_ index: Int, _ values: Binding<[Double]>) -> Binding<Double> {
        Binding(get: {
            let current = values.wrappedValue
            return current.indices.contains(index) ? current[index] : 0
        }, set: { value in
            var current = values.wrappedValue
            guard current.indices.contains(index), abs(value) <= 16_777_216 else { return }
            current[index] = value
            values.wrappedValue = current
        })
    }

    private func colorPicker(_ parameter: Argument, _ values: Binding<[Double]>) -> some View {
        let color = Binding<Color>(get: {
            let rgb = values.wrappedValue
            guard rgb.count >= 3 else { return .white }
            return Color(.sRGB, red: rgb[0], green: rgb[1], blue: rgb[2], opacity: rgb.count == 4 ? rgb[3] : 1)
        }, set: { next in
            guard let rgb = NSColor(next).usingColorSpace(.sRGB) else { return }
            values.wrappedValue = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
                .prefix(parameter.values.count).map { Double($0) }
        })
        return ColorPicker(parameter.label, selection: color, supportsOpacity: parameter.values.count == 4).labelsHidden()
    }
}
