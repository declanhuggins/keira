import SwiftUI

/// Wallpaper Engine resolves user_* tokens through general.localization,
/// falling back to en-us. Keep property IDs, combo values and rules intact.
struct EditorTranslations {
    typealias Object = [String: Any]
    struct Entry: Identifiable {
        let property: String
        let option: Int?
        let label: String
        var id: String { "\(option ?? -1):\(property)" }
    }
    private let root: Object
    let entries: [Entry]
    let table: [String: Object]
    static let invalid = EditorFailure("Choose a valid project property and a nonempty label up to 4,096 bytes.")

    init(_ manifest: String) throws {
        let layout = try EditorWebPropertyLayout(manifest)
        guard let object = try JSONSerialization.jsonObject(with: Data(manifest.utf8)) as? Object,
              let general = object["general"] as? Object,
              let translation = (general["localization"] ?? Object()) as? [String: Object] else { throw Self.invalid }
        root = object
        table = translation
        entries = layout.items.filter { $0.kind != .groupEnd }.flatMap { item in
            [Entry(property: item.id, option: nil, label: item.label)] + item.choices.enumerated().map {
                Entry(property: item.id, option: $0.offset, label: $0.element.label)
            }
        }
        guard entries.count <= 4096 else { throw Self.invalid }
    }

    func value(for entry: Entry, language: String) -> String {
        if entry.label.hasPrefix("user_") || entry.label.hasPrefix("ui_") {
            return table[language]?[entry.label] as? String ?? ""
        }
        return language == "en-us" ? entry.label : ""
    }

    func applying(_ entry: Entry, language: String, text: String, english: String) throws -> String {
        guard let selected = entries.first(where: { $0.id == entry.id }), selected.label == entry.label,
              (1...4096).contains(english.utf8.count), (1...4096).contains(text.utf8.count),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !english.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              language.firstMatch(of: /^[a-z]{2,3}-[a-z0-9]{2,3}$/) != nil,
              var general = root["general"] as? Object, var items = general["properties"] as? [String:Object],
              var property = items[entry.property] else { throw Self.invalid }
        let token = entry.label.hasPrefix("user_") || entry.label.hasPrefix("ui_")
            ? entry.label : "user_keira_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var languages = table
        for locale in Set(["en-us", language]) {
            if let previous = languages[locale]?[token], !(previous is String) { throw Self.invalid }
        }
        languages["en-us",default: [:]][token] = english
        languages[language,default: [:]][token] = text
        if let index = entry.option {
            guard var choices = property["options"] as? [Object], choices.indices.contains(index) else { throw Self.invalid }
            choices[index]["label"] = token
            property["options"] = choices
        } else { property["text"] = token }
        items[entry.property] = property
        general["localization"] = languages
        general["properties"] = items
        var result = root
        result["general"] = general
        let data = try EditorWebProject.json(result)
        guard data.count <= EditorWebProject.fileLimit else { throw Self.invalid }
        return String(decoding: data, as: UTF8.self)
    }
}

struct EditorTranslationSheet: View {
    let state: EditorWebSession
    @Environment(\.dismiss) private var dismiss
    @State private var editor: EditorTranslations?
    @State private var selected = ""
    @State private var language = "es-es"
    @State private var english = ""
    @State private var text = ""
    @State private var error = ""

    static let languages = Set(Locale.availableIdentifiers.map {
        WallpaperEngineLanguage.preferredCode(for: [$0])
    }).subtracting(["en-us"]).sorted()

    private var entry: EditorTranslations.Entry? { editor?.entries.first { $0.id == selected } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Translate Property Labels").font(.title2.bold())
            if let editor, !editor.entries.isEmpty {
                Form {
                    Picker("Label", selection: $selected) {
                        ForEach(editor.entries) { row in
                            let suffix = row.option.map { " · Choice \($0+1)" } ?? ""
                            Text(row.property + suffix + " · " + String(row.label.prefix(40))).tag(row.id)
                        }
                    }
                    TextField("English fallback", text: $english, axis: .vertical).lineLimit(1...5)
                    Picker("Language", selection: $language) {
                        ForEach(Self.languages, id: \.self) { code in
                            Text(Locale.current.localizedString(forIdentifier: code) ?? code).tag(code)
                        }
                    }
                    TextField("Translation", text: $text, axis: .vertical).lineLimit(1...5)
                }.textFieldStyle(.roundedBorder)
                Text("Labels sharing a translation key change together. Other languages and all property values are preserved.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if error.isEmpty { Text("Add a property first.") }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { save() }.keyboardShortcut(.defaultAction).disabled(entry == nil || text.isEmpty)
            }
        }.padding(18).frame(width: 560)
        .onChange(of: selected) { load() }
        .onChange(of: language) {
            if let editor, let entry { text = editor.value(for: entry, language: language) }
            error = ""
        }
        .onAppear {
            do {
                let name = EditorWebProject.manifest
                editor = try EditorTranslations(state.changes[name] ?? state.project.read(name))
                selected = editor?.entries.first?.id ?? ""
                load()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func load() {
        guard let editor, let entry else { return }
        english = editor.value(for: entry, language: "en-us")
        text = editor.value(for: entry, language: language)
        error = ""
    }

    private func save() {
        guard let editor, let entry else { return }
        do {
            let result = try editor.applying(entry, language: language, text: text, english: english)
            state.select(EditorWebProject.manifest)
            guard state.edit(result, in: EditorWebProject.manifest) else { error = state.status; return }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
