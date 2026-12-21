import SwiftUI

struct EditorWebWorkspace: View {
    @Bindable var state: EditorWebSession
    let editor: EditorSession
    @State private var ratio: CGFloat = 16 / 9
    @State private var filter = ""
    @State private var showingAssets = false
    @State private var addingProperty = false
    @State private var changedOnDisk = false
    @State private var monitorUnavailable = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HSplitView {
                files.frame(minWidth: 166, idealWidth: 200, maxWidth: 300)
                if state.mode != .preview { source.frame(minWidth: 305, maxWidth: .infinity) }
                if state.mode != .code { preview.frame(minWidth: 335, maxWidth: .infinity) }
            }
            Divider()
            HStack(spacing: 10) {
                Label("Offline", systemImage: "network.slash")
                Label("Muted", systemImage: "speaker.slash")
                Toggle("Allow Safari Web Inspector", isOn: Binding(get: { state.inspecting }, set: state.setInspection))
                    .toggleStyle(.checkbox)
                    .disabled(state.renderer == nil || state.running)
                    .help("Inspect only this preview in Safari’s Develop menu. Access ends when you stop or replace the preview.")
                Divider().frame(height: 12)
                Text(state.status.isEmpty ? "Edit project.json to change the title, properties or entry file." : state.status)
                    .lineLimit(1).help(state.status)
                Spacer()
                if let url = state.output {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        .buttonStyle(.link)
                }
                if state.dirty { Text("Edited") }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 7)
        }
        .task(id: ObjectIdentifier(state.project)) {
            changedOnDisk = false
            monitorUnavailable = false
            guard let folder = state.project.sourceURL?.deletingLastPathComponent() else { return }
            let monitored = await EditorFolderMonitor.watch(folder, changed: { changedOnDisk = true })
            if !Task.isCancelled && !monitored { monitorUnavailable = true }
        }
        .sheet(isPresented: $state.showTranslations) { EditorTranslationSheet(state: state) }
        .sheet(isPresented: $addingProperty) { EditorWebPropertySheet(state: state) }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            EditorProjectMenu(session: editor)
            Button("Run", systemImage: "play.fill") {
                state.run()
            }.help("Run a fresh offline preview (⌘R)")
            ControlGroup {
                Button(state.paused ? "Resume" : "Pause", systemImage: state.paused ? "play" : "pause") {
                    state.togglePause()
                }.help(state.paused ? "Resume preview" : "Pause preview")
                Button("Stop", systemImage: "stop.fill") { state.stop() }.help("Stop preview")
            }.fixedSize().labelStyle(.iconOnly).disabled(state.renderer == nil && !state.running)
            Toggle("Live Reload", isOn: $state.liveReload)
                .disabled(state.renderer == nil).help("Run again after you stop typing")
            Spacer()
            Picker("Layout", selection: $state.mode) {
                ForEach(EditorWebSession.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
            Spacer()
            Button("Properties…", systemImage: "slider.horizontal.3") { addingProperty = true }
            Button(editor.onExport == nil ? "Export…" : "Export & Add…", systemImage: "square.and.arrow.up") {
                state.export()
            }.buttonStyle(.borderedProminent)
        }.padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var files: some View {
        VStack(spacing: 0) {
            TextField("Filter files", text: $filter).textFieldStyle(.roundedBorder).padding(10)
            Divider()
            List(selection: Binding<String?>(get: { state.selected }, set: { if let name = $0 { state.select(name) } })) {
                Section("Source") {
                    ForEach(state.project.sources.filter(matches), id: \.self) { name in
                        HStack {
                            Label(name, systemImage: name == "project.json" ? "slider.horizontal.3" : "doc.text")
                                .lineLimit(1).truncationMode(.middle)
                            if state.changes[name] != nil {
                                Circle().fill(.tint).frame(width: 6, height: 6).help("Changed since import")
                            }
                        }.tag(name).help(name)
                    }
                }
                if state.project.files.count > state.project.sources.count {
                    Section("Assets", isExpanded: $showingAssets) {
                        let source = Set(state.project.sources)
                        ForEach(state.project.files.filter { !source.contains($0) && matches($0) }, id: \.self) { name in
                            Label(name, systemImage: "doc").lineLimit(1).truncationMode(.middle)
                                .help(name).selectionDisabled()
                        }
                    }
                }
            }.listStyle(.sidebar)
            Divider()
            if let origin = state.project.sourceURL {
                if changedOnDisk {
                    Label("Folder changed", systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(.orange).padding(.top, 10)
                        .help("Reload to review external changes. Files in the preview are unchanged.")
                } else if monitorUnavailable {
                    Text("Folder monitoring unavailable").font(.caption).padding(.top, 10)
                }
                Button("Reload from Disk", systemImage: "arrow.clockwise") {
                    Task { await state.reloadFromDisk() }
                }
                .help("Read a fresh copy of \(origin.deletingLastPathComponent().path). Preserve local edits and stop the preview.")
                .padding(.top, 10)
            }
            Text("\(state.project.files.count) files included").font(.caption).foregroundStyle(.secondary).padding(10)
        }
    }

    private func matches(_ name: String) -> Bool {
        filter.isEmpty || name.localizedCaseInsensitiveContains(filter)
    }

    private var source: some View {
        VStack(spacing: 0) {
            HStack {
                Text(state.selected).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("\(state.text.utf8.count) B").font(.caption).foregroundStyle(.secondary)
            }.padding(12)
            Divider()
            if state.fileError.isEmpty {
                EditorWebCode(state: state, name: state.selected, text: state.text)
                    .id(state.selected)
            } else {
                ContentUnavailableView("Source unavailable", systemImage: "doc", description: Text(state.fileError))
            }
        }.frame(maxHeight: .infinity)
    }

    private var preview: some View {
        VStack(spacing: 0) {
            HStack {
                Text(state.stale ? "Out of date" : "Preview").font(.headline)
                if state.running { ProgressView().controlSize(.small) }
                Spacer()
                Picker("Aspect ratio", selection: $ratio) {
                    Text("Free").tag(CGFloat.zero)
                    ForEach([(16, 9), (21, 9), (32, 9), (4, 3), (1, 1), (9, 16)], id: \.0) { w, h in
                        Text("\(w):\(h)").tag(CGFloat(w) / CGFloat(h))
                    }
                }.labelsHidden().fixedSize()
                Picker("Frame rate", selection: $state.fps) {
                    ForEach([15, 24, 30, 60], id: \.self) { Text("\($0) FPS").tag($0) }
                }.labelsHidden().fixedSize()
                    .onChange(of: state.fps) { if state.renderer != nil { state.run() } }
            }.padding(10)
            Divider()
            ZStack {
                Color.black.opacity(0.85)
                if let renderer = state.renderer {
                    EditorWebSurface(renderer: renderer)
                        .id(ObjectIdentifier(renderer))
                        .aspectRatio(ratio > 0 ? ratio : nil, contentMode: .fit)
                } else if !state.running {
                    VStack(spacing: 10) {
                        Image(systemName: "safari").font(.largeTitle)
                        Text("Run to preview local code").font(.headline)
                        Text("Only run sources you trust. Preview uses no system audio or media data.")
                            .multilineTextAlignment(.center).font(.callout)
                            .frame(maxWidth: 260)
                    }.foregroundStyle(.white).padding()
                }
            }.frame(minHeight: 135, maxHeight: .infinity)
            if !state.diagnostic.isEmpty {
                Text(state.diagnostic).textSelection(.enabled).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading).lineLimit(5).padding(10)
            }
            if !state.controls.isEmpty {
                Divider()
                HStack {
                    Text("Test Properties").font(.headline)
                    Spacer()
                    Button("Reset All") { state.tests.removeAll() }.disabled(state.tests.isEmpty)
                }.padding(10)
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(state.controls) { property in
                            PropertyEditorRow(property: property, value: Binding(
                                get: { state.tests[property.id] ?? property.value ?? .null },
                                set: { state.tests[property.id] = $0 }
                            ), reset: { state.tests[property.id] = nil })
                        }
                    }.padding(.horizontal, 12).padding(.bottom, 12)
                }.frame(maxHeight: 180)
            }
        }
    }
}

private struct EditorWebSurface: NSViewRepresentable {
    let renderer: WebWallpaperRenderer
    func makeNSView(context: Context) -> NSView { renderer.view }
    func updateNSView(_ nsView: NSView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 640, height: 360))
    }
}

/// Use a plain AppKit editor so punctuation stays literal in JavaScript and
/// undo, find and paste target only this buffer, never an underlying layer.
private struct EditorWebCode: NSViewRepresentable {
    let state: EditorWebSession
    let name: String
    let text: String

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        let state: EditorWebSession
        let name: String
        let undo = UndoManager()
        init(state: EditorWebSession, name: String) {
            self.state = state
            self.name = name
            undo.levelsOfUndo = 60
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, state.selected == name else { return }
            if !state.edit(view.string, in: name) {
                view.string = state.text
                undo.removeAllActions()
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(state: state, name: name) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isRichText = false
        view.importsGraphics = false
        view.usesFindBar = true
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textContainerInset = NSSize(width: 9, height: 12)
        view.string = text
        view.delegate = context.coordinator
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        view.isEditable = context.environment.isEnabled
        if view.string != text {
            view.string = text
            context.coordinator.undo.removeAllActions()
        }
    }
}
