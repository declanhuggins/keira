import AppKit
import SwiftUI

struct SettingsView: View {
  @Bindable var store: WallpaperStore
  let menuNavigation: MenuNavigation

  @SceneStorage("settings.selectedCategory") private var category: SettingsCategory = .general
  @State private var history = SettingsHistory()
  @State private var settingsSearch = ""
  @FocusState private var searchFocused: Bool

  var body: some View {
    NavigationSplitView(columnVisibility: .constant(.all)) {
      settingsSidebar
        .background(SettingsSidebarBehavior())
        .navigationSplitViewColumnWidth(SettingsSidebarBehavior.width)
        .toolbar(removing: .sidebarToggle)
    } detail: {
      settingsDetail(for: category)
        .frame(minWidth: 492)
        .toolbar {
          ToolbarItem(placement: .navigation) {
            ControlGroup {
              Button("Back", systemImage: "chevron.backward") { navigate(.back) }
                .disabled(!history.canGoBack)
                .help("Go Back")
              Button("Forward", systemImage: "chevron.forward") { navigate(.forward) }
                .disabled(!history.canGoForward)
                .help("Go Forward")
            }
            .controlGroupStyle(.navigation)
          }
        }
    }
    .frame(minWidth: SettingsSidebarBehavior.width + 492, minHeight: 480)
    .onSubmit(of: .search) {
      guard isFiltering, let first = SettingsCategory.matches(settingsSearch).first else { return }
      navigate(.select(first))
    }
    .focusedSceneValue(\.settingsCommands, SettingsCommands(
      find: { searchFocused = true },
      back: history.canGoBack ? { navigate(.back) } : nil,
      forward: history.canGoForward ? { navigate(.forward) } : nil
    ))
    .onChange(of: menuNavigation.settings, initial: true) { _, destination in
      guard let destination else { return }
      settingsSearch = ""
      navigate(.select(destination))
      menuNavigation.settings = nil
    }
  }

  private func navigate(_ action: SettingsHistory.Action) {
    category = history.navigate(action, from: category)
    if !settingsSearch.isEmpty && !SettingsCategory.matches(settingsSearch).contains(category) {
      settingsSearch = ""
    }
  }

  private var isFiltering: Bool {
    settingsSearch.contains { !$0.isWhitespace }
  }

  private var settingsSidebar: some View {
    let matches = SettingsCategory.matches(settingsSearch)
    let selection = Binding<SettingsCategory?>(
      get: { matches.contains(category) ? category : nil },
      set: { if let page = $0 { navigate(.select(page)) } }
    )
    return List(selection: selection) {
      if isFiltering {
        categoryRows(matches)
      } else {
        ForEach(SettingsCategory.groups, id: \.title) { group in
          Section { categoryRows(group.pages) }
        }
      }
    }
    .listStyle(.sidebar)
    .scrollEdgeEffectStyle(.soft, for: .top)
    .overlay {
      if matches.isEmpty {
        Text("No matching settings").foregroundStyle(.secondary)
      }
    }
    .searchable(text: $settingsSearch, placement: .sidebar)
    .searchFocused($searchFocused)
  }

  private func categoryRows(_ pages: [SettingsCategory]) -> some View {
    ForEach(pages) { page in
      Label {
        Text(page.title)
      } icon: {
        SettingsCategoryIcon(category: page)
      }
      .tag(page)
    }
  }

