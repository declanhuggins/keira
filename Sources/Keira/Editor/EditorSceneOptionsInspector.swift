import SwiftUI

struct EditorSceneOptionsInspector: View {
    let state: PackedSceneSession
    private typealias Field = EditorSceneOptions.Field

    var body: some View {
        Section("Canvas") {
            let size = state.copy.scene.size
            LabeledContent("Resolution", value: "\(Int(size.width)) × \(Int(size.height))")
            EditorSceneColorPicker(label: "Background", color: color(\.background),
                                   linked: state.options.linked.contains("clearcolor"))
        }
        Section {
            toggle(.parallax)
            if state.options[enabled: .parallax] {
                slider(.amount)
                slider(.delay)
                slider(.influence)
                if state.options[.influence] == 0 || state.options[.amount] == 0 {
                    Text("Set Amount and Mouse Influence to nonzero values to see pointer motion.")
                        .foregroundStyle(.secondary)
                }
            }
            toggle(.shake)
            if state.options[enabled: .shake] {
                slider(.amplitude)
                slider(.speed)
            }
        } header: {
            Text("Camera")
        } footer: {
            Text("Switch to Interactive to preview camera motion. Set parallax depth on individual layers.")
        }
        Section("Post-Processing") {
            toggle(.bloom)
            toggle(.hdr)
            if state.options[enabled: .bloom] {
                if state.options[enabled: .hdr] {
                    slider(.hdrStrength)
                    slider(.hdrThreshold)
                    slider(.scatter)
                    slider(.levels)
                } else {
                    slider(.strength)
                    slider(.threshold)
                }
                EditorSceneColorPicker(label: "Bloom Tint", color: color(\.bloomTint),
                                       linked: state.options.linked.contains("bloomtint"))
            }
        }
        if !state.options.linked.isEmpty {
            Label("Linked values can be overridden during playback. Your edits change the fallback and preserve the binding.",
                  systemImage: "link").font(.callout).foregroundStyle(.secondary)
        }
        Button("Reset Scene Options") { state.changeOptions(state.copy.scene.options) }
            .disabled(state.options == state.copy.scene.options)
    }

    private func toggle(_ field: Field) -> some View {
        Toggle(isOn: Binding(get: { state.options[enabled: field] }, set: { value in
            var next = state.options
            next[enabled: field] = value
            state.changeOptions(next)
        })) {
            if state.options.linked.contains(field.rawValue) {
                Label(field.title, systemImage: "link")
            } else { Text(field.title) }
        }
    }

    private func slider(_ field: Field) -> some View {
        let range: ClosedRange<Double> = field == .threshold ? 0...1 : field == .hdrThreshold ? 0...5 : field.limits
        return EditorSliderRow(field.title, value: Binding(get: { state.options[field] }, set: { value in
            var next = state.options
            next[field] = value
            state.changeOptions(next, key: field.rawValue)
        }), in: range, step: field == .levels ? 1 : nil, inputRange: field.limits,
            linked: state.options.linked.contains(field.rawValue))
    }

    private func color(_ path: WritableKeyPath<EditorSceneOptions, SIMD3<Double>>) -> Binding<SIMD3<Double>> {
        Binding(get: { state.options[keyPath: path] }, set: { value in
            var next = state.options
            next[keyPath: path] = value
            state.changeOptions(next, key: "color-\(path)")
        })
    }
}

struct EditorSceneColorPicker: View {
    let label: String
    @Binding var color: SIMD3<Double>
    var linked = false

    var body: some View {
        ColorPicker(selection: Binding(get: {
            Color(.sRGB, red: color.x, green: color.y, blue: color.z)
        }, set: { newValue in
            guard let rgb = NSColor(newValue).usingColorSpace(.sRGB) else { return }
            color = SIMD3(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
                .clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 1))
        }), supportsOpacity: false) {
            if linked { Label(label, systemImage: "link") }
            else { Text(label) }
        }
    }
}

struct EditorSceneDepthInspector: View {
    @Binding var depth: CGPoint

    var body: some View {
        Section("Parallax Depth") {
            EditorSliderRow("Horizontal", value: axis(\.x), in: -2...2, inputRange: -100...100)
            EditorSliderRow("Vertical", value: axis(\.y), in: -2...2, inputRange: -100...100)
            HStack {
                Button("Stationary") { depth = .zero }
                Button("Default") { depth = CGPoint(x: 1, y: 1) }
            }.controlSize(.small)
        }
    }

    private func axis(_ path: WritableKeyPath<CGPoint, CGFloat>) -> Binding<Double> {
        Binding(get: { depth[keyPath: path] }, set: { depth[keyPath: path] = $0 })
    }
}
