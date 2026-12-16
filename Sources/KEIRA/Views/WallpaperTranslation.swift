import NaturalLanguage
import SwiftUI
import Translation

enum WallpaperTextKind: String {
  case titles, descriptions, properties
  var key: String { "translation." + rawValue }
}

struct WallpaperTranslationRequest: Hashable, Sendable {
  let text: String
  let target: String
  let revision: Int

  static func onDevice(_ request: Self) async -> String? {
    if #available(macOS 26, *) { return await WallpaperTranslator.shared.translate(request, visible: false) }
    return nil
  }

  static func source(for text: String, target: String) -> String? {
    guard text.utf8.count <= 8192, text.unicodeScalars.contains(where: CharacterSet.letters.contains),
          !text.lowercased().hasPrefix("https://"), !text.lowercased().hasPrefix("http://"),
          let language = NLLanguageRecognizer.dominantLanguage(for: text),
          language != .undetermined else { return nil }
    let source = Locale.Language(identifier: language.rawValue)
    guard source.languageCode != Locale.Language(identifier: target).languageCode else { return nil }
    return language.rawValue
  }
}

struct LibraryTranslationIntegration: ViewModifier {
  let store: WallpaperStore
  @AppStorage("translation.enabled") private var enabled = false
  @AppStorage("translation.target") private var target = "en"
  @AppStorage("translation.revision") private var revision = 0
  @AppStorage(WallpaperTextKind.titles.key) private var titles = true

  private var configuration: WallpaperTitleIndex.Configuration? {
    guard #available(macOS 26, *), enabled, titles else { return nil }
    return .init(target: target, revision: revision)
  }

  func body(content: Content) -> some View {
    content
      .environment(store.titleIndex)
      .onChange(of: configuration, initial: true) { _, value in
        store.configureTitleTranslation(value)
      }
  }
}

struct TranslatedWallpaperContent<Content: View>: View {
  let original: String
  let allowsTranslation: Bool
  let content: (String?) -> Content
  @AppStorage("translation.enabled") private var enabled = false
  @AppStorage("translation.target") private var target = "en"
  @AppStorage private var included: Bool
  @AppStorage("translation.revision") private var revision = 0
  @Environment(WallpaperTitleIndex.self) private var titleIndex: WallpaperTitleIndex?
  let kind: WallpaperTextKind
  @State private var result: (WallpaperTranslationRequest, String)?

  init(_ original: String, kind: WallpaperTextKind, allowsTranslation: Bool = true, @ViewBuilder content: @escaping (String?) -> Content) {
    self.allowsTranslation = allowsTranslation
    self.original = original
    self.content = content
    self.kind = kind
    _included = AppStorage(wrappedValue: true, kind.key)
  }

  var body: some View {
    if #available(macOS 26, *), allowsTranslation, enabled, included {
      let request = WallpaperTranslationRequest(text: original, target: target, revision: revision)
      let cached = kind == .titles ? titleIndex?.cached(request) : nil
      let needsTranslation = cached == nil && !(kind == .titles && titleIndex?.restoring == true)
      content(cached ?? (result?.0 == request ? result?.1 : nil))
        .task(id: needsTranslation ? request : nil) {
          guard needsTranslation else { return }
          let index = kind == .titles ? titleIndex : nil
          guard index?.cached(request) == nil else { return }
          guard let text = await WallpaperTranslator.shared.translate(request),
                !Task.isCancelled, text != original else { return }
          index?.record(text, for: request)
          result = (request, text)
        }
    } else {
      content(nil)
    }
  }
}

struct WallpaperInspectorTitle: View {
  let title: String
  var alignment: HorizontalAlignment = .center
  var allowsTranslation = true

  var body: some View {
    TranslatedWallpaperContent(title, kind: .titles, allowsTranslation: allowsTranslation) { translated in
      VStack(alignment: alignment, spacing: 3) {
        Text(verbatim: translated ?? title).font(.title2.weight(.semibold))
        if translated != nil {
          Text(verbatim: title)
            .font(.callout).foregroundStyle(.secondary)
            .lineLimit(2).help(title)
        }
      }
      .multilineTextAlignment(alignment == .leading ? .leading : .center)
      .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
      .textSelection(.enabled)
    }
  }
}

