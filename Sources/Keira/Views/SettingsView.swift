import AppKit
import SwiftUI

struct SettingsView: View {
  @Bindable var store: WallpaperStore
  let menuNavigation: MenuNavigation

  @SceneStorage("settings.selectedCategory") private var selectedCategory =
    SettingsCategory.general.rawValue
  @SceneStorage("settings.sidebar.isPresented") private var isSidebarPresented = true
  @SceneStorage("settings.sidebar.width") private var storedSidebarWidth = 244.0
  @State private var settingsSearch = ""
  @State private var searchRequest = 0
  @State private var focusAfterReveal = false
  @State private var titlebarGeometryRelay = KeiraTitlebarGeometryRelay()
  @State private var sidebarVisibilityTransitionGeneration = 0
  @State private var isSidebarVisibilityTransitioning = false

  private var selection: Binding<SettingsCategory?> {
    Binding(
      get: { SettingsCategory(rawValue: selectedCategory) ?? .general },
      set: { if let category = $0 { selectedCategory = category.rawValue } }
    )
  }

  var body: some View {
    settingsContent
      .frame(minWidth: 720, idealWidth: 800, minHeight: 480, idealHeight: 560)
      .focusedSceneValue(\.settingsCommands, SettingsCommands(
        sidebar: Binding(get: { isSidebarPresented }, set: setSidebarPresented),
        find: findSettings
      ))
      .onChange(of: menuNavigation.settings, initial: true) { _, category in
        guard let category else { return }
        settingsSearch = ""
        selectedCategory = category.rawValue
        menuNavigation.settings = nil
      }
  }

