import SwiftUI

/// Insert into the editable manifest, retaining unrecognized author metadata.
enum EditorWebPropertyTemplate: String, CaseIterable {
    case color, slider, bool, combo, textinput, file, directory, group, groupend, title, text, divider

    var label: String {
        switch self {
        case .bool: "Checkbox"
        case .textinput: "Text Input"
        case .text: "Description"
        case .groupend: "Group End"
        default: rawValue.capitalized
        }
    }

    func inserting(key: String, label: String, in manifest: String) throws -> String {
        guard key.utf8.count <= 64, key.firstMatch(of: /^[a-z_][a-z0-9_]*$/) != nil,
              !["audioprocessing", "__proto__", "constructor", "prototype"].contains(key),
              label.utf8.count <= (self == .text ? 4096 : 256) else { throw EditorFailure("Use a short label and a unique lowercase key.") }
        typealias Object = [String: Any]
        guard var root = try JSONSerialization.jsonObject(with: Data(manifest.utf8)) as? Object,
              var general = (root["general"] ?? Object()) as? Object,
              var properties = (general["properties"] ?? Object()) as? [String: Object],
              properties.count < ProjectParser.maximumPropertyCount else {
            throw EditorFailure("Check general.properties in project.json. Up to 512 controls are supported.")
        }
        guard properties[key] == nil else { throw EditorFailure("This key is already in use.") }
        let highest = properties.values.compactMap { ($0["order"] ?? $0["index"]) as? Int }.max() ?? -1
        var entry: Object = ["type": rawValue, "text": label.isEmpty ? key : label, "order": min(highest, Int.max - 1) + 1]
        switch self {
        case .bool: entry["value"] = true
        case .color: entry["value"] = "1 1 1"
        case .slider: entry.merge(["min": 0, "max": 100, "value": 50, "precision": 1]) { _, new in new }
        case .combo:
            entry["value"] = "a"
            entry["options"] = [["label": "First", "value": "a"], ["label": "Second", "value": "b"]]
        case .textinput: entry["value"] = ""
        case .directory, .file:
            entry["value"] = ""
            entry["filetype"] = "image"
            if self == .directory { entry["mode"] = "ondemand" }
        default: break
        }
        properties[key] = entry
        general["properties"] = properties
        root["general"] = general
        return String(decoding: try EditorWebProject.json(root), as: UTF8.self)
    }
}