  @ViewBuilder
  private func settingsDetail(for category: SettingsCategory) -> some View {
    switch category {
    case .translation:
      if #available(macOS 26, *) {
        SettingsPage(title: category.title) { TranslationSettingsView(index: store.titleIndex) }
      } else {
        GeneralSettingsView(store: store)
      }
    case .general:
      GeneralSettingsView(store: store)
    case .motion:
      MotionSettingsView(store: store)
    case .libraryLocations:
      SettingsPage(title: category.title) {
        LibraryLocationsSettingsView(store: store)
      }
    case .wallpaperAccess:
      SettingsPage(title: category.title) {
        WebWallpaperAccessView(store: store)
          .id(store.settings.showsMatureContent)
      }
    case .playback:
      PlaybackSettingsView(store: store)
    case .performance:
      PerformanceSettingsView(store: store)
    case .cache:
      CacheSettingsView(store: store)
    case .hotkeys:
      HotkeysSettingsView()
    case .displays:
      DisplaysSettingsView(store: store)
    case .automation:
      SettingsPage(title: category.title) { WallpaperAutomationView(store: store) }
    case .applicationRules:
      SettingsPage(title: category.title) {
        ApplicationRulesSettingsView(store: store)
      }
    case .systemIntegration:
      SystemIntegrationSettingsView(store: store)
    case .sceneRuntime:
      SettingsPage(title: category.title) {
        SceneRuntimeSettingsView(store: store)
      }
    case .steam:
      SettingsPage(title: category.title) {
        SteamSetupView(store: store)
      }
    #if DEBUG
    case .mobilePairing:
      MobilePairingSettingsView(store: store)
    #endif
    case .about:
      SettingsPage(title: category.title) {
        KeiraAboutView(showRendererLog: store.revealSceneRuntimeLog)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }
}

/// The search field and toolbar follow the native pane, not the SwiftUI list.
/// Keep the split item fixed even when SwiftUI restores its sidebar defaults.
struct SettingsSidebarBehavior: NSViewRepresentable {
  static let width: CGFloat = 228

  func makeNSView(context: Context) -> Installer { Installer() }
  func updateNSView(_ view: Installer, context: Context) {}

  final class Installer: NSView {
    private var observations: [NSKeyValueObservation] = []

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      observations.removeAll()
      guard window != nil else { return }
      var ancestor = superview
      while let view = ancestor {
        if let split = view as? NSSplitView,
           let controller = split.delegate as? NSSplitViewController,
           let item = controller.splitViewItems.first, item.behavior == .sidebar {
          let width = SettingsSidebarBehavior.width
          observations = [
            item.observe(\.canCollapse, options: [.initial]) { sidebar, _ in
              if sidebar.canCollapse { sidebar.canCollapse = false }
            },
            item.observe(\.minimumThickness, options: [.initial]) { sidebar, _ in
              if sidebar.minimumThickness != width { sidebar.minimumThickness = width }
            },
            item.observe(\.maximumThickness, options: [.initial]) { sidebar, _ in
              if sidebar.maximumThickness != width { sidebar.maximumThickness = width }
            },
          ]
          return
        }
        ancestor = view.superview
      }
    }
  }
}

/// Only the selected pane is restored when the window reopens.
struct SettingsHistory {
  enum Action {
    case select(SettingsCategory), back, forward
  }

  private var previous: [SettingsCategory] = []
  private var next: [SettingsCategory] = []

  var canGoBack: Bool { !previous.isEmpty }
  var canGoForward: Bool { !next.isEmpty }

  mutating func navigate(_ action: Action, from current: SettingsCategory) -> SettingsCategory {
    switch action {
    case .select(let destination):
      guard destination != current else { return current }
      previous.append(current)
      next.removeAll()
      return destination
    case .back:
      guard let destination = previous.popLast() else { return current }
      next.append(current)
      return destination
    case .forward:
      guard let destination = next.popLast() else { return current }
      previous.append(current)
      return destination
    }
  }
}

private struct SettingsCategoryIcon: View {
  let category: SettingsCategory
  @Environment(\.colorScheme) private var colorScheme
  @ScaledMetric(relativeTo: .body) private var side: CGFloat = 14

  var body: some View {
    let dark = colorScheme == .dark
    Image(systemName: category.systemImage)
      .resizable()
      .scaledToFit()
      .symbolRenderingMode(.monochrome)
      .foregroundStyle(dark ? category.tint : .white)
      .padding(side * 0.13)
      .frame(width: side, height: side)
      .background((dark ? Color(white: 0.12) : category.tint).gradient,
                  in: .rect(cornerRadius: side * 0.23))
      .accessibilityHidden(true)
  }
}

