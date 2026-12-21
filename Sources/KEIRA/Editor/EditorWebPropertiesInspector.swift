import SwiftUI

struct EditorWebPropertiesInspector: View {
    let session: EditorSession
    let layer: EditorLayer

    private var available: [EditorWebBinding.Field] {
        EditorWebBinding.Field.allCases.filter { field in
            field.applies(to: layer) && !layer.bindings.contains { $0.field == field }
        }
    }

    var body: some View {
        Section("User Properties") {
            ForEach(layer.bindings) { binding in
                DisclosureGroup {
                    configuration(binding)
                } label: {
                    Text(binding.field.label)
                        .lineLimit(1)
                }
            }
            Menu("Add Property") {
                ForEach(available, id: \.self) { field in
                    Button(field.label) {
                        session.edit("Add User Property") { $0.bindings.append(.init(field: field)) }
                    }
                }
            }
            .disabled(available.isEmpty || session.project.scene.controlCount >= ProjectParser.maximumPropertyCount)
            if layer.bindings.isEmpty {
                Text("Choose what people can change during playback.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.disabled(layer.locked)
    }

    private func change(_ field: EditorWebBinding.Field, key: String? = nil,
                        _ edit: (inout [EditorWebBinding], Int) -> Void) {
        guard let current = session.selected, current.id == layer.id, !current.locked,
              let index = current.bindings.firstIndex(where: { $0.field == field }) else { return }
        session.edit("Edit User Property", key: key.map { "property:\(field.rawValue):\($0)" }) {
            edit(&$0.bindings, index)
        }
    }

    @ViewBuilder
    private func configuration(_ binding: EditorWebBinding) -> some View {
        let field = binding.field
        let placeholder = EditorWebBinding(field: field).title(for: layer)
        TextField("Label", text: Binding(get: { binding.label }, set: { label in
            guard label.utf8.count <= 128 else { return }
            change(field, key: "label") { $0[$1].label = label }
        }), prompt: Text(verbatim: placeholder))
        if let range = binding.range(for: layer), let limits = field.limits,
           let value = field.value(for: layer).doubleValue {
            HStack {
                bound("Min", binding, range.lowerBound, limits.lowerBound...value, minimum: true)
                bound("Max", binding, range.upperBound, value...limits.upperBound, minimum: false)
            }
            if field == .opacity && !layer.keys.isEmpty {
                Text("Multiplies animated opacity.").font(.caption).foregroundStyle(.secondary)
            }
        }
        HStack {
            Button("Move up", systemImage: "chevron.up") {
                change(field) { bindings, i in if i > 0 { bindings.swapAt(i, i - 1) } }
            }.disabled(layer.bindings.first == binding).help("Move property up")
            Button("Move down", systemImage: "chevron.down") {
                change(field) { bindings, i in if i + 1 < bindings.count { bindings.swapAt(i, i + 1) } }
            }.disabled(layer.bindings.last == binding).help("Move property down")
            Spacer()
            Button("Remove Property", systemImage: "trash") {
                change(field) { $0.remove(at: $1) }
            }.help("Remove property")
        }.buttonStyle(.borderless).labelStyle(.iconOnly)
    }

    private func bound(_ name: String, _ binding: EditorWebBinding, _ value: Double,
                       _ limits: ClosedRange<Double>, minimum: Bool) -> some View {
        HStack(spacing: 4) {
            Text(name).foregroundStyle(.secondary)
            TextField(name, value: Binding(get: { value }, set: { next in
                guard next.isFinite, let range = binding.range(for: layer) else { return }
                let number = min(limits.upperBound, max(limits.lowerBound, binding.field.integer ? next.rounded() : next))
                guard minimum ? number < range.upperBound : number > range.lowerBound else { return }
                change(binding.field, key: name) { entries, i in
                    entries[i].minimum = minimum ? number : range.lowerBound
                    entries[i].maximum = minimum ? range.upperBound : number
                }
            }), format: .number.grouping(.never))
            .labelsHidden().monospacedDigit().multilineTextAlignment(.trailing)
            .textFieldStyle(.roundedBorder)
        }.accessibilityElement(children: .combine)
    }
}

/// Use the library's actual property rows. The session stores only temporary
/// input values. The player applies them after sampling the authored scene.
struct EditorWebPropertyTest: View {
    let session: EditorSession
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Test Controls").font(.headline)
                Spacer()
                Button("Reset All") { session.propertyPreview.removeAll() }
                    .disabled(session.propertyPreview.isEmpty)
                Button("Done", action: done).buttonStyle(.borderedProminent)
            }
            Text("Changes apply only to this preview.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(session.project.scene.webControls) { control in
                        let property = control.property
                        PropertyEditorRow(property: property, value: Binding(get: {
                            session.propertyPreview[control.id] ?? property.value ?? .null
                        }, set: { value in
                            if let text = value.stringValue, text.utf8.count > 4_096 { return }
                            session.propertyPreview[control.id] = value == property.value ? nil : value
                        })) {
                            session.propertyPreview[control.id] = nil
                        }
                    }
                }
            }
        }.padding()
    }
}