struct EditorWebPropertySheet: View {
    typealias Layout = EditorWebPropertyLayout
    let state: EditorWebSession
    @Environment(\.dismiss) private var dismiss
    @State private var layout: Layout?
    @State private var edit = Layout.Edit()
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Web Properties").font(.title2.bold())
            if let layout {
                Picker("Property", selection: Binding<String?>(get: {
                    edit.existing ? edit.key : nil
                }, set: { id in
                    edit = layout.edit(for: id)
                    error = ""
                })) {
                    Text("Add New Property").tag(String?.none)
                    Divider()
                    ForEach(layout.items.filter { $0.kind != .groupEnd }) { item in
                        Text(item.name).tag(Optional(item.id))
                    }
                }
                Form {
                    let old = edit.existing ? layout.items.first { $0.id == edit.key } : nil
                    identity(old)
                    appearance(layout, old: old)
                    if old != nil || edit.type != .groupend {
                        rules(layout, sources: layout.sources(for: edit.key), old: old)
                    }
                }.formStyle(.grouped)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(edit.existing ? "Apply Changes" : "Add Property", action: save)
                    .keyboardShortcut(.defaultAction).disabled(layout == nil || edit.key.isEmpty)
            }
        }
        .padding(20).frame(width: 650, height: 555)
        .onAppear {
            do {
                let name = EditorWebProject.manifest
                layout = try Layout(state.changes[name] ?? state.project.read(name))
            } catch { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder private func identity(_ old: Layout.Item?) -> some View {
        Section("Property") {
            if let old {
                LabeledContent("Key", value: old.id).textSelection(.enabled)
            } else {
                Picker("Type", selection: $edit.type) {
                    ForEach(EditorWebPropertyTemplate.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .onChange(of: edit.type) { _, type in
                    edit.choiceLabels = type == .combo ? ["First", "Second"] : []
                }
                TextField("Key", text: $edit.key, prompt: Text("my_property"))
            }
            if old?.kind == .description || (old == nil && edit.type == .text) {
                TextField("Description", text: $edit.label, axis: .vertical).lineLimit(2...6)
            } else if old != nil || edit.type != .groupend {
                TextField("Label", text: $edit.label)
            }
            if !edit.existing {
                Text("Set defaults in project.json and read the key in applyUserProperties.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func appearance(_ layout: Layout, old: Layout.Item?) -> some View {
        let kind = old?.kind ?? WallpaperPropertyKind(rawValue: edit.type.rawValue)
        if kind == .group {
            Section("Group") {
                Toggle("Start Expanded", isOn: $edit.open)
                if !edit.existing {
                    Toggle("Add Matching Group End", isOn: $edit.closeGroup)
                    if edit.closeGroup { Text("Choose this group when placing new or existing properties.").foregroundStyle(.secondary) }
                }
            }
        } else if kind != .groupEnd, !layout.groups.isEmpty {
            Section("Position") {
                Picker("Group", selection: $edit.group) {
                    Text(edit.existing ? "Keep Current Position" : "End of List").tag(String?.none)
                    Text("Before All Groups").tag(Optional(""))
                    ForEach(layout.groups) { item in Text(item.name).tag(Optional(item.id)) }
                }
            }
        }
        if kind == .combo, !edit.choiceLabels.isEmpty {
            Section("Option Labels") {
                ForEach(edit.choiceLabels.indices, id: \.self) { index in
                    TextField("Option \(index + 1)", text: Binding(get: {
                        edit.choiceLabels.indices.contains(index) ? edit.choiceLabels[index] : ""
                    }, set: { label in
                        if edit.choiceLabels.indices.contains(index) { edit.choiceLabels[index] = label }
                    }))
                }
            }
        }
    }

    @ViewBuilder private func rules(_ layout: Layout, sources: [Layout.Item], old: Layout.Item?) -> some View {
        if !sources.isEmpty || old?.condition != nil {
            Section("Display Condition") {
                Picker("Show When", selection: $edit.match) {
                    if old != nil { Text(Layout.Match.keep.rawValue).tag(Layout.Match.keep) }
                    Text(Layout.Match.always.rawValue).tag(Layout.Match.always)
                    if !sources.isEmpty {
                        Text(Layout.Match.all.rawValue).tag(Layout.Match.all)
                        Text(Layout.Match.any.rawValue).tag(Layout.Match.any)
                    }
                }
                .onChange(of: edit.match) { _, mode in
                    if mode == .all || mode == .any, edit.rules.isEmpty, let first = sources.first {
                        edit.rules = [Layout.Rule(first)]
                    }
                }
                if edit.match == .all || edit.match == .any {
                    ForEach($edit.rules) { $rule in
                        EditorWebRuleRow(rule: $rule, sources: sources) {
                            let id = rule.id
                            edit.rules.removeAll { $0.id == id }
                            if edit.rules.isEmpty { edit.match = .always }
                        }
                    }
                    if let first = sources.first, edit.rules.count < 12 {
                        Button("Add Rule", systemImage: "plus") { edit.rules.append(Layout.Rule(first)) }
                    }
                }
                if let condition = try? layout.condition(edit) {
                    Text(condition).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    if edit.match != .keep {
                        let shown = WallpaperPropertyDisplayCondition.isVisible(condition, values: layout.defaults)
                        Label(shown ? "Visible with defaults" : "Hidden with defaults", systemImage: shown ? "eye" : "eye.slash")
                    }
                }
                Text("Hidden properties still reach applyUserProperties.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func save() {
        guard let layout else { return }
        do {
            let name = EditorWebProject.manifest
            let updated = try layout.applying(edit)
            state.select(name)
            guard state.edit(updated, in: name) else { error = state.status; return }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private struct EditorWebRuleRow: View {
    typealias Layout = EditorWebPropertyLayout
    @Binding var rule: Layout.Rule
    let sources: [Layout.Item]
    let remove: () -> Void

    var body: some View {
        HStack {
            Picker("Property", selection: Binding(get: { rule.key }, set: { key in
                if let source = sources.first(where: { $0.id == key }) { rule = Layout.Rule(source) }
            })) {
                ForEach(sources) { item in Text(item.name).tag(item.id) }
            }
            if let source = sources.first(where: { $0.id == rule.key }) {
                Picker("Comparison", selection: $rule.comparison) {
                    ForEach(Layout.Rule.Comparison.allCases, id: \.self) { op in
                        if source.kind == .slider || op == .equal || op == .different {
                            Text(op.rawValue).tag(op)
                        }
                    }
                }.frame(width: 74)
                operand(source).frame(width: 170)
            }
            Button("Remove Rule", systemImage: "minus.circle", action: remove)
                .labelStyle(.iconOnly).buttonStyle(.borderless)
        }.labelsHidden()
    }

    @ViewBuilder private func operand(_ source: Layout.Item) -> some View {
        switch source.kind {
        case .bool:
            Picker("Value", selection: $rule.operand) {
                Text("On").tag("true")
                Text("Off").tag("false")
            }
        case .combo:
            Picker("Value", selection: $rule.operand) {
                ForEach(source.choices.indices, id: \.self) { i in
                    if let literal = source.choices[i].literal { Text(source.choices[i].label).tag(literal) }
                }
            }
        default:
            TextField("Value", text: $rule.operand)
        }
    }
}