enum SettingsCategory: String, Identifiable, CaseIterable {
  case general
  case translation
  case motion
  case libraryLocations
  case playback
  case wallpaperAccess
  case performance
  case cache
  case hotkeys
  case displays
  case applicationRules
  case automation
  #if DEBUG
  case mobilePairing
  #endif
  case systemIntegration
  case sceneRuntime
  case steam
  case about

  struct Group {
    let title: String
    let pages: [SettingsCategory]
  }

  static var groups: [Group] {
    var keira: [SettingsCategory] = []
    #if DEBUG
    keira.append(.mobilePairing)
    #endif
    keira.append(.about)
    var library: [SettingsCategory] = [.steam, .libraryLocations]
    if #available(macOS 26, *) { library.append(.translation) }
    return [
      Group(title: "Essentials", pages: [.general, .playback, .performance, .motion]),
      Group(title: "Wallpaper", pages: [.displays, .systemIntegration, .wallpaperAccess, .sceneRuntime]),
      Group(title: "Controls", pages: [.automation, .applicationRules, .hotkeys]),
      Group(title: "Library", pages: library + [.cache]),
      Group(title: "Keira", pages: keira)
    ]
  }

  static func matches(_ query: String) -> [Self] {
    let words = query.split(whereSeparator: \.isWhitespace)
    return groups.flatMap { group in
      group.pages.filter { page in
        let terms = "\(group.title) \(page.title) \(page.keywords)"
        return words.allSatisfy { terms.localizedStandardContains(String($0)) }
      }
    }
  }

  private var keywords: String {
    switch self {
    case .general: "login startup menu bar dock appearance theme mature library refresh macOS wallpapers single click"
    case .translation: "language translate titles descriptions properties downloads"
    case .motion: "animation hover previews reduce motion still"
    case .libraryLocations: "folders paths import"
    case .wallpaperAccess: "web permissions privacy synced album lrclib weather location fonts unsplash images music spotify media players metadata lyrics artwork swinsian apple tv quicktime vlc now playing browser safari helium chrome firefox"
    case .playback: "behavior pause audio mute volume battery power fullscreen mouse scaling web window coverage threshold"
    case .performance: "behavior rendering thermal heat frame rate fps quality energy resolution effects shadows battery textures anti-aliasing"
    case .cache: "storage disk download cache network previews downloads aerials offline streaming"
    case .hotkeys: "hotkeys keys shortcuts global pause next previous"
    case .displays: "monitors screens profiles"
    case .automation: "behavior sunrise sunset location coordinates desktop automation shortcuts siri spotlight focus light dark appearance spaces"
    case .applicationRules: "behavior app rules pause mute overrides bundle identifier"
    #if DEBUG
    case .mobilePairing: "mobile connect pairing companion sync qr phone tailscale"
    #endif
    case .systemIntegration: "macOS integration desktop sync lock screen saver screensaver standalone setup repair troubleshooting"
    case .sceneRuntime: "runtime assets renderer scenescript audio responsive"
    case .steam: "workshop discover recommendations api key subscriptions downloads console repair installation login sign in account guest steam guard"
    case .about: "version updates help privacy website renderer log"
    }
  }

  var id: String { rawValue }

  var title: String {
    switch self {
    case .general: "General"
    case .translation: "Translation"
    case .motion: "Motion"
    case .libraryLocations: "Library Locations"
    case .wallpaperAccess: "Wallpaper Access"
    case .playback: "Playback"
    case .performance: "Performance"
    case .cache: "Cache & Network"
    case .hotkeys: "Keyboard Shortcuts"
    case .displays: "Displays"
    case .automation: "Automation"
    case .applicationRules: "Application Rules"
    #if DEBUG
    case .mobilePairing: "iPhone & iPad"
    #endif
    case .systemIntegration: "Lock Screen & Saver"
    case .sceneRuntime: "Scene Wallpapers"
    case .steam: "Steam Workshop"
    case .about: "About"
    }
  }

