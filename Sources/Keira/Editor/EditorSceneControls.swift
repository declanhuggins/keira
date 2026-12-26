import SwiftUI

/// A playback setting is a pair: a project property and a layer binding.
/// Retain the generated key when reopening, even after a reorder or rename.
struct EditorSceneControls: Equatable, Sendable {
    typealias Layer = EditorSceneLayout.Layer
    typealias Object = [String: Any]

    enum Field: String, CaseIterable {
        case visible, alpha, color, text, pointsize

        var label: String {
            switch self {
            case .visible: "Visibility"
            case .alpha: "Opacity"
            case .color: "Tint"
            case .text: "Text"
            case .pointsize: "Font Size"
            }
        }

        func value(_ layer: Layer) -> Any? {
            switch self {
            case .visible: return layer.visible
            case .alpha: return layer.alpha.flatMap { (0...1).contains($0) ? $0 : nil }
            case .text: return layer.text.flatMap { $0.utf8.count <= 4096 && !$0.utf8.contains(0) ? $0 : nil }
            case .pointsize: return layer.pointSize.flatMap { (1...512).contains($0) ? $0 : nil }
            case .color:
                guard layer.kind == "image" || layer.kind == "text" else { return nil }
                let tint = layer.kind == "text" ? layer.textStyle.tint : layer.imageTint
                let values = [tint.x, tint.y, tint.z]
                guard values.allSatisfy({ (0...1).contains($0) }) else { return nil }
                return values.map { String($0) }.joined(separator: " ")
            }
        }

        var configuration: Object {
            switch self {
            case .visible: ["type": "bool"]
            case .alpha: ["type": "slider", "min": 0, "max": 1, "step": 0.01, "fraction": true, "precision": 3]
            case .pointsize: ["type": "slider", "min": 1, "max": 512, "step": 1]
            case .text: ["type": "textinput"]
            case .color: ["type": "color"]
            }
        }
    }

    // An empty label follows the layer's name. Absence means no control.
    var labels = [Field: String]()
    var translations = [Field: [String:String]]()
    private var keys = [Field: String]()
    private var protected = Set<Field>()

    static func manages(_ wrapper: Object, field: String) -> Bool {
        guard Field(rawValue: field) != nil, wrapper["value"] != nil,
              let key = wrapper["user"] as? String, key.hasPrefix("keira_"), key.utf8.count <= 128,
              let label = wrapper["keiracontrol"] as? String, label.utf8.count <= 128 else { return false }
        if let items = wrapper["keiralocales"] {
            guard let labels = items as? [String:String], valid(labels) else { return false }
        }
        return wrapper.keys.allSatisfy { ["value", "user", "keiracontrol", "keiralocales"].contains($0) }
    }

    private static func valid(_ labels: [String:String]) -> Bool {
        labels.count <= 64 && labels.allSatisfy { code, label in
            code != "en-us" && code.firstMatch(of: /^[a-z]{2,3}-[a-z0-9]{2,3}$/) != nil &&
                (1...256).contains(label.utf8.count) && !label.utf8.contains(0)
        }
    }

    init(object: Object = [:]) {
        for field in Field.allCases {
            guard let wrapper = object[field.rawValue] as? Object else { continue }
            if Self.manages(wrapper, field: field.rawValue) {
                keys[field] = wrapper["user"] as? String
                labels[field] = wrapper["keiracontrol"] as? String
                translations[field] = wrapper["keiralocales"] as? [String:String]
            } else if wrapper.keys.contains(where: { $0 != "value" && !(field == .alpha && $0 == "animation") }) {
                protected.insert(field)
            }
        }
    }

    func allows(_ field: Field, on layer: Layer) -> Bool {
        guard !protected.contains(field), field.value(layer) != nil,
              ["image", "text", "model", "particle"].contains(layer.kind) else { return false }
        if let script = EditorSceneScripts.Field(rawValue: field.rawValue), layer.scripts.source(script) != nil {
            return false
        }
        if field == .alpha {
            return layer.animation.tracks[.alpha] == nil && !layer.animation.protected.contains(.alpha)
        }
        return true
    }