  @ViewBuilder
  private var settingsContent: some View {
    if #available(macOS 26.0, *) {
      modernSettings
        .toolbar(removing: .title)
        .toolbar(removing: .sidebarToggle)
        .toolbar { settingsToolbar }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    } else {
      modernSettings
        .toolbar {
          ToolbarItem(placement: .navigation) { settingsSidebarTitlebarButton }
        }
    }
  }

  private var selectedSettingsCategory: SettingsCategory {
    selection.wrappedValue ?? .general
  }

  private var settingsSidebarWidth: CGFloat {
    LibraryShellMetrics.sidebarWidth(storedSidebarWidth)
  }

  @available(macOS 26.0, *)
  @ToolbarContentBuilder
  private var settingsToolbar: some ToolbarContent {
    // Keep the same 52-point unified titlebar geometry as the library. Visible
    // controls live in one AppKit accessory below so Settings does not create
    // a second SwiftUI toolbar row beneath the traffic lights.
    ToolbarItem(placement: .principal) {
      Color.clear
        .frame(width: 1, height: 1)
    }
    .sharedBackgroundVisibility(.hidden)
  }

  private var settingsSidebarTitlebarButton: some View {
    Button {
      setSidebarPresented(!isSidebarPresented)
    } label: {
      Label("Toggle Settings Navigation", systemImage: "sidebar.leading")
        .labelStyle(.iconOnly)
    }
    .keiraCircularToolbarButtonStyle(fallbackStyle: .automatic)
    .help("Show or hide settings navigation")
  }

  private var settingsTitlebarTitle: some View {
    Text(selectedSettingsCategory.title)
      .font(.headline)
      .lineLimit(1)
      .accessibilityAddTraits(.isHeader)
  }

  private var settingsTitlebarControls: some View {
    settingsTitlebarTitle
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
  }

  @ViewBuilder
  private var styledSettingsSidebar: some View {
    settingsSidebar
      .background {
        ZStack {
          // Keep one continuous Finder-style surface behind both the traffic
          // lights and the settings source list.
          KeiraSidebarMaterial()
            .ignoresSafeArea(.container, edges: .top)
          KeiraInspectorDividerOffsetInstaller(
            topInset: 0,
            blockedResizeWidth: 0,
            hidesDivider: true
          )
          .frame(width: 0, height: 0)
        }
      }
  }

  private var modernSettings: some View {
    KeiraNativeSplitView(
      isSidebarPresented: $isSidebarPresented,
      isInspectorPresented: nil,
      sidebarWidth: settingsSidebarWidth,
      minimumSidebarWidth: LibraryShellMetrics.minimumSidebarWidth,
      maximumSidebarWidth: LibraryShellMetrics.maximumSidebarWidth,
      minimumContentWidth: 520,
      inspectorWidth: nil,
      minimumInspectorWidth: nil,
      maximumInspectorWidth: nil,
      sidebarTopSafeAreaInset: LibraryShellMetrics.unifiedToolbarHeight,
      sidebar: AnyView(styledSettingsSidebar),
      content: AnyView(
        settingsDetail(for: selectedSettingsCategory)
          .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
      ),
      inspector: nil,
      onContentLeadingEdgeChange: { leadingEdge in
        titlebarGeometryRelay.updateContentLeadingEdge(leadingEdge)
      },
      onSidebarWidthChange: { width in
        guard !isSidebarVisibilityTransitioning else { return }
        storedSidebarWidth = Double(LibraryShellMetrics.sidebarWidth(Double(width)))
      },
      onSidebarTransitionCompleted: {
        completeSidebarVisibilityTransition()
      }
    )
    // Match the main library: the native split surface owns the titlebar band,
    // keeping its sidebar material and source-list spacing continuous to the
    // top of the window instead of reserving a second empty toolbar inset.
    .ignoresSafeArea(.container, edges: .top)
    .background {
      ZStack {
        LibraryWindowChromeReporter()
        if #available(macOS 26.0, *) {
          KeiraTitlebarControlsInstaller(
            showsSidebarButton: true,
            leadingControls: AnyView(settingsSidebarTitlebarButton),
            contentLeadingEdge: titlebarGeometryRelay.contentLeadingEdge
              ?? (isSidebarPresented ? settingsSidebarWidth : 0),
            trailingWidth: LibraryShellMetrics.minimumModernTitlebarContentWidth,
            leadingControlsRevision: "settings-sidebar-button",
            controlsRevision: selectedSettingsCategory.rawValue,
            geometryRelay: titlebarGeometryRelay,
            trailingControls: settingsTitlebarControls,
            onToggleSidebar: {
              setSidebarPresented(!isSidebarPresented)
            }
          )
        }
      }
      .frame(width: 0, height: 0)
    }
  }

  private func setSidebarPresented(_ isPresented: Bool) {
    guard isSidebarPresented != isPresented else { return }

    guard !isSidebarVisibilityTransitioning else { return }
    let transitionGeneration = sidebarVisibilityTransitionGeneration + 1

    var preparation = Transaction(animation: nil)
    preparation.disablesAnimations = true
    withTransaction(preparation) {
      sidebarVisibilityTransitionGeneration = transitionGeneration
      isSidebarVisibilityTransitioning = true
      isSidebarPresented = isPresented
    }
  }

  private func findSettings() {
    if isSidebarVisibilityTransitioning || !isSidebarPresented {
      focusAfterReveal = true
      setSidebarPresented(true)
    } else {
      searchRequest &+= 1
    }
  }

  private func completeSidebarVisibilityTransition() {
    var transaction = Transaction(animation: nil)
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      isSidebarVisibilityTransitioning = false
    }
    if focusAfterReveal {
      if isSidebarPresented {
        focusAfterReveal = false
        searchRequest &+= 1
      } else {
        setSidebarPresented(true)
      }
    }
  }

  private var settingsSidebar: some View {
    VStack(spacing: 0) {
      SettingsSearchField(settingsSearch: $settingsSearch, focusRequest: searchRequest) {
        selectedCategory = $0.rawValue
      }

      let matches = SettingsCategory.matches(settingsSearch)
      List(selection: selection) {
        ForEach(SettingsCategory.groups, id: \.title) { group in
          let rows = group.pages.filter(matches.contains)
          if !rows.isEmpty {
            Section(group.title) {
              ForEach(rows) { category in
                Label(category.title, systemImage: category.systemImage)
                  .lineLimit(1)
                  .tag(category)
                  .sidebarSelection(selection.wrappedValue == category)
                  .help(category.title)
              }
            }
          }
        }
      }
      .listStyle(.sidebar)
      .keiraTopScrollEdgeEffect(isEnabled: true)
      .scrollContentBackground(.hidden)
      .overlay {
        if matches.isEmpty { Text("No matching settings").foregroundStyle(.secondary) }
      }
    }
    .controlSize(.regular)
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

// Keep focus inside the sidebar's own hosting controller.
private struct SettingsSearchField: View {
  @Binding var settingsSearch: String
  let focusRequest: Int
  let select: (SettingsCategory) -> Void
  @FocusState private var focused: Bool

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
      TextField("Search Settings", text: $settingsSearch)
        .textFieldStyle(.plain)
        .focused($focused)
        .onChange(of: focusRequest) { focused = true }
        .onExitCommand {
          if settingsSearch.isEmpty { focused = false } else { settingsSearch = "" }
        }
        .onSubmit {
          if let first = SettingsCategory.matches(settingsSearch).first {
            select(first)
          }
        }
      if !settingsSearch.isEmpty {
        Button("Clear Search", systemImage: "xmark.circle.fill") { settingsSearch = ""; focused = true }
          .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
          .controlHoverHighlight(in: Circle().inset(by: -3))
      }
    }
    .padding(.horizontal, 9)
    .frame(height: 28)
    .background(.quaternary, in: Capsule())
    .overlay {
      if focused {
        Capsule().strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
          .allowsHitTesting(false)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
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
    content
      .navigationTitle(title)
  }
}

/// Uses one compact, top-aligned desktop form treatment across Settings. The
/// system grouped style preserves readable labels and bounded control rows at
/// every resizable window width.
private struct KeiraSettingsFormStyleModifier: ViewModifier {
  func body(content: Content) -> some View {
    content
      .formStyle(.grouped)
      .controlSize(.regular)
      .toggleStyle(.switch)
      .pickerStyle(.menu)
      .textFieldStyle(.roundedBorder)
  }
}

extension View {
  func keiraSettingsFormStyle() -> some View {
    modifier(KeiraSettingsFormStyleModifier())
  }

  func settingsButton() -> some View {
    buttonStyle(.bordered)
      .buttonBorderShape(.roundedRectangle(radius: 6))
      .controlSize(.regular)
      .fixedSize()
      .controlHoverHighlight(in: .rect(cornerRadius: 6))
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
    Button(action: action) {
      HStack(spacing: 8) {
        Text(title)
          .multilineTextAlignment(.leading)
        Spacer(minLength: 4)
        if let progress {
          ProgressView().controlSize(.small)
          Text(progress).foregroundStyle(.secondary)
        } else {
          Text(button).foregroundStyle(.tint).fixedSize()
        }
      }
      .frame(maxWidth: .infinity, minHeight: 22)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .controlHoverHighlight(in: .rect(cornerRadius: 6).inset(by: -4))
    .disabled(progress != nil)
    .accessibilityLabel(Text(accessibilityLabel))
    .accessibilityValue(Text(progress ?? title))
  }
}
