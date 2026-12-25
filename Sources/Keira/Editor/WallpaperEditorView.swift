import SwiftUI

struct EditorAddLayerMenu: View {
    let session: EditorSession

    var body: some View {
        Menu {
            Button { session.chooseMedia() } label: {
                Label("Import Media or Model…", systemImage: "photo.on.rectangle.angled")
            }
            Button { session.openDraft(addLayers: true) } label: {
                Label("From Draft…", systemImage: "doc.on.doc")
            }
            Divider()
            ForEach([EditorLayer.Kind.text, .clock, .nowPlaying, .spectrum, .shape, .particles, .shader], id: \.self) { kind in
                Button { session.insert(.make(kind)) } label: {
                    Label(kind.title, systemImage: kind.symbol)
                }
            }
        } label: { Label("Add Layer", systemImage: "plus") }
        .fixedSize().disabled(!session.capacity)
    }
}

struct WallpaperEditorView: View {
    @Bindable var session: EditorSession
    @State private var targeted = false
    @State private var viewport = EditorDraftViewport()
    @State private var soloID: UUID?
    private var scene: EditorScene { session.project.scene }

    var body: some View {
        Group {
            if let web = session.web {
                EditorWebWorkspace(state: web, editor: session).id(ObjectIdentifier(web))
            } else if let scene = session.packed {
                WallpaperEditorPackedScene(state: scene, editor: session).id(ObjectIdentifier(scene))
            } else {
                draft
            }
        }
        .disabled(session.busy)
        .sheet(isPresented: $session.showSubmission) { EditorWorkshopSheet(session: session) }
        .sheet(isPresented: $session.showNewScene) { EditorNewSceneSheet(session: session) }
        .onChange(of: session.documentID) { viewport.fit(); soloID = nil }
        .onChange(of: scene.layers.map(\.id)) { _, ids in
            if let soloID, !ids.contains(soloID) { self.soloID = nil }
        }
        .overlay {
            if session.busy && session.packed == nil { ProgressView().controlSize(.large) }
        }
    }

