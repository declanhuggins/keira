import SwiftUI

extension EditorSceneScripts.Field {
    static let identity = "export function update(value) {\n    return value;\n}"

    var starter: (name: String, code: String) {
        func update(_ expression: String) -> String {
            "export function update(value) {\n    return \(expression);\n}"
        }
        switch self {
        case .origin:
            return ("Follow cursor", update("new Vec3(input.cursorWorldPosition.x, input.cursorWorldPosition.y, value.z)"))
        case .scale:
            return ("Pulse", """
            export function update(value) {
                const size = 1 + 0.1 * Math.sin(engine.runtime * 2);
                return new Vec3(size, size, 1);
            }
            """)
        case .angles:
            return ("Spin", update("new Vec3(value.x, value.y, engine.runtime)"))
        case .visible:
            return ("Blink", update("Math.sin(engine.runtime * 3) > 0"))
        case .alpha:
            return ("Fade", update("0.5 + 0.5 * Math.sin(engine.runtime)"))
        case .brightness:
            return ("Audio brightness", """
            const audio = engine.registerAudioBuffers(engine.AUDIO_RESOLUTION_16);
            export function update(value) {
                return 1 + audio.average[0];
            }
            """)
        case .color:
            return ("Cycle tint", update("new Vec3(1, 0.5 + 0.5 * Math.sin(engine.runtime), 0.75)"))
        case .text:
            return ("Clock", """
            export function update(value) {
                const now = new Date();
                return now.getHours() + ':' + ('0' + now.getMinutes()).slice(-2);
            }
            """)
        }
    }
}

struct EditorSceneScriptInspector: View {
    typealias Field = EditorSceneScripts.Field
    let state: PackedSceneSession
    let layer: EditorSceneLayout.Layer
    @State private var selected: Field?

    var body: some View {
        let fields = Field.allCases.filter { layer.scripts.allows($0, on: layer) }
        let unbound = fields.filter { layer.scripts.source($0) == nil }
        if !fields.isEmpty {
            Section("SceneScript") {
                ForEach(fields.filter { layer.scripts.source($0) != nil }) { field in
                    Button("Edit \(field.title)…", systemImage: "chevron.left.forwardslash.chevron.right") {
                        selected = field
                    }
                }
                if !unbound.isEmpty {
                    Menu("Bind Script…") {
                        ForEach(unbound) { field in Button(field.title) { selected = field } }
                    }
                }
            }
            .disabled(state.lockedIDs.contains(layer.id))
            .sheet(item: $selected) { field in
                EditorScriptSheet(state: state, layer: layer, field: field)
            }
        }
    }
}

private struct EditorScriptSheet: View {
    typealias Field = EditorSceneScripts.Field
    let state: PackedSceneSession
    let layer: EditorSceneLayout.Layer
    let field: Field
    @State private var draft: String
    @State private var issue = ""
    @State private var checked = false
    @Environment(\.dismiss) private var dismiss
    @State private var editor = ScriptBuffer()

