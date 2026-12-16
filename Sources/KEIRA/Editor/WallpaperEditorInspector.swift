import SwiftUI

struct WallpaperEditorInspector: View {
    @Bindable var session: EditorSession
    private static let fonts = NSFontManager.shared.availableFontFamilies.sorted()

    var body: some View {
        Form {
            if let layer = session.selected {
                Section("Layer") {
                    TextField("Name", text: session.layerBinding(layer, \.name))
                    if ![EditorLayer.Kind.image, .video].contains(layer.kind) {
                        colorPicker("Color", session.layerBinding(layer, \.color))
                    }
                    content(for: layer)
                    Picker("Blend", selection: session.layerBinding(layer, \.blend)) {
                        ForEach(EditorLayer.Blend.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                }.disabled(layer.locked)
                Section("Transform") {
                    number("Center X (%)", session.poseBinding(layer, \.x), EditorPose.xRange)
                    number("Center Y (%)", session.poseBinding(layer, \.y), EditorPose.xRange)
                    number("Width (%)", session.poseBinding(layer, \.width), EditorPose.sizeRange)
                    number("Height (%)", session.poseBinding(layer, \.height), EditorPose.sizeRange)
                    number("Angle (°)", session.poseBinding(layer, \.rotation), EditorPose.rotationRange)
                    number("Opacity", session.poseBinding(layer, \.opacity), 0...1)
                }.disabled(layer.locked || session.playing)
                Section("Effects") {
                    Picker("Crop", selection: session.layerBinding(layer, \.crop)) {
                        ForEach(EditorLayer.Crop.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    if layer.usesTexture { imageEffects(layer) }
                    number("Glow", session.layerBinding(layer, \.glow), 0...50)
                    number("Parallax", session.layerBinding(layer, \.parallax), 0...20)
                    number("Audio pulse", session.layerBinding(layer, \.audio), 0...1)
                    Toggle("Expose visibility in playback settings", isOn: session.layerBinding(layer, \.exposesVisibility))
                }.disabled(layer.locked)
            }
            Section("Canvas") {
                TextField("Title", text: session.sceneBinding(\.title))
                Picker("Preset", selection: preset) {
                    Text("Custom").tag(0)
                    ForEach(Self.sizes.indices, id: \.self) { i in
                        Text("\(Self.sizes[i].0) × \(Self.sizes[i].1)").tag(i + 1)
                    }
                }
                integer("Width", session.sceneBinding(\.width), 64...8192)
                integer("Height", session.sceneBinding(\.height), 64...8192)
                number("Loop (s)", session.sceneBinding(\.duration), 1...600)
                colorPicker("Background", session.sceneBinding(\.background))
                Picker("Rating", selection: session.sceneBinding(\.rating)) {
                    ForEach(["Everyone", "Questionable", "Mature"], id: \.self) { Text($0).tag($0) }
                }
            }
        }.formStyle(.grouped)
    }

    private func masks(for layer: EditorLayer) -> [EditorLayer] {
        var seen = Set<UUID>()
        return session.project.scene.layers.filter { candidate in
            guard let id = candidate.asset, candidate.kind == .image, candidate.id != layer.id else { return false }
            return seen.insert(id).inserted
        }
    }

    @ViewBuilder
    private func imageEffects(_ layer: EditorLayer) -> some View {
        Picker("Mask", selection: session.layerBinding(layer, \.mask)) {
            Text("None").tag(UUID?.none)
            ForEach(masks(for: layer)) { option in
                Text(option.name).tag(option.asset)
            }
        }
        if layer.mask != nil {
            Picker("Channel", selection: session.layerBinding(layer, \.maskChannel)) {
                ForEach(EditorLayer.Mask.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
        }
        Menu("Apply Image Effect") {
            Button("Waves") { session.edit("Apply Waves") { $0.fragment = EditorLayer.waves } }
            Button("RGB Split") { session.edit("Apply RGB Split") { $0.fragment = EditorLayer.splitRGB } }
            Button("Desaturate") { session.edit("Desaturate") { $0.fragment = EditorLayer.desaturate } }
            Divider()
            Button("Edit Shader…") { session.showCode = true }
            Button("Remove Effect") { session.edit("Remove Effect") { $0.fragment = "" } }
        }
        if !layer.fragment.isEmpty {
            number("Strength", session.layerBinding(layer, \.strength), 0...1)
            number("Speed", session.layerBinding(layer, \.speed), -5...5)
        }
    }

    private static let sizes = [(1920,1080), (2560,1440), (3840,2160), (3440,1440), (1920,1200), (1080,1920), (1080,1080)]
    private var preset: Binding<Int> {
        Binding(get: {
            let scene = session.project.scene
            return (Self.sizes.firstIndex { $0.0 == scene.width && $0.1 == scene.height } ?? -1) + 1
        }, set: { index in
            guard Self.sizes.indices.contains(index - 1) else { return }
            session.change("Change Canvas Size") { ($0.width, $0.height) = Self.sizes[index - 1] }
        })
    }

    @ViewBuilder
    private func content(for layer: EditorLayer) -> some View {
        switch layer.kind {
        case .text, .clock:
            if layer.kind == .text {
                TextField("Text", text: session.layerBinding(layer, \.text), axis: .vertical)
                    .lineLimit(1...6)
            }
            Picker("Font", selection: session.layerBinding(layer, \.font)) {
                ForEach(Self.fonts, id: \.self) { Text($0).tag($0) }
            }
        case .shape:
            Picker("Shape", selection: session.layerBinding(layer, \.shape)) {
                ForEach(EditorLayer.Shape.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
        case .particles:
            Picker("Emitter", selection: session.layerBinding(layer, \.particle)) {
                ForEach(EditorLayer.Particle.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            integer("Count", session.layerBinding(layer, \.count), 1...2000)
            number("Radius", session.layerBinding(layer, \.size), 0.1...50)
            number("Speed", session.layerBinding(layer, \.speed), -5...5)
            number("Wind", session.layerBinding(layer, \.wind), -1...1)
        case .model:
            number("Tilt (°)", session.layerBinding(layer, \.tilt), -180...180)
            number("Yaw (°)", session.layerBinding(layer, \.yaw), -360...360)
            number("Turns", session.layerBinding(layer, \.speed), -5...5)
        case .shader:
            Button("Edit Fragment Shader…") { session.showCode = true }
            number("Speed", session.layerBinding(layer, \.speed), -5...5)
        case .image, .video:
            if let id = layer.asset, let media = session.project.assets[id.uuidString] {
                LabeledContent("Embedded", value: ByteCountFormatter.string(fromByteCount: Int64(media.bytes.count), countStyle: .file))
            }
        }
    }

    private func colorPicker(_ label: String, _ value: Binding<Int>) -> some View {
        ColorPicker(label, selection: Binding(get: {
            let c = value.wrappedValue
            return Color(.sRGB, red: Double(c >> 16) / 255, green: Double(c >> 8 & 255) / 255, blue: Double(c & 255) / 255)
        }, set: { color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            func byte(_ channel: CGFloat) -> Int { Int((min(1, max(0, channel)) * 255).rounded()) }
            value.wrappedValue = byte(rgb.redComponent) << 16 | byte(rgb.greenComponent) << 8 | byte(rgb.blueComponent)
        }), supportsOpacity: false)
    }

    private func number(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        EditorSliderRow(name, value: value, in: range, precision: 2)
    }

    private func integer(_ name: String, _ value: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
        HStack {
            TextField(name, value: Binding(get: { value.wrappedValue }, set: {
                value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0))
            }), format: .number.grouping(.never)).monospacedDigit()
            Stepper(name, value: value, in: range).labelsHidden()
        }
    }
}

struct EditorShaderSheet: View {
    @Bindable var session: EditorSession
    let layer: EditorLayer
    @State private var code: String

    init(session: EditorSession, layer: EditorLayer) {
        self.session = session
        self.layer = layer
        _code = State(initialValue: layer.fragment.isEmpty ? "fragment = texture(source, uv);" : layer.fragment)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Fragment Shader").font(.title2.bold())
                Spacer()
                Menu("Load Preset") {
                    if layer.usesTexture {
                        Button("Waves") { code = EditorLayer.waves }
                        Button("RGB Split") { code = EditorLayer.splitRGB }
                        Button("Desaturate") { code = EditorLayer.desaturate }
                    } else {
                        Button("Aurora") { code = EditorLayer.aurora }
                        Button("Ripples") { code = EditorLayer.ripples }
                    }
                }.fixedSize()
            }
            Text("GLSL ES 3.00 · Write the body of main() and assign a vec4 to fragment.")
            Text("vec2 uv, pointer, resolution   ·   vec3 color   ·   float time, phase, beat")
                .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            if layer.usesTexture { Text("sampler2D source   ·   float strength").font(.system(.caption, design: .monospaced)) }
            TextEditor(text: $code).font(.system(.body, design: .monospaced))
                .disableAutocorrection(true).border(.separator)
            HStack {
                Text("\(code.utf8.count) / 16,384 bytes").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { session.showCode = false }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    session.edit("Edit Shader") { $0.fragment = code }
                    session.showCode = false
                }.keyboardShortcut(.defaultAction).disabled(code.utf8.count > 16_384 || code.isEmpty)
            }
        }.padding(20).frame(minWidth: 640, minHeight: 440)
    }
}