  var tint: Color {
    switch self {
    case .general, .hotkeys, .cache, .systemIntegration: .gray
    case .playback: .pink
    case .performance: .green
    case .motion, .translation: .teal
    case .automation: .orange
    case .sceneRuntime, .applicationRules: .purple
    case .displays, .wallpaperAccess, .libraryLocations, .steam, .about: .blue
    #if DEBUG
    case .mobilePairing: .blue
    #endif
    }
  }

  var systemImage: String {
    switch self {
    case .general: "gearshape"
    case .translation: "globe"
    case .motion: "photo.stack"
    case .libraryLocations: "folder"
    case .wallpaperAccess: "hand.raised"
    case .playback: "play.rectangle"
    case .performance: "gauge.with.dots.needle.50percent"
    case .cache: "internaldrive"
    case .hotkeys: "keyboard"
    case .displays: "display.2"
    case .automation: "clock.arrow.2.circlepath"
    case .applicationRules: "app.badge"
    #if DEBUG
    case .mobilePairing: "ipad.and.iphone"
    #endif
    case .systemIntegration: "lock.display"
    case .sceneRuntime: "cube.transparent"
    case .steam: "gamecontroller"
    case .about: "info.circle"
    }
  }
}

struct SettingsPage<Content: View>: View {
  let title: String
  @ViewBuilder let content: Content

  var body: some View {
    // Bound the rows, keeping the scroll edge and scroller full width.
    GeometryReader { geometry in
      content
        .contentMargins(.horizontal, max(0, (geometry.size.width - 720) / 2), for: .scrollContent)
    }
    .navigationTitle(title)
  }
}

extension View {
  func keiraSettingsFormStyle() -> some View {
    formStyle(.grouped)
      // Grouped forms already inset the first section by 20 points.
      .contentMargins(.top, -8, for: .scrollContent)
      .textFieldStyle(.roundedBorder)
  }

  func settingsButton() -> some View {
    buttonStyle(.bordered)
      .controlSize(.regular)
      .fixedSize()
  }
}

/// Size just the segmented control to its contents so the form can align the
/// row with adjacent switches and menus even as the window grows.
struct SettingsSegments<Value: Hashable, Options: View>: View {
  let title: LocalizedStringKey
  @Binding var selection: Value
  @ViewBuilder let options: () -> Options

  var body: some View {
    LabeledContent(title) {
      Picker(title, selection: $selection, content: options)
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
    }
  }
}

/// Keep the header and its expanded controls as siblings in the grouped form.
/// Wrapping them in a stack would suppress native row insets and separators.
struct SettingsDisclosureRow: View {
  let title: LocalizedStringKey
  @Binding var isExpanded: Bool

  var body: some View {
    DisclosureRowButton(isExpanded: $isExpanded, trailingChevron: true) {
      Text(title)
      Spacer(minLength: 0)
    }
  }
}

struct SettingsActionRow: View {
  let title: LocalizedStringKey
  let button: LocalizedStringKey
  let accessibilityLabel: LocalizedStringKey
  let progress: LocalizedStringKey?
  let action: () -> Void

  init(_ title: LocalizedStringKey, _ button: LocalizedStringKey,
       _ accessibilityLabel: LocalizedStringKey, progress: LocalizedStringKey? = nil,
       action: @escaping () -> Void) {
    self.title = title
    self.button = button
    self.accessibilityLabel = accessibilityLabel
    self.progress = progress
    self.action = action
  }

  var body: some View {
    HStack(spacing: 0) {
      if let progress {
        Text(title)
        Spacer(minLength: 8)
        ProgressView().controlSize(.small).accessibilityHidden(true)
        Text(progress).foregroundStyle(.secondary).padding(.leading, 6)
      } else {
        // Keep the entire row clickable with one keyboard and VoiceOver target.
        Button(action: action) {
          Text(title)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .padding(.trailing, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityHidden(true)
        Button(button, action: action)
          .settingsButton()
          .accessibilityLabel(Text(accessibilityLabel))
          .accessibilityValue(Text(title))
      }
    }
    .frame(minHeight: 24)
  }
}