struct WallpaperText: View {
  let original: String
  let kind: WallpaperTextKind

  let allowsTranslation: Bool

  init(_ original: String, kind: WallpaperTextKind = .titles, allowsTranslation: Bool = true) {
    self.allowsTranslation = allowsTranslation
    self.original = original
    self.kind = kind
  }

  var body: some View {
    TranslatedWallpaperContent(original, kind: kind, allowsTranslation: allowsTranslation) { translation in
      if let translation {
        Text(verbatim: translation).help(original)
      } else {
        Text(verbatim: original)
      }
    }
  }
}

@available(macOS 26, *)
struct TranslationSettingsView: View {
  let index: WallpaperTitleIndex
  @AppStorage("translation.revision") private var revision = 0
  @AppStorage("translation.enabled") private var enabled = false
  @AppStorage("translation.target") private var target = "en"
  @AppStorage(WallpaperTextKind.titles.key) private var titles = true
  @AppStorage(WallpaperTextKind.descriptions.key) private var descriptions = true
  @AppStorage(WallpaperTextKind.properties.key) private var properties = true
  @State private var languages: [String] = []
  @State private var source = "zh-Hans"
  @State private var status: LanguageAvailability.Status?
  @State private var configuration: TranslationSession.Configuration?
  @State private var failure = false

  var body: some View {
    Form {
      Section {
        Toggle("Automatically translate wallpapers", isOn: $enabled)
        Picker("Translate into", selection: $target) { options(selected: target) }
      } footer: {
        Text("Translation runs on this Mac using downloaded languages.")
      }
      if enabled {
        Section("Translate") {
          Toggle("Wallpaper titles", isOn: $titles)
          Toggle("Descriptions", isOn: $descriptions)
          Toggle("Wallpaper properties", isOn: $properties)
        }
      }
      if enabled && titles {
        Section {
          if index.isIndexing {
            ProgressView(value: Double(index.checked), total: Double(index.total)) {
              Text("Checking titles…")
            }
          }
          SettingsActionRow("\(index.translations.count) translated titles", "Refresh", "Refresh Translations") {
            revision &+= 1
          }
          .disabled(index.isIndexing)
        }
      }
      Section {
        Picker("Translate from", selection: $source) { options(selected: source) }
        if source == target {
          Text("Choose a different source language.").foregroundStyle(.secondary)
        } else if status == .installed {
          Label("Downloaded", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        } else if status == .supported {
          SettingsActionRow("Language files", "Download…", "Download Languages…") {
            failure = false
            configuration = .init(source: .init(identifier: source), target: .init(identifier: target))
          }
          .disabled(configuration != nil)
        } else if status == .unsupported {
          Text("This language pair is unavailable.").foregroundStyle(.secondary)
        } else {
          ProgressView().controlSize(.small)
        }
        if failure { Text("Download didn’t finish. Try again.").foregroundStyle(.secondary) }
      } header: {
        Text("Language Downloads")
      }
    }
    .keiraSettingsFormStyle()
    .task {
      languages = await Self.supportedCodes()
    }
    .task(id: [source, target]) {
      failure = false
      status = nil
      let availability = await LanguageAvailability().status(
        from: .init(identifier: source), to: .init(identifier: target))
      if !Task.isCancelled { status = availability }
    }
    .translationTask(configuration) { @Sendable session in
      let prepared = (try? await session.prepareTranslation()) != nil
      await MainActor.run {
        configuration = nil
        guard !Task.isCancelled else { return }
        if prepared {
          status = .installed
          revision &+= 1
        } else { failure = true }
      }
    }
    .disabled(configuration != nil)
  }

  nonisolated private static func supportedCodes() async -> [String] {
    await LanguageAvailability().supportedLanguages.map(\.minimalIdentifier)
  }

  private func options(selected: String) -> some View {
    let codes = Set(languages + [selected]).sorted {
      name($0).localizedStandardCompare(name($1)) == .orderedAscending
    }
    return ForEach(codes, id: \.self) { code in Text(name(code)).tag(code) }
  }

  private func name(_ code: String) -> String {
    Locale.current.localizedString(forIdentifier: code) ?? code
  }
}