    private var draft: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            HSplitView {
                layers.frame(minWidth: 176, idealWidth: 212, maxWidth: 248)
                workspace.frame(minWidth: 368, maxWidth: .infinity, maxHeight: .infinity)
                if session.showsInspector {
                    WallpaperEditorInspector(session: session)
                        .frame(minWidth: 278, idealWidth: 304, maxWidth: 336)
                }
            }
            Divider()
            status
        }
        .sheet(isPresented: $session.showCode) {
            if let layer = session.selected, layer.kind == .shader || layer.usesTexture {
                EditorShaderSheet(session: session, layer: layer)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            EditorProjectMenu(session: session)
            Button { _ = session.save() } label: { Label("Save", systemImage: "square.and.arrow.down") }
                .keyboardShortcut("s")
            ControlGroup {
                Button { session.undo.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .disabled(!session.undo.canUndo).help("Undo")
                Button { session.undo.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                    .disabled(!session.undo.canRedo).help("Redo")
            }.fixedSize().labelStyle(.iconOnly)
            EditorAddLayerMenu(session: session)
            Spacer(minLength: 8)
            EditorModePicker(interactive: $session.interactive)
            Spacer(minLength: 8)
            Group {
                Toggle(isOn: $session.simulateAudio) { Label("Simulate audio", systemImage: "waveform") }
                    .help("Simulate a beat during playback without recording audio")
                Toggle(isOn: $session.showsTimeline) { Label("Timeline", systemImage: "rectangle.bottomthird.inset.filled") }
                    .help("Show or hide the timeline")
                Toggle(isOn: $session.showsInspector) { Label("Inspector", systemImage: "sidebar.right") }
                    .help("Show or hide the inspector")
            }.labelStyle(.iconOnly)
            Button { session.export() } label: {
                Label(session.onExport == nil ? "Export…" : "Export & Add…", systemImage: "square.and.arrow.up")
            }.buttonStyle(.borderedProminent)
                .disabled(!session.canExport)
        }
        .toggleStyle(.button)
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var layers: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Layers").font(.headline)
                Spacer()
                if soloID != nil {
                    Button("End Solo") { soloID = nil }.controlSize(.small)
                }
                Text("\(scene.layers.count)").foregroundStyle(.secondary).monospacedDigit()
            }.padding(12)
            Divider()
            List(selection: $session.selectedID) {
                ForEach(scene.layers) { layer in
                    HStack {
                        Label(layer.name, systemImage: layer.kind.symbol).lineLimit(1)
                            .opacity((soloID.map { $0 == layer.id } ?? layer.visible) ? 1 : 0.5)
                        Spacer(minLength: 0)
                        if soloID == layer.id {
                            Image(systemName: "scope").foregroundStyle(.tint).help("Solo preview")
                        }
                        layerButton(layer, field: \.locked, symbol: layer.locked ? "lock.fill" : "lock.open", title: layer.locked ? "Unlock" : "Lock")
                        layerButton(layer, field: \.visible, symbol: layer.visible ? "eye" : "eye.slash", title: layer.visible ? "Hide" : "Show")
                    }.contentShape(Rectangle()).tag(layer.id)
                        .contextMenu {
                            Button(soloID == layer.id ? "End Solo" : "Solo Layer", systemImage: "scope") {
                                if soloID == layer.id { soloID = nil }
                                else { session.selectedID = layer.id; soloID = layer.id }
                            }
                        }
                }
                .onMove { indices, destination in
                    session.change("Reorder Layers") { $0.layers.move(fromOffsets: indices, toOffset: destination) }
                }
            }
            .listStyle(.sidebar)
            .onDeleteCommand { session.deleteLayer() }
            .overlay {
                if scene.layers.isEmpty {
                    Button("Import Media…") { session.chooseMedia() }
                }
            }
            Divider()
            HStack(spacing: 12) {
                Button { move(-1) } label: { Label("Move forward", systemImage: "chevron.up") }
                    .disabled(session.selectedID == scene.layers.first?.id).help("Move layer forward")
                Button { move(1) } label: { Label("Move backward", systemImage: "chevron.down") }
                    .disabled(session.selectedID == scene.layers.last?.id).help("Move layer backward")
                Spacer()
                Button { session.duplicate() } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                    .disabled(!session.canDuplicateLayer).help("Duplicate selected layer")
                Button { session.deleteLayer() } label: { Label("Delete", systemImage: "trash") }
                    .disabled(!session.canDeleteLayer).help("Remove selected layer")
            }
            .disabled(session.selected == nil).labelStyle(.iconOnly).buttonStyle(.borderless).padding(12)
        }
    }

    private func layerButton(_ layer: EditorLayer, field: WritableKeyPath<EditorLayer,Bool>, symbol: String, title: String) -> some View {
        Button {
            session.change(title + " Layer") { scene in
                guard let index = scene.layers.firstIndex(where: { $0.id == layer.id }) else { return }
                scene.layers[index][keyPath: field].toggle()
            }
        } label: {
            Image(systemName: symbol).frame(width: 16)
        }.buttonStyle(.borderless).help(title).accessibilityLabel(title + " " + layer.name)
    }

    private func move(_ delta: Int) {
        guard let i = scene.layers.firstIndex(where: { $0.id == session.selectedID }),
              scene.layers.indices.contains(i + delta) else { return }
        session.change("Reorder Layers") { $0.layers.swapAt(i, i + delta) }
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black.opacity(0.82)
                WallpaperEditorCanvas(session: session, viewport: viewport, soloID: soloID)
                    .aspectRatio(CGFloat(scene.width) / CGFloat(scene.height), contentMode: .fit)
                    .padding(18)
                    .allowsHitTesting(!session.busy)
                if scene.layers.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "photo.stack").font(.largeTitle)
                        Text("Drop an image, MP4, OBJ, FBX or GLB").font(.headline)
                        Text("Or use Add Layer to begin.").font(.callout)
                    }.foregroundStyle(.white).shadow(radius: 3).allowsHitTesting(false)
                }
            }
            .overlay { if targeted { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3) } }
            .dropDestination(for: URL.self) { urls, _ in
                guard !urls.isEmpty, !session.busy, urls.allSatisfy(\.isFileURL) else { return false }
                if urls.count == 1, let url = urls.first, EditorWebProject.isHTML(url) {
                    session.importHTML(url)
                } else {
                    session.addFiles(urls)
                }
                return true
            } isTargeted: { targeted = $0 }
            if !session.renderError.isEmpty {
                Text(session.renderError).foregroundStyle(.red).textSelection(.enabled)
                    .lineLimit(4).frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            if session.showsTimeline {
                Divider()
                WallpaperEditorTimeline(session: session)
            } else {
                Button(session.playing ? "Pause" : "Play") { session.togglePlayback() }.padding(10)
            }
        }
    }

    private var status: some View {
        HStack(spacing: 10) {
            if session.busy { ProgressView().controlSize(.small) }
            Text("\(scene.width) × \(scene.height)").monospacedDigit()
            Menu(viewport.zoom == 1 && viewport.pan == .zero ? "Fit" : "\(Int(viewport.zoom * 100))%") {
                Button("Fit") { viewport.fit() }.keyboardShortcut("0")
                Button("Show All Origins") { viewport.fit(0.25) }
                ForEach([0.5, 1.5, 2, 4, 8], id: \.self) { scale in
                    Button("\(Int(scale * 100))%") { viewport.fit(scale) }
                }
            }
            .fixedSize().controlSize(.small)
            .help("Pinch or use the mouse wheel to zoom. Scroll with two fingers to pan.")
            Divider().frame(height: 12)
            Text(session.status.isEmpty ? hint : session.status).lineLimit(1)
            Spacer()
            if session.dirty { Text("Edited") }
        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 6)
    }

    private var hint: String {
        if session.interactive { return "Move the pointer to test interaction. Choose Edit to move layers." }
        if session.playing { return "Pause to move or resize layers." }
        if session.selected?.locked == true { return "Unlock this layer to edit it." }
        if session.selected?.keys.isEmpty == false { return "Changing a transform here sets a keyframe." }
        return "Drag to move. Drag the lower-right handle to resize."
    }
}