    /// Build both sides once for each export or preview, before solo visibility
    /// is applied. Never infer property ownership from its name alone.
    struct Plan {
        private var bindings = [Int: Object]()
        private var removed = [Int: [Field]]()

        init(original: [Layer], layers: [Layer], manifest: inout Object) throws {
            let owned = Set(original.flatMap { $0.controls.keys.values })
            guard !owned.isEmpty || layers.contains(where: { !$0.controls.labels.isEmpty }) else { return }
            var general = manifest["general"] as? Object ?? [:]
            var properties = general["properties"] as? Object ?? [:]
            guard manifest["general"] == nil || manifest["general"] is Object,
                  general["properties"] == nil || general["properties"] is Object else {
                throw EditorFailure("This project’s property list cannot be edited.")
            }
            var table = general["localization"] as? [String:Object] ?? [:]
            var localized = false
            for key in owned {
                if let property = properties[key] as? Object, property["keiracontrol"] as? Bool == true {
                    // Release only labels that belong to this generated property.
                    if let token = property["text"] as? String, token.hasPrefix("user_keira_"),
                       let previous = property["keiratranslations"] as? [String:String] {
                        for (locale, value) in previous where table[locale]?[token] as? String == value {
                            table[locale]?.removeValue(forKey: token)
                            localized = true
                        }
                    }
                    properties.removeValue(forKey: key)
                }
            }
            let last = properties.values.compactMap { ($0 as? Object)?["order"] as? Int }.max() ?? 0
            var order = min(1_000_000, max(0, last))
            for (index, layer) in layers.enumerated() {
                let controls = layer.controls
                var visibility: String?
                for field in Field.allCases {
                    guard let label = controls.labels[field] else {
                        if controls.keys[field] != nil { removed[index, default: []].append(field) }
                        continue
                    }
                    guard properties.count < ProjectParser.maximumPropertyCount else {
                        throw EditorFailure("Keep the project within 512 playback properties.")
                    }
                    guard label.utf8.count <= 128, layer.name.utf8.count <= 512, controls.allows(field, on: layer),
                          let value = field.value(layer) else {
                        throw EditorFailure("Check the \(field.label) playback control on “\(layer.name)”.")
                    }
                    let originalKey = layer.id == layer.sourceIndex ? controls.keys[field] : nil
                    let base = originalKey ?? "keira_\(layer.id)_\(field.rawValue)"
                    var key = base
                    var suffix = 1
                    while properties[key] != nil || (owned.contains(key) && key != originalKey) {
                        key = "\(base)_\(suffix)"
                        suffix += 1
                    }
                    if field == .visible { visibility = key }
                    let title = label.trimmingCharacters(in: .whitespacesAndNewlines)
                    order += 1
                    var property = field.configuration
                    property["value"] = value
                    property["text"] = title.isEmpty ? "\(layer.name) · \(field.label)" : title
                    property["order"] = order
                    property["keiracontrol"] = true
                    if let visibility, field != .visible { property["condition"] = "\(visibility).value == true" }
                    var binding: Object = ["value": value, "user": key, "keiracontrol": label]
                    if var labels = controls.translations[field], !labels.isEmpty {
                        guard EditorSceneControls.valid(labels),
                              general["localization"] == nil || general["localization"] is [String:Object],
                              table.count <= 256 else {
                            throw EditorFailure("Check the translation table and the labels for this property.")
                        }
                        binding["keiralocales"] = labels
                        labels["en-us"] = property["text"] as? String
                        var token = "user_" + key
                        if table.values.contains(where: { $0[token] != nil }) {
                            token = "user_keira_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                        }
                        for (locale, value) in labels { table[locale, default: [:]][token] = value }
                        property["text"] = token
                        property["keiratranslations"] = labels
                        localized = true
                    }
                    properties[key] = property
                    bindings[index, default: [:]][field.rawValue] = binding
                }
            }
            if localized { general["localization"] = table }
            general["properties"] = properties
            manifest["general"] = general
        }

        func apply(to objects: inout [Object]) throws {
            for (index, fields) in removed {
                guard objects.indices.contains(index) else { throw SceneOutputError.unsupported }
                for field in fields {
                    let name = field.rawValue
                    guard var wrapper = objects[index][name] as? Object, wrapper["keiracontrol"] != nil else { continue }
                    wrapper.removeValue(forKey: "user")
                    wrapper.removeValue(forKey: "keiracontrol")
                    wrapper.removeValue(forKey: "keiralocales")
                    objects[index][name] = wrapper.count == 1 ? wrapper["value"] : wrapper
                }
            }
            for (index, fields) in bindings {
                guard objects.indices.contains(index) else { throw SceneOutputError.unsupported }
                for (name, binding) in fields {
                    if let old = objects[index][name] as? Object, !EditorSceneControls.manages(old, field: name),
                       old.keys.contains(where: { $0 != "value" }) {
                        throw EditorFailure("An existing binding or animation controls \(name).")
                    }
                    objects[index][name] = binding
                }
            }
        }
    }
}

struct EditorSceneControlsView: View {
    let state: PackedSceneSession
    let layer: EditorSceneLayout.Layer

