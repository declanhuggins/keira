import SwiftUI

struct EditorParticleComponentsInspector: View {
    let state: PackedSceneSession
    let layer: EditorSceneLayout.Layer
    @State private var editing = false

    var body: some View {
        if layer.particles.canReplace {
            Section("Particle System") {
                if let system = layer.particles.system {
                    LabeledContent("Renderer", value: system.renderer.rawValue)
                    LabeledContent("Emitter", value: system.shape.rawValue)
                    LabeledContent("Capacity", value: String(system.capacity))
                }
                Button(layer.particles.system == nil ? "Replace System…" : "Edit Components…",
                       systemImage: "slider.horizontal.3") { editing = true }
            }
            .sheet(isPresented: $editing) { ParticleEditor(state: state, layer: layer) }
        }
    }
}

/// Keep component edits local until Apply. Rebuilding the resource set on
/// every slider tick would also create many undo entries and files.
private struct ParticleEditor: View {
    typealias Model = EditorParticleComponents
    enum Page: String, CaseIterable {
        case renderer = "Renderer", emitter = "Emitter", initializers = "Initializers"
        case motion = "Operators", forces = "Forces", children = "Children"
    }

    let state: PackedSceneSession
    let layer: EditorSceneLayout.Layer
    @State private var model: Model
    @State private var page = Page.renderer
    @State private var message = ""
    @Environment(\.dismiss) private var dismiss

