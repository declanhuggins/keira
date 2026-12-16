import SwiftUI

struct WallpaperEditorPackedScene: View {
    @Bindable var state: PackedSceneSession
    @Bindable var editor: EditorSession
    private enum Tool: String, CaseIterable {
        case move = "Move", scale = "Scale", rotate = "Rotate", pan = "Pan"
        var icon: String {
            switch self {
            case .move: "arrow.up.and.down.and.arrow.left.and.right"
            case .scale: "arrow.up.left.and.arrow.down.right"
            case .rotate: "rotate.right"
            case .pan: "hand.raised"
            }
        }
    }
    @State private var tool = Tool.move
    @State private var viewport: EditorSceneViewport
    @State private var showGuides = true
    @State private var downPoint: CGPoint?
    @State private var dragStart: PackedSceneSession.Layer?
    @State private var dragID = UUID()
    @State private var initialPan: CGSize = .zero
    @State private var moved = false

    init(state: PackedSceneSession, editor: EditorSession) {
        self.state = state
        self.editor = editor
        _viewport = State(initialValue: EditorSceneViewport(scene: state.copy.scene.size))
    }

    private var enabled: Bool { state.store.settings.enablesExperimentalSceneRuntime }
    private var preview: EditorScenePreview { state.preview }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Button("New Draft…") { editor.newDocument() }
                ControlGroup {
                    Button("Undo", systemImage: "arrow.uturn.backward") { editor.undo.undo() }
                        .disabled(!editor.undo.canUndo)
                    Button("Redo", systemImage: "arrow.uturn.forward") { editor.undo.redo() }
                        .disabled(!editor.undo.canRedo)
                }.labelStyle(.iconOnly).fixedSize()
                Spacer(minLength: 3)
                EditorModePicker(interactive: $editor.interactive).disabled(!enabled)
                Divider().frame(height: 18)
                tools
                Spacer(minLength: 3)
                Button("Save Copy to Library", systemImage: "square.and.arrow.down") { state.publish() }
                    .keyboardShortcut("s").buttonStyle(.borderedProminent)
                    .help("Save a new local Scene without changing the original wallpaper.")
                    .disabled(state.saved != nil && !state.dirty)
            }.padding(12)
            Divider()
            HSplitView {
                sidebar.frame(minWidth: 165, idealWidth: 205, maxWidth: 260)
                workspace.frame(minWidth: 355, maxWidth: .infinity, maxHeight: .infinity)
                inspector.frame(minWidth: 270, idealWidth: 300, maxWidth: 390)
            }
        }
        .overlay(alignment: .bottom) {
            if !state.message.isEmpty {
                Text(state.message).lineLimit(2).padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule()).padding(12).allowsHitTesting(false)
            }
        }
        .task(id: editor.busy ? "" : state.message) {
            guard !state.message.isEmpty, !editor.busy else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { state.message = "" }
        }
        .onChange(of: state.title) {
            editor.window?.isDocumentEdited = state.dirty
            editor.window?.title = "Wallpaper Editor — " + state.title
        }
        .onChange(of: enabled, initial: true) { state.startPreview() }
        .onChange(of: editor.interactive) {
            downPoint = nil
            dragStart = nil
            preview.setInteractive(editor.interactive, layers: state.layers)
        }
        .onDisappear { preview.stop() }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Layers").font(.headline).lineLimit(1)
                Spacer()
                if let solo = state.soloID {
                    Button("End Solo") { state.toggleSolo(solo) }.controlSize(.small)
                } else {
                    Menu("Add Layer", systemImage: "plus") {
                        Button("Image…", systemImage: "photo") { state.chooseImage() }
                        Button("Text", systemImage: "textformat") { state.insert() }
                    }.disabled(!state.canInsert).fixedSize()
                }
            }.padding(10)
            Divider()
            List(selection: $state.selection) {
                ForEach(state.layers.reversed()) { layer in
                    HStack {
                        Image(systemName: icon(layer.kind)).foregroundStyle(.secondary).frame(width: 16)
                        Text(verbatim: layer.name).lineLimit(1)
                        Spacer()
                        if let visible = layer.visible {
                            Button(visible ? "Hide" : "Show", systemImage: visible ? "eye" : "eye.slash") {
                                var next = layer
                                next.visible = !visible
                                state.change(next)
                            }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                    }.contentShape(Rectangle()).tag(layer.id).help(layer.name)
                        .contextMenu {
                            Button(state.soloID == layer.id ? "End Solo" : "Solo Layer", systemImage: "scope") {
                                state.selection = layer.id
                                state.toggleSolo(layer.id)
                            }.disabled(layer.kind == "sound")
                            Button("Show in Canvas", systemImage: "viewfinder") {
                                state.selection = layer.id
                                showGuides = true
                                if let guide = guides.first(where: { $0.id == layer.id }) {
                                    viewport.fit(including: [guide.origin] + guide.corners)
                                }
                            }.disabled(layer.origin == nil)
                            Divider()
                            Button("Duplicate", systemImage: "plus.square.on.square") {
                                state.insert(duplicate: layer)
                            }.disabled(!state.canInsert)
                        }
                }
                .onMove { indices, destination in state.reorder(from: indices, to: destination) }
            }.listStyle(.sidebar)
            Divider()
            HStack(spacing: 16) {
                Button("Move Up", systemImage: "arrow.up") { state.move(1) }
                    .disabled(state.selection == state.layers.last?.id)
                Button("Move Down", systemImage: "arrow.down") { state.move(-1) }
                    .disabled(state.selection == state.layers.first?.id)
                Spacer()
                Button("Duplicate", systemImage: "plus.square.on.square") {
                    if let layer = state.selected { state.insert(duplicate: layer) }
                }.disabled(!state.canInsert)
                Button("Delete Layer", systemImage: "trash") { state.remove() }.disabled(!state.canRemove)
            }.labelStyle(.iconOnly).disabled(state.selected == nil).padding(10)
        }
    }

    private func icon(_ kind: String) -> String {
        switch kind {
        case "image": "photo"
        case "text": "textformat"
        case "sound": "waveform"
        case "particle": "sparkles"
        case "light": "lightbulb"
        case "model": "cube"
        default: "square.stack.3d.up"
        }
    }

    private var guides: [EditorSceneGuide] { EditorSceneGuide.make(state.layers) }

    @ViewBuilder private var tools: some View {
        Picker("Transform", selection: $tool) {
            ForEach(Tool.allCases, id: \.self) { mode in
                Image(systemName: mode.icon).tag(mode).help(mode.rawValue).accessibilityLabel(mode.rawValue)
            }
        }.labelsHidden().pickerStyle(.segmented).fixedSize().disabled(editor.interactive)
        Toggle("Show Handles", systemImage: "scope", isOn: $showGuides)
            .toggleStyle(.button).labelStyle(.iconOnly).help("Show transform handles").disabled(editor.interactive)
        Button(preview.paused ? "Play" : "Pause", systemImage: preview.paused ? "play.fill" : "pause.fill") {
            preview.togglePlayback()
        }.labelStyle(.iconOnly).disabled(preview.view == nil).help(preview.paused ? "Play" : "Pause")
        Menu {
            Button("Fit Canvas") { viewport.fit() }.keyboardShortcut("0")
            Button("Fit All Layers") {
                viewport.fit(including: guides.flatMap { [$0.origin] + $0.corners })
                showGuides = true
            }.keyboardShortcut("0", modifiers: [.command, .shift])
            Divider()
            Button("Zoom In") { viewport.magnify(by: 1.25, at: viewport.center) }.keyboardShortcut("=")
            Button("Zoom Out") { viewport.magnify(by: 0.8, at: viewport.center) }.keyboardShortcut("-")
            Divider()
            ForEach([0.25, 0.5, 1, 1.5, 2, 3, 4], id: \.self) { level in
                Button("\(Int(level * 100))%") { viewport.fit(); viewport.zoom = level }
            }
        } label: {
            Text(viewport.zoom == 1 && viewport.pan == .zero ? "Fit" : "\(Int((viewport.zoom * 100).rounded()))%")
                .monospacedDigit()
        }.frame(width: 82).help("Pinch or scroll the mouse wheel to zoom. Scroll with two fingers to pan.")
    }

    private var workspace: some View {
        GeometryReader { geometry in
            let guides = self.guides
            ZStack {
                Color.black.opacity(0.16)
                if enabled, let view = preview.view, viewport.size != .zero {
                    let frame = viewport.frame
                    EditorSceneSurface(view: view).id(ObjectIdentifier(view))
                        .frame(width: viewport.scene.width * viewport.fitScale, height: viewport.scene.height * viewport.fitScale)
                        .scaleEffect(viewport.zoom).position(x: frame.midX, y: frame.midY).allowsHitTesting(false)
                    if !editor.interactive && showGuides {
                        EditorSceneOverlay(viewport: viewport, guides: guides, selected: state.selection,
                                           name: state.selected?.name ?? "", solo: state.soloID)
                            .allowsHitTesting(false)
                    }
                    EditorCanvasInput(enabled: !editor.busy) { handle($0, guides: guides) }
                }
                if !enabled {
                    ContentUnavailableView("Scene Playback Is Off", systemImage: "play.slash",
                                           description: Text("Enable Scene playback in Settings to preview your edits."))
                } else if let error = preview.error {
                    VStack {
                        Text("Preview unavailable").font(.headline)
                        Text(error).lineLimit(4).multilineTextAlignment(.center)
                        Button("Retry") { state.startPreview() }
                    }.padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)).padding()
                } else if preview.view == nil {
                    ProgressView("Opening Scene…")
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
            .onChange(of: geometry.size, initial: true) {
                viewport.size = geometry.size
                if !editor.interactive && geometry.size != .zero && viewport.zoom == 1 && viewport.pan == .zero,
                   let selected = guides.first(where: { $0.id == state.selection }) { viewport.reveal(selected.origin) }
            }
            .onChange(of: state.selection) {
                if !editor.interactive && downPoint == nil,
                   let selected = guides.first(where: { $0.id == state.selection }) { viewport.reveal(selected.origin) }
            }
        }
    }

    private func handle(_ input: EditorCanvasInput.Event, guides: [EditorSceneGuide]) {
        switch input {
        case .zoom(let factor, let point):
            if downPoint == nil { viewport.magnify(by: factor, at: point) }
        case .pan(let delta):
            guard downPoint == nil else { return }
            viewport.pan.width += delta.width
            viewport.pan.height += delta.height
        case .fit: viewport.fit()
        case .hover(let point):
            guard editor.interactive else { return }
            if let normalized = viewport.pointer(point) { preview.pointer(normalized, phase: "move") }
            else { preview.resetPointer() }
        case .leave:
            if editor.interactive && downPoint == nil { preview.resetPointer() }
        case .down(let point):
            moved = false
            if editor.interactive {
                guard let normalized = viewport.pointer(point) else { return }
                preview.pointer(normalized, phase: "down")
            } else {
                initialPan = viewport.pan
                if tool != .pan && showGuides, let hit = guides.reversed().first(where: { guide in
                    guard guide.visible, state.soloID == nil || state.soloID == guide.id,
                          guide.emitter || viewport.isOutside(guide.origin) || guide.id == state.selection else { return false }
                    let p = viewport.screen(guide.origin)
                    return hypot(point.x - p.x, point.y - p.y) <= 10
                }) { state.selection = hit.id }
                dragStart = state.selected
                dragID = UUID()
            }
            downPoint = point
        case .drag(let point):
            guard let start = downPoint else { return }
            if editor.interactive {
                if let value = viewport.pointer(point, clamp: true) { preview.pointer(value, phase: "move") }
                return
            }
            let delta = CGSize(width: point.x - start.x, height: point.y - start.y)
            guard moved || hypot(delta.width, delta.height) >= 2 else { return }
            moved = true
            if tool == .pan {
                viewport.pan = CGSize(width: initialPan.width + delta.width, height: initialPan.height + delta.height)
                return
            }
            guard var item = dragStart, item.id == state.selection, let origin = item.origin,
                  let guide = guides.first(where: { $0.id == item.id }) else { return }
            switch tool {
            case .move:
                let shift = guide.localDelta(delta, scale: viewport.scale)
                let next = CGPoint(x: origin.x + shift.width, y: origin.y + shift.height)
                guard abs(next.x) <= 16_777_216, abs(next.y) <= 16_777_216 else { return }
                item.origin = next
            case .scale:
                guard let scale = item.scale else { return }
                let factor = exp(max(-6, min(6, (delta.width - delta.height) / 150)))
                item.scale = CGPoint(x: scale.x * factor, y: scale.y * factor)
            case .rotate:
                if let rotation = item.rotation { item.rotation = rotation + delta.width }
            case .pan: return
            }
            state.change(item, key: "drag-" + dragID.uuidString)
        case .up(let point):
            defer { downPoint = nil; dragStart = nil }
            guard let start = downPoint else { return }
            if editor.interactive {
                if let value = viewport.pointer(point, clamp: true) { preview.pointer(value, phase: "up") }
                if viewport.pointer(point) == nil { preview.resetPointer() }
            } else if !moved && tool != .pan {
                if showGuides, let guide = guides.first(where: { $0.id == state.selection }) {
                    let p = viewport.screen(guide.origin)
                    if hypot(start.x - p.x, start.y - p.y) <= 10 { return }
                }
                let world = viewport.world(point)
                if let hit = state.layers.last(where: { (state.soloID == nil || $0.id == state.soloID) && $0.contains(world) }) {
                    state.selection = hit.id
                }
            }
        }
    }


    private func coordinate(_ title: String, _ value: Binding<CGFloat>) -> some View {
        let number = Binding<Double>(get: { value.wrappedValue }, set: { next in
            if abs(next) <= 16_777_216 { value.wrappedValue = next }
        })
        return TextField(title, value: number, format: .number.precision(.fractionLength(0...3)))
    }

    private func fieldLabel(_ field: String) -> String {
        switch field {
        case "origin": "Position"
        case "angles": "Rotation"
        case "alpha": "Opacity"
        case "pointsize": "Font Size"
        default: field.capitalized
        }
    }

    private var inspector: some View {
        Form {
            Section("Local Copy") { TextField("Title", text: $state.title) }
            if let item = state.selected {
                Section("Layer") {
                    TextField("Name", text: state.binding(item, \.name))
                    if item.visible != nil { Toggle("Visible", isOn: state.binding(item, \.visible, fallback: true)) }
                    if item.kind == "sound" { Text("The editor preview is muted.").foregroundStyle(.secondary) }
                    if item.text != nil {
                        TextField("Text", text: state.binding(item, \.text, fallback: ""), axis: .vertical)
                    }
                    if item.pointSize != nil {
                        EditorSliderRow("Font Size", value: state.binding(item, \.pointSize, fallback: 32), in: 1...512, step: 1)
                    }
                    if item.alpha != nil {
                        EditorSliderRow("Opacity", value: state.binding(item, \.alpha, fallback: 1), in: 0...1, percent: true)
                    }
                    if item.brightness != nil {
                        EditorSliderRow("Brightness", value: state.binding(item, \.brightness, fallback: 1), in: 0...5, inputRange: 0...10)
                    }
                }
                if !item.linkedFields.isEmpty {
                    Section("Use Manual Values") {
                        ForEach(item.linkedFields, id: \.self) { field in
                            let overrides = state.binding(item, \.manualFields)
                            Toggle(fieldLabel(field), isOn: Binding(get: {
                                overrides.wrappedValue.contains(field)
                            }, set: { manual in
                                if manual { overrides.wrappedValue.insert(field) }
                                else { overrides.wrappedValue.remove(field) }
                            }))
                        }
                        Text("Turn on a field to replace its property or script binding in this copy.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                if let origin = item.origin {
                    Section(item.child ? "Transform in Parent" : "Transform") {
                        let point = state.binding(item, \.origin, fallback: origin)
                        coordinate("X", point.x)
                        coordinate("Y", point.y)
                        if let scale = item.scale {
                            let factor = state.binding(item, \.scale, fallback: scale)
                            coordinate("Scale X", factor.x)
                            coordinate("Scale Y", factor.y)
                        }
                        if item.rotation != nil {
                            TextField("Rotation (°)", value: state.binding(item, \.rotation, fallback: 0), format: .number)
                        }
                        if !editor.interactive {
                            Text("Drag on the canvas to \(tool.rawValue.lowercased()).").foregroundStyle(.secondary)
                        }
                    }
                }
                if item.kind == "text" {
                    EditorSceneTextInspector(style: state.binding(item, \.textStyle))
                }
                if item.kind == "particle" {
                    EditorSceneParticleInspector(particles: state.binding(item, \.particles))
                }
                if item.kind == "sound" {
                    EditorSceneAudioInspector(audio: state.binding(item, \.audio))
                } else {
                    EditorSceneEffectsInspector(effects: state.binding(item, \.effects), library: state.layers.map(\.effects))
                        .id("effects-\(item.id)")
                    EditorSceneAnimationInspector(animation: state.binding(item, \.animation), layer: item) { pose in
                        var frame = state.layers
                        if let pose {
                            guard pose.id == state.selection,
                                  let index = frame.firstIndex(where: { $0.id == pose.id }) else { return }
                            frame[index] = pose
                        }
                        state.preview.request(frame)
                    }
                        .id("animation-\(item.id)")
                }
                if let index = item.sourceIndex, index == item.id {
                    Button("Reset Layer") { state.change(state.copy.scene.layers[index]) }
                        .disabled(item == state.copy.scene.layers[index])
                }
            }
        }.formStyle(.grouped)
    }
}