    init(state: PackedSceneSession, layer: EditorSceneLayout.Layer, field: Field) {
        self.state = state
        self.layer = layer
        self.field = field
        _draft = State(initialValue: layer.scripts.source(field) ?? field.starter.code)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(layer.name) · \(field.title)").font(.title3.weight(.semibold)).lineLimit(1)
                Spacer()
                Button("Complete") {
                    guard let view = editor.view else { return }
                    view.window?.makeFirstResponder(view)
                    view.complete(nil)
                }
                Menu("Replace Script") {
                    Button(field.starter.name) { editor.replace(field.starter.code) }
                    Button("Pass Through") { editor.replace(Field.identity) }
                }.fixedSize()
                Menu("Insert API") {
                    ForEach(ScriptBuffer.api, id: \.self) { item in
                        Button(item) { editor.insert(item) }
                    }
                    Divider()
                    Menu("Renderer-dependent Events") {
                        ForEach(["animationEvent(event, value)", "cursorEnter(event)", "cursorLeave(event)",
                                 "cursorClick(event)", "cursorMove(event)", "mediaPropertiesChanged(event)",
                                 "mediaPlaybackChanged(event)"], id: \.self) { handler in
                            Button(handler) { editor.insert("\nexport function \(handler) {\n    \n}\n") }
                        }
                    }
                    ForEach(["init(value)", "update(value)", "applyUserProperties(properties)", "resizeScreen(size)"],
                            id: \.self) { handler in
                        Button(handler) {
                            let body = handler.hasSuffix("(value)") ? "return value;" : ""
                            editor.insert("\nexport function \(handler) {\n    \(body)\n}\n")
                        }
                    }
                }.fixedSize()
            }
            Text("Press F5 to complete API names. The preview uses fallback values. Enable SceneScript in Settings for supported desktop playback.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScriptCode(text: $draft, buffer: editor)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            HStack {
                Button("Check Syntax") {
                    do {
                        try EditorScriptSyntax.check(draft)
                        issue = ""
                        checked = true
                    } catch { issue = error.localizedDescription }
                }
                if !issue.isEmpty {
                    Text(issue).foregroundStyle(.red).textSelection(.enabled)
                } else if checked {
                    Label("Valid JavaScript syntax", systemImage: "checkmark.circle")
                }
                Spacer()
                Text("\(draft.utf8.count) / 16,384 bytes").font(.caption.monospacedDigit())
            }
            Divider()
            HStack {
                if layer.scripts.source(field) != nil {
                    Button("Remove Script", role: .destructive) { commit(nil) }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { commit(draft) }
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.utf8.count > 16_384)
            }
        }
        .padding(18)
        .frame(width: 680, height: 465)
        .onChange(of: draft) { issue = ""; checked = false }
    }

    private func commit(_ source: String?) {
        guard let index = state.layers.firstIndex(where: { $0.id == layer.id }),
              state.layers[index] == layer, !state.lockedIDs.contains(layer.id),
              layer.scripts.allows(field, on: layer) else {
            issue = "The layer changed or is locked. Reopen the script to continue."
            return
        }
        do {
            var next = layer
            try next.scripts.set(source, for: field)
            if source != nil {
                let sources = state.layers.flatMap { item in
                    let scripts = item.id == next.id ? next.scripts : item.scripts
                    return Field.allCases.compactMap { scripts.source($0) }
                }
                guard sources.count <= 64, sources.reduce(0, { $0 + $1.utf8.count }) <= 131_072 else {
                    throw EditorFailure("Keep the Scene within 64 scripts and 128 KiB of source.")
                }
            }
            state.change(next)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

@MainActor private final class ScriptBuffer: NSObject, NSTextViewDelegate {
    static let api = [
        "engine.runtime", "engine.frametime", "engine.timeOfDay", "engine.canvasSize",
        "engine.screenResolution", "engine.userProperties", "input.cursorWorldPosition",
        "Math.PI", "Math.sin(engine.runtime)", "Math.cos(engine.runtime)", "new Vec3(1, 1, 1)", "new Date()"
    ]
    weak var view: NSTextView?
    var text: Binding<String>?
    let undo = UndoManager()
    func undoManager(for view: NSTextView) -> UndoManager? { undo }
    func insert(_ code: String) {
        guard let view else { return }
        view.insertText(code, replacementRange: view.selectedRange())
        view.window?.makeFirstResponder(view)
    }
    func replace(_ code: String) {
        view?.selectAll(nil)
        insert(code)
    }
    func textDidChange(_ notification: Notification) {
        if let view { text?.wrappedValue = view.string }
    }
    func textView(_ textView: NSTextView, completions words: [String], forPartialWordRange range: NSRange,
                  indexOfSelectedItem index: UnsafeMutablePointer<Int>?) -> [String] {
        let source = textView.string as NSString
        guard range.location != NSNotFound, NSMaxRange(range) <= source.length else { return [] }
        let prefix = source.substring(with: range)
        let leading = source.substring(to: range.location)
        let candidates = Self.api.compactMap { item -> String? in
            if let dot = item.firstIndex(of: "."), leading.hasSuffix(String(item[...dot])) {
                return String(item[item.index(after: dot)...])
            }
            return item
        }
        return candidates.filter { $0.hasPrefix(prefix) }
    }
}

private struct ScriptCode: NSViewRepresentable {
    @Binding var text: String
    let buffer: ScriptBuffer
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
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textContainerInset = NSSize(width: 12, height: 12)
        view.string = text
        buffer.view = view
        buffer.text = $text
        buffer.undo.levelsOfUndo = 60
        view.delegate = buffer
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}