    var body: some View {
        let controls = state.binding(layer, \.controls)
        let active = EditorSceneControls.Field.allCases.filter { layer.controls.labels[$0] != nil }
        let available = EditorSceneControls.Field.allCases.filter {
            layer.controls.allows($0, on: layer) && layer.controls.labels[$0] == nil
        }
        if !active.isEmpty || !available.isEmpty {
            Section("User Properties") {
                ForEach(active, id: \.self) { field in
                    HStack {
                        TextField(field.label, text: Binding(get: {
                            controls.wrappedValue.labels[field] ?? ""
                        }, set: { text in
                            if text.utf8.count <= 128, controls.wrappedValue.labels[field] != nil {
                                controls.wrappedValue.labels[field] = text
                            }
                        }), prompt: Text(verbatim: "\(layer.name) · \(field.label)"))
                        EditorSceneLabelButton(controls: controls, field: field)
                        Button("Remove Property", systemImage: "trash") {
                            var next = controls.wrappedValue
                            next.labels.removeValue(forKey: field)
                            next.translations.removeValue(forKey: field)
                            controls.wrappedValue = next
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("Remove \(field.label) property")
                    }
                }
                Menu("Add Property") {
                    ForEach(available, id: \.self) { field in
                        Button(field.label) { controls.wrappedValue.labels[field] = "" }
                    }
                }
                .disabled(available.isEmpty)
                Text(active.isEmpty
                    ? "Choose what people can change during playback."
                    : "Edit the labels here. Layer values become the defaults.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct EditorSceneLabelButton: View {
    @Binding var controls: EditorSceneControls
    let field: EditorSceneControls.Field
    @State private var open = false
    @State private var locale = "es-es"

    var body: some View {
        Button("Translate Label", systemImage: "globe") { open = true }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Translate the \(field.label) label")
            .popover(isPresented: $open) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Translate \(field.label)").font(.headline)
                    Picker("Language", selection: $locale) {
                        ForEach(EditorTranslationSheet.languages, id: \.self) { code in
                            let name = Locale.current.localizedString(forIdentifier: code) ?? code
                            Text(controls.translations[field]?[code] == nil ? name : name + " ✓").tag(code)
                        }
                    }
                    TextField("Translation", text: Binding(get: {
                        controls.translations[field]?[locale] ?? ""
                    }, set: { text in
                        guard text.utf8.count <= 256, controls.labels[field] != nil else { return }
                        var labels = controls.translations[field] ?? [:]
                        labels[locale] = text.isEmpty ? nil : text
                        controls.translations[field] = labels.isEmpty ? nil : labels
                    }))
                    Text("Clear the translation to use the original label.").font(.caption).foregroundStyle(.secondary)
                    HStack { Spacer(); Button("Done") { open = false }.keyboardShortcut(.defaultAction) }
                }.textFieldStyle(.roundedBorder).padding().frame(width: 320)
            }
    }
}