struct WallpaperEditorTimeline: View {
    let session: EditorSession
    @State private var pathLayer: EditorLayer?
    private var keys: [EditorKeyframe] { session.selected?.keys ?? [] }
    private var duration: Double { session.project.scene.duration }

    var body: some View {
        VStack(spacing: 6) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !session.playing)) { context in
                transport(cursor: session.cursor(at: context.date))
            }
            HStack {
                let index = session.selected?.keyIndex(at: session.position)
                Button {
                    session.toggleKey()
                } label: {
                    Label(index == nil ? "Add Key" : "Remove Key", systemImage: index == nil ? "diamond" : "diamond.fill")
                }.disabled(session.selected?.locked != false || session.playing).labelStyle(.titleAndIcon)
                Button("Motion Path…", systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
                    pathLayer = session.selected
                }
                .help("Draw or edit the position track")
                .disabled(session.selected?.locked != false || session.playing || session.interactive)
                if let index, keys.indices.contains(index), !session.playing {
                    let key = keys[index]
                    Picker("Curve", selection: Binding(get: { key.curve }, set: { value in
                        session.edit("Change Interpolation") { item in
                            if let i = item.keys.firstIndex(where: { $0.id == key.id }) { item.keys[i].curve = value }
                        }
                    })) {
                        ForEach(EditorKeyframe.Curve.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }.labelsHidden().frame(width: 90).disabled(session.selected?.locked == true)
                }
                Spacer()
                Text("\(keys.count) keys").foregroundStyle(.secondary)
                Button { if let time = keys.last(where: { $0.time < session.cursor(at: Date()) - 0.00001 })?.time { session.seek(time) } }
                    label: { Label("Previous key", systemImage: "backward.end") }
                    .help("Previous keyframe")
                Button { if let time = keys.first(where: { $0.time > session.cursor(at: Date()) + 0.00001 })?.time { session.seek(time) } }
                    label: { Label("Next key", systemImage: "forward.end") }
                    .help("Next keyframe")
            }.controlSize(.small).labelStyle(.iconOnly)
        }.padding(12)
        .sheet(item: $pathLayer) { layer in
            EditorMotionPathSheet(session: session, layer: layer)
        }
    }

    private func transport(cursor: Double) -> some View {
        VStack(spacing: 4) {
            HStack {
                Button { session.togglePlayback() } label: {
                    Label(session.playing ? "Pause" : "Play", systemImage: session.playing ? "pause.fill" : "play.fill")
                }.labelStyle(.iconOnly)
                Slider(value: Binding(get: { cursor }, set: { session.seek($0) }), in: 0...1)
                    .accessibilityLabel("Playback position")
                Text(String(format: "%.2f / %.2f s", cursor * duration, duration)).monospacedDigit().font(.caption)
            }
            GeometryReader { track in
                Capsule().fill(.quaternary).frame(height: 4).offset(y: 6)
                Rectangle().fill(.tint).frame(width: 2).offset(x: (track.size.width - 2) * cursor)
                ForEach(keys) { key in
                    EditorTimelineKey(session: session, key: key, active: abs(key.time - cursor) < 0.00001,
                                      width: max(1, track.size.width - 16))
                }
            }.frame(height: 16)
        }
    }
}

private struct EditorTimelineKey: View {
    let session: EditorSession
    let key: EditorKeyframe
    let active: Bool
    let width: CGFloat
    @GestureState private var drag: CGFloat = 0

    var body: some View {
        Image(systemName: "diamond.fill").font(.caption)
            .foregroundStyle(active || drag != 0 ? Color.accentColor : .secondary)
            .frame(width: 16, height: 16).contentShape(Rectangle())
            .onTapGesture { session.seek(key.time) }
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .updating($drag) { gesture, state, _ in
                    if !session.playing && session.selected?.locked == false { state = gesture.translation.width }
                }
                .onEnded { session.moveKey(key.id, to: key.time + $0.translation.width / width) })
            .offset(x: min(width, max(0, width * key.time + drag)))
            .accessibilityLabel("Keyframe at \(key.time * session.project.scene.duration, specifier: "%.2f") seconds")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { session.seek(key.time) }
    }
}
