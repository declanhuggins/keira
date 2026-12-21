import SwiftUI

struct WallpaperEditorInspector: View {
    @Bindable var session: EditorSession
    private static let fonts = NSFontManager.shared.availableFontFamilies.sorted()

    @State private var paintedMask: EditorPaintedMask?
    @State private var testing = false
    @State private var wasInteractive = false

    var body: some View {
        VStack(spacing: 0) {
            if testing {
                EditorWebPropertyTest(session: session, done: endTest)
            } else {
                inspector
            }
        }
        .onChange(of: session.interactive) { if !session.interactive { endTest() } }
        .onChange(of: session.documentID) { endTest() }
        .onDisappear { endTest() }
        .sheet(item: $paintedMask) { mask in
            EditorPaintMaskSheet(mask: mask) { try session.applyPaintedMask(mask, to: mask.id) }
        }
    }

    private func endTest() {
        guard testing else { return }
        testing = false
        session.propertyPreview.removeAll()
        if !wasInteractive { session.interactive = false }
    }

    private var inspector: some View {
        Form {
            if session.project.scene.controlCount > 1 {
                Button("Test Controls", systemImage: "slider.horizontal.3") {
                    wasInteractive = session.interactive
                    session.interactive = true
                    testing = true
                }
            }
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
                }.disabled(layer.locked)
                EditorWebPropertiesInspector(session: session, layer: layer).id(layer.id)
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
        if layer.kind == .image {
            EditorPuppetButton(session: session, layer: layer).id(layer.id)
            Button("Paint Mask…", systemImage: "paintbrush") {
                do { paintedMask = try EditorPaintedMask(project: session.project, layerID: layer.id) }
                catch { session.present(error) }
            }
        }
        Menu("Apply Image Effect") {
            Button("Waves") { session.edit("Apply Waves") { $0.fragment = EditorLayer.waves } }
            Button("RGB Split") { session.edit("Apply RGB Split") { $0.fragment = EditorLayer.splitRGB } }
            Button("Desaturate") { session.edit("Desaturate") { $0.fragment = EditorLayer.desaturate } }
            Divider()
            Button("Edit Shader…") { session.showCode = true }
            Button("Remove Effect") {
                session.edit("Remove Effect") {
                    $0.fragment = ""
                    $0.bindings.removeAll { $0.field == .strength || $0.field == .speed }
                }
            }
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
        case .spectrum:
            Picker("Layout", selection: session.layerBinding(layer, \.visualization.style)) {
                ForEach(EditorSpectrum.Style.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            Picker("Channel", selection: session.layerBinding(layer, \.visualization.channel)) {
                ForEach(EditorSpectrum.Channel.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            integer("Bars", session.layerBinding(layer, \.visualization.bars), 4...64)
            number("Gain", session.layerBinding(layer, \.visualization.gain), 0.1...8)
            number("Spacing", session.layerBinding(layer, \.visualization.gap), 0...0.9)
            number("Smoothing", session.layerBinding(layer, \.visualization.smoothing), 0...0.95)
            Text("Use Simulate Audio and Play to animate sample bars. Playback needs audio response enabled.")
                .font(.caption).foregroundStyle(.secondary)
        case .text, .clock, .nowPlaying:
            if layer.kind == .nowPlaying {
                Picker("Show", selection: session.layerBinding(layer, \.trackInformation)) {
                    ForEach(EditorMediaField.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                TextField("Fallback", text: session.layerBinding(layer, \.text))
                if layer.trackInformation == .albumArt {
                    Button("Fit Square to Height") {
                        var pose = layer.sample(session.position)
                        let scene = session.project.scene
                        let width = pose.height * Double(scene.height) / Double(scene.width)
                        pose.width = min(EditorPose.sizeRange.upperBound, max(EditorPose.sizeRange.lowerBound, width))
                        session.setPose(pose)
                    }.disabled(session.playing)
                    Text("The preview uses sample artwork. Playback uses the fallback when media integration is off or no cover is available.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("The preview uses sample music details. Playback uses the fallback when media integration is off or nothing is playing.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if layer.kind == .text {
                EditorLetteringControls(session: session, layer: layer)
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
            if let id = layer.asset, let rig = session.project.assets[id.uuidString]?.rig, !rig.clips.isEmpty {
                Picker("Animation", selection: session.layerBinding(layer, \.motionSettings.clip)) {
                    Text("Rest Pose").tag(-1)
                    ForEach(rig.clips.indices, id: \.self) { i in
                        Text(rig.clips[i].name).tag(i)
                    }
                }
                if rig.clips.indices.contains(layer.motionSettings.clip) {
                    let clip = rig.clips[layer.motionSettings.clip]
                    LabeledContent("Clip length", value: "\(clip.duration.formatted()) s")
                    Picker("Playback", selection: session.layerBinding(layer, \.motionSettings.mode)) {
                        ForEach(EditorModelMotion.Mode.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    number("Rate", session.layerBinding(layer, \.motionSettings.rate), -4...4)
                    number("Offset", session.layerBinding(layer, \.motionSettings.offset), 0...1)
                }
            }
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