    init(state: PackedSceneSession, layer: EditorSceneLayout.Layer) {
        self.state = state
        self.layer = layer
        _model = State(initialValue: layer.particles.system
            ?? (try? EditorSceneParticleTemplate.snow.components(canvas: state.copy.scene.size))
            ?? Model(texture: .snow))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(layer.name).font(.title2.bold()).lineLimit(1)
                Spacer()
                Menu("Load Preset") {
                    ForEach(EditorSceneParticleTemplate.allCases, id: \.self) { preset in
                        Button(preset.rawValue) {
                            do {
                                model = try preset.components(canvas: state.copy.scene.size)
                                message = ""
                            } catch { message = error.localizedDescription }
                        }
                    }
                }.fixedSize()
            }
            if layer.particles.system == nil {
                Label("Replacing this system changes only the selected layer. Its instance overrides and tint will stay in place.",
                      systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            Picker("Components", selection: $page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            Form {
                switch page {
                case .renderer: renderer
                case .emitter: emitter
                case .initializers: initializers
                case .motion: motion
                case .forces: forces
                case .children: children
                }
            }.formStyle(.grouped).id(page)
            HStack {
                if !message.isEmpty { Text(message).foregroundStyle(.red).font(.callout) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(layer.particles.system == nil ? "Replace System" : "Apply", action: apply)
                    .keyboardShortcut(.defaultAction).disabled(model == layer.particles.system)
            }
        }
        .padding(20).frame(width: 660, height: 580)
    }

    @ViewBuilder private var renderer: some View {
        Section("Material") {
            Picker("Texture", selection: $model.texture) {
                ForEach(EditorSceneParticleTemplate.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Toggle("Additive Blending", isOn: $model.additive)
            Text("The layer’s instance tint multiplies the particle colors.").foregroundStyle(.secondary)
        }
        Section("Renderer") {
            Picker("Style", selection: $model.renderer) {
                ForEach(Model.Renderer.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if model.renderer == .trail || model.renderer == .both {
                EditorSliderRow("Length", value: $model.trailLength, in: 0...1)
                EditorSliderRow("Max Stretch", value: $model.trailLimit, in: 1...32)
            }
            if model.renderer == .rope || model.renderer == .ropeTrail {
                integer("Segments", $model.segments, 1...16)
                if model.renderer == .ropeTrail {
                    EditorSliderRow("History (s)", value: $model.ropeLength, in: 0.01...6)
                } else {
                    Text("Ropes connect live particles in birth order. Use two or more simultaneous particles.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var emitter: some View {
        Section("Emission") {
            integer("Capacity", $model.capacity, 1...2048)
            EditorSliderRow("Per Second", value: $model.rate, in: 0...250, inputRange: 0...1000)
            integer("Burst", $model.burst, 0...2048)
            EditorSliderRow("Warmup (s)", value: $model.warmup, in: 0...20, inputRange: 0...600)
            EditorSliderRow("Delay (s)", value: $model.delay, in: 0...20, inputRange: 0...600)
            EditorSliderRow("Duration (s)", value: $model.duration, in: 0...60, inputRange: 0...600)
            Text("Zero duration emits indefinitely. Warmup starts the simulation before playback.").foregroundStyle(.secondary)
        }
        Section("Source") {
            Picker("Shape", selection: $model.shape) {
                ForEach(Model.Shape.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            position($model.offsetX, $model.offsetY)
            if model.shape == .box {
                EditorSliderRow("Half Width", value: $model.spreadX, in: 0...4096, inputRange: 0...65536)
                EditorSliderRow("Half Height", value: $model.spreadY, in: 0...4096, inputRange: 0...65536)
            } else {
                span("Radius (px)", $model.radius, 0...65536)
                EditorSliderRow("Cone Focus", value: $model.cone, in: 0...1, percent: true)
            }
            span("Radial speed (px/s)", $model.radialSpeed, -131072...131072)
        }
    }

    @ViewBuilder private var initializers: some View {
        Section("Randomized at Birth") {
            span("Lifetime (s)", $model.lifetime, 0.02...60)
            span("Size (px)", $model.diameter, 0.1...512)
            span("Opacity (0–1)", $model.opacity, 0...1)
            span("Horizontal speed (px/s)", $model.velocityX, -131072...131072)
            span("Vertical speed (px/s)", $model.velocityY, -131072...131072)
            span("Rotation (°)", $model.rotation, -360...360)
            span("Spin (°/s)", $model.spin, -3600...3600)
        }
        Section("Birth Color") {
            EditorSceneColorPicker(label: "From", color: $model.startColor)
            EditorSceneColorPicker(label: "To", color: $model.otherColor)
        }
    }

    @ViewBuilder private var motion: some View {
        Section("Movement") {
            EditorSliderRow("Gravity X", value: $model.gravityX, in: -500...500, inputRange: -10000...10000)
            EditorSliderRow("Gravity Y", value: $model.gravityY, in: -500...500, inputRange: -10000...10000)
            EditorSliderRow("Drag", value: $model.drag, in: 0...10, inputRange: 0...100)
        }
        Section("Over Lifetime") {
            EditorSliderRow("Fade In End", value: $model.fadeIn, in: 0...1, percent: true)
            EditorSliderRow("Fade Out Start", value: $model.fadeOut, in: 0...1, percent: true)
            EditorSliderRow("End Size", value: $model.endSize, in: 0...4, percent: true)
            EditorSceneColorPicker(label: "End Tint", color: $model.endColor)
            EditorSliderRow("Flicker", value: $model.flicker, in: 0...1, percent: true)
            if model.flicker > 0 {
                EditorSliderRow("Rate (rad/s)", value: $model.frequency, in: 0...30, inputRange: 0...100)
            }
        }
    }

    @ViewBuilder private var forces: some View {
        Section("Control Point") {
            Picker("Force", selection: $model.force) {
                ForEach(Model.Force.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if model.force != .none {
                Toggle("Follow Pointer", isOn: $model.lockPointer)
                position($model.forceX, $model.forceY)
                EditorSliderRow("Strength", value: $model.strength, in: -500...500, inputRange: -10000...10000)
                EditorSliderRow("Radius", value: $model.reach, in: 1...2048, inputRange: 1...65536)
            }
        }
        Section("Turbulence") {
            EditorSliderRow("Speed", value: $model.turbulence, in: 0...500, inputRange: 0...10000)
            if model.turbulence > 0 {
                EditorSliderRow("Noise Speed", value: $model.noiseSpeed, in: 0...10, inputRange: 0...100)
            }
        }
        if model.turbulence > 0 || model.force == .vortex {
            Section("Audio Response") {
                Toggle("Drive Turbulence and Vortex With Audio", isOn: $model.audio)
                if model.audio {
                    integer("First Band", $model.firstBand, 0...15)
                    integer("Last Band", $model.lastBand, 0...15)
                    Text("Requires audio response to be enabled during playback.").foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var children: some View {
        Section("Child System") {
            Picker("Trigger", selection: $model.child) {
                ForEach(Model.Child.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if model.child != .none {
                integer("Burst", $model.childBurst, 1...24)
                EditorSliderRow("Lifetime (s)", value: $model.childLifetime, in: 0.02...6)
                EditorSliderRow("Speed", value: $model.childSpeed, in: 0...500, inputRange: 0...10000)
                EditorSliderRow("Chance", value: $model.childChance, in: 0...1, percent: true)
                Text("Each trigger emits a fading burst with the parent texture. Up to 48 bursts can run together.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func position(_ x: Binding<Double>, _ y: Binding<Double>) -> some View {
        EditorSliderRow("Offset X", value: x, in: -2048...2048, inputRange: -65536...65536)
        EditorSliderRow("Offset Y", value: y, in: -2048...2048, inputRange: -65536...65536)
    }

    private func integer(_ label: String, _ value: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
        let number = Binding<Double>(get: { Double(value.wrappedValue) }, set: { newValue in
            if let next = Int(exactly: newValue), range.contains(next) { value.wrappedValue = next }
        })
        return EditorSliderRow(label, value: number, in: Double(range.lowerBound)...Double(range.upperBound),
                               step: 1, precision: 0)
    }

    private func span(_ label: String, _ value: Binding<Model.Span>, _ range: ClosedRange<Double>) -> some View {
        func field(_ name: String, _ binding: Binding<Double>) -> some View {
            let number = Binding<Double>(get: { binding.wrappedValue }, set: {
                guard $0.isFinite else { return }
                binding.wrappedValue = min(range.upperBound, max(range.lowerBound, $0))
            })
            return TextField(name, value: number, format: .number.precision(.fractionLength(0...4)).grouping(.never))
                .multilineTextAlignment(.trailing).monospacedDigit().frame(width: 134)
                .accessibilityLabel("\(label) \(name)")
        }
        return LabeledContent(label) {
            HStack {
                field("Min", value.low)
                field("Max", value.high)
            }
        }
    }

    private func apply() {
        do {
            guard !state.selectionLocked, state.editor?.busy == false, var next = state.selected,
                  next.id == layer.id, next.particles == layer.particles else {
                throw EditorFailure("Select the particle layer again to edit its components.")
            }
            next.particles.replacement = try EditorSceneAsset(components: model)
            try next.particles.validateComponents()
            try EditorSceneAsset.validate(state.layers.flatMap { ($0.id == next.id ? next : $0).projectAssets })
            state.change(next)
            dismiss()
        } catch { message = error.localizedDescription }
    }
}
