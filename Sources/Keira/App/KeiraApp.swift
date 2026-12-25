#if KEIRA_SPARKLE
import Sparkle

@MainActor
enum ApplicationUpdates {
    static let controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )
}
#endif
import AppKit
import SwiftUI

private struct ToolbarSearchPresentationKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

struct SettingsCommands: FocusedValueKey {
    typealias Value = SettingsCommands
    let find: () -> Void
    let back: (() -> Void)?
    let forward: (() -> Void)?
}

struct LibraryCommands: FocusedValueKey {
    typealias Value = LibraryCommands
    let discovery: SteamWorkshopDiscoveryStore?
    let recommendations: Bool
    let dialogs: WallpaperActionDialogs
    let sidebar: Binding<Bool>
    let inspector: Binding<Bool>
    let compact: Binding<Bool>
    let canToggleCompact: Bool
    let collections: Binding<Bool>
    let navigate: (LibraryDestination) -> Void
    let openWorkshopItem: () -> Void
    let newCollection: () -> Void
    let browseCollections: () -> Void
    let moveWallpaper: (Int) -> Void
}

extension FocusedValues {
    var settingsCommands: SettingsCommands? {
        get { self[SettingsCommands.self] }
        set { self[SettingsCommands.self] = newValue }
    }

    var libraryCommands: LibraryCommands? {
        get { self[LibraryCommands.self] }
        set { self[LibraryCommands.self] = newValue }
    }

    var toolbarSearchIsPresented: Binding<Bool>? {
        get { self[ToolbarSearchPresentationKey.self] }
        set { self[ToolbarSearchPresentationKey.self] = newValue }
    }
}

@MainActor
final class KeiraAppDelegate: NSObject, NSApplicationDelegate {
    weak var wallpaperStore: WallpaperStore?

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == WallpaperSharing.fileExtension }
        guard !files.isEmpty, let store = wallpaperStore else { return }
        DispatchQueue.main.async {
            ApplicationPresentationController.shared.showLibrary()
            store.importWallpaperArchives(files)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        WallpaperSharing.endSessions()
        WebMediaIntegrationProvider.reset()
        wallpaperStore?.flushPropertyPersistence()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard let application = notification.object as? NSApplication else { return }
        let launchedAsLoginItem = NSAppleEventManager.shared()
            .currentAppleEvent?
            .attributeDescriptor(forKeyword: keyAELaunchedAsLogInItem) != nil
        let shouldPresentInitialWorkspace = ApplicationPresentationPolicy
            .shouldPresentInitialWorkspace(
                launchedAsLoginItem: launchedAsLoginItem,
                launchArguments: ProcessInfo.processInfo.arguments
            )
        ApplicationPresentationController.shared.applicationWillFinishLaunching(
            application,
            shouldPresentInitialWorkspace: shouldPresentInitialWorkspace
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let application = notification.object as? NSApplication {
            ApplicationAppearanceController.applicationDidFinishLaunching(application)
        }
        ApplicationPresentationController.shared.applicationDidFinishLaunching()
        #if KEIRA_SPARKLE
        _ = ApplicationUpdates.controller
        #endif
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        WallpaperEditorWindowController.shared.canCloseForTermination() ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        ApplicationPresentationController.shared.applicationShouldHandleReopen()
    }
}

@main
struct KeiraApp: App {
    @NSApplicationDelegateAdaptor(KeiraAppDelegate.self) private var appDelegate
    @State private var menuNavigation = MenuNavigation()
    @State private var store: WallpaperStore
    #if DEBUG
    @State private var companionHost: CompanionHostController
    #endif

    @MainActor
    init() {
        let store = WallpaperStore()
        store.settings.applyMenuBarLaunchDefaultIfNeeded()
        store.enableLaunchAtLoginByDefaultIfNeeded()
        ApplicationAppearanceController.prepareForLaunch(store.settings.appearance)
        ApplicationPresentationController.shared.configure(
            hidesDockIcon: store.settings.hidesDockIcon
        )
        _store = State(initialValue: store)
        // Release builds must never start the listener, even with a saved pairing preference.
        #if DEBUG
        _companionHost = State(initialValue: CompanionHostController(
            isEnabled: store.settings.allowsMobileCompanionHosting,
            projectRefresher: { @MainActor [weak store] in
                store?.refresh(showNotice: false)
            },
            projectProvider: { @MainActor [weak store] in
                guard let store else { return [] }
                // The companion listener starts with the app, while the
                // Workshop scan is intentionally asynchronous. Never publish
                // a cacheable empty manifest from that startup gap.
                while store.isRefreshing, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                return store.projects
            },
            mobileRenditionProvider: { @MainActor [weak store] project in
                guard let store else {
                    throw NativeCompanionCatalogError.filesystem(
                        "Keira closed before the mobile rendition could be rendered."
                    )
                }
                return try await store.renderMobileRendition(for: project)
            },
            mobilePreviewProvider: { @MainActor [weak store] project in
                guard let store else {
                    throw NativeCompanionCatalogError.filesystem(
                        "Keira closed before the mobile crop preview could be rendered."
                    )
                }
                return try await store.renderMobileCropPreview(for: project)
            }
        ))
        #endif
        appDelegate.wallpaperStore = store
        WallpaperAutomation.shared.start(store)
        GlobalHotkeyController.shared.configure(store: store)
        store.repairSystemIntegrationAfterLaunch()
    }

    var body: some Scene {
        libraryWindow
            .windowStyle(.titleBar)
            .windowToolbarStyle(.unified(showsTitle: true))

        MenuBarExtra {
            MenuBarView(store: store, navigation: menuNavigation)
        } label: {
            Image(nsImage: KeiraMenuBarIcon.image)
                .renderingMode(.template)
                .accessibilityLabel("Keira menu")
        }
        .menuBarExtraStyle(.window)

        settingsWindow
    }

    /// The scene owns the native Finder-style titlebar and toolbar content.
    /// A narrow compatibility bridge keeps the titlebar transparent so the
    /// modern sidebar material remains continuous through that band.
    private var libraryWindow: some Scene {
        Window("Keira Library", id: "library") {
            ContentView(store: store, menuNavigation: menuNavigation)
                .dropDestination(for: URL.self) { urls, _ in
                    guard !urls.isEmpty, urls.allSatisfy(WallpaperSharing.isArchive) else { return false }
                    store.importWallpaperArchives(urls)
                    return true
                }
                .modifier(LibraryTranslationIntegration(store: store))
                .background {
                    WorkspaceWindowReporter(workspace: .library)
                        .frame(width: 0, height: 0)
                }
        }
        .defaultSize(width: 1240, height: 760)
        .windowResizability(.contentMinSize)
        .commands {
            // SwiftUI aggregates scene command sets into one application menu.
            // Register this exactly once; a second Settings registration
            // produces a duplicate top-level Wallpaper menu.
            KeiraWorkspaceCommands(store: store, navigation: menuNavigation)
        }
    }

    /// The SwiftUI Settings scene repeatedly disables zoom during layout.
    /// A single native Window keeps sizing and traffic lights under AppKit control.
    private var settingsWindow: some Scene {
        Window("Settings", id: "settings") {
            SettingsView(store: store, menuNavigation: menuNavigation)
                #if DEBUG
                .environment(companionHost)
                #endif
                .modifier(LibraryTranslationIntegration(store: store))
                .background {
                    WorkspaceWindowReporter(workspace: .settings)
                        .frame(width: 0, height: 0)
                }
        }
        .defaultSize(width: 736, height: 620)
        .windowResizability(.contentMinSize)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: true))
    }
}

private struct KeiraWorkspaceCommands: Commands {
    let store: WallpaperStore
    let navigation: MenuNavigation
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.settingsCommands) private var settings
    @FocusedValue(\.libraryCommands) private var focusedLibrary
    private var editor: EditorSession? { EditorCommandFocus.shared.session }
    private var library: LibraryCommands? { editor == nil ? focusedLibrary : nil }
    private var browsingLibrary: Bool { library != nil && library?.discovery == nil }
    private var selection: WallpaperProject? {
        browsingLibrary && store.selectedProjectIDs.count <= 1 ? store.selectedProject : nil
    }

    private func showSettings(_ category: SettingsCategory? = nil) {
        navigation.settings = category
        let presenter = ApplicationPresentationController.shared
        if !presenter.activateExistingWorkspace(.settings) {
            presenter.prepareToPresentWorkspace()
            openWindow(id: "settings")
        }
    }

    private func canMoveWallpaper(_ offset: Int) -> Bool {
        guard let library else { return false }
        if let discovery = library.discovery { return discovery.neighbor(offset) != nil }
        return offset < 0 ? store.canSelectPreviousVisibleProject : store.canSelectNextVisibleProject
    }

    @FocusedBinding(\.toolbarSearchIsPresented) private var toolbarSearchIsPresented

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { showSettings() }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .appInfo) {
            Button("About Keira") { showSettings(.about) }
        }
        #if KEIRA_SPARKLE
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                ApplicationUpdates.controller.checkForUpdates(nil)
            }
            Toggle("Automatically Check for Updates", isOn: Binding(
                get: { ApplicationUpdates.controller.updater.automaticallyChecksForUpdates },
                set: { ApplicationUpdates.controller.updater.automaticallyChecksForUpdates = $0 }
            ))
        }
        #endif
        CommandGroup(replacing: .newItem) {
            if let editor {
                EditorFileCommands(session: editor)
            } else {
                if let library, browsingLibrary {
                    Button("New Collection…", action: library.newCollection)
                        .keyboardShortcut("n", modifiers: [.command, .shift])
                        .disabled(!store.playlistsAreEditable)
                }
                Button("Open Wallpaper Editor") { WallpaperEditorWindowController.shared.show(store: store) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Divider()
                Button("Import Wallpapers…") { store.importWallpaperProjects() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("Add Library Folder…") { store.addLibraryFolder() }
                    .keyboardShortcut("o")
                if let project = selection {
                    Divider()
                    WallpaperFileActions(store: store, project: project)
                } else if browsingLibrary, store.selectedProjectIDs.count > 1 {
                    Divider()
                    WallpaperSelectionFileActions(store: store, projects: store.selectedProjects)
                } else if let library, library.discovery?.selectedItem != nil {
                    Divider()
                    Button("Open in Steam Workshop", action: library.openWorkshopItem)
                }
            }
        }
        CommandGroup(after: .textEditing) {
            if let settings {
                Button("Find in Settings", action: settings.find).keyboardShortcut("f")
            } else if let editor {
                EditorLayerActions(session: editor)
            } else if let library, !library.compact.wrappedValue {
                Button(library.discovery == nil ? "Search Library" : "Search Workshop") {
                    toolbarSearchIsPresented = true
                }
                .keyboardShortcut("f")
                .disabled(toolbarSearchIsPresented == nil)
            }
            if browsingLibrary, library?.compact.wrappedValue == false {
                Divider()
                Button("Select All Wallpapers") { store.changeLibrarySelection(.selectAll) }
                    .disabled(store.visibleProjects.isEmpty)
                Button("Deselect All Wallpapers") { store.changeLibrarySelection(.deselectAll) }
                    .disabled(store.selectedProjectIDs.isEmpty)
            }
        }
        CommandGroup(before: .toolbar) {
            if let editor, let packed = editor.packed {
                Button(packed.preview.paused ? "Play Preview" : "Pause Preview") {
                    packed.preview.togglePlayback()
                }.disabled(editor.busy || packed.preview.view == nil)
                Divider()
            } else if let editor, editor.web == nil {
                Button(editor.showsInspector ? "Hide Inspector" : "Show Inspector") {
                    editor.showsInspector.toggle()
                }.keyboardShortcut("i", modifiers: [.command, .option])
                Button(editor.showsTimeline ? "Hide Timeline" : "Show Timeline") {
                    editor.showsTimeline.toggle()
                }
                Divider()
                Button(editor.playing ? "Pause Preview" : "Play Preview") { editor.togglePlayback() }
                Toggle("Simulate Audio", isOn: Bindable(editor).simulateAudio)
                Divider()
            } else if let settings {
                Button("Back") { settings.back?() }
                    .keyboardShortcut("[")
                    .disabled(settings.back == nil)
                Button("Forward") { settings.forward?() }
                    .keyboardShortcut("]")
                    .disabled(settings.forward == nil)
                Divider()
            } else if let library {
                LibraryViewCommands(store: store, library: library)
            }
        }
        CommandMenu("Wallpaper") {
            if let library, browsingLibrary, store.selectedProjectIDs.count > 1 {
                WallpaperSelectionActions(store: store, projectIDs: store.selectedProjects.map(\.id),
                                          dialogs: library.dialogs, includesFiles: false)
            } else if browsingLibrary {
                Button("Apply as Wallpaper") { store.applySelectedWallpaper() }
                    .keyboardShortcut(.return)
                    .disabled(!store.selectedProjectCanApply)
                Button("Preview in New Window") {
                    if let selection { WallpaperPreview.show(selection, store: store) }
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(!store.selectedProjectCanApply)
                Button("Start Interactive Saver") {
                    if let selection { WallpaperPreview.show(selection, store: store, immersive: true) }
                }
                .disabled(!store.selectedProjectCanApply)
                if let selection, let library {
                    Divider()
                    WallpaperOrganizationActions(store: store, project: selection, dialogs: library.dialogs)
                    if store.selectedProjectCanApply { WallpaperAutomationMenu(store: store, project: selection) }
                }
            }
            if let library {
                if browsingLibrary { Divider() }
                Button("Previous Wallpaper") { library.moveWallpaper(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                    .disabled(!canMoveWallpaper(-1))
                Button("Next Wallpaper") { library.moveWallpaper(1) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                    .disabled(!canMoveWallpaper(1))
                Toggle("Apply on Single Click", isOn: Bindable(store.settings).appliesWallpaperOnSelection)
                Divider()
            }
            PlaybackMenuActions(store: store)
            PlaybackOverrideActions(store: store)
            if !store.playlists.isEmpty || store.activeRotationName != nil {
                Menu("Collections") {
                    if store.activeRotationName != nil {
                        Button("Next in Collection") { store.advanceActivePlaylist() }
                    }
                    PlaylistMenuActions(store: store)
                }
            }
            Divider()
            Button("Automation Settings…") { showSettings(.automation) }
            Button("Playback Settings…") { showSettings(.playback) }
            Button("Application Rules…") { showSettings(.applicationRules) }
        }
        CommandGroup(replacing: .help) {
            Button("Keira User Guide") { NSWorkspace.shared.open(KeiraBrand.helpURL) }
                .keyboardShortcut("?", modifiers: .command)
            Button("Keira Website") { NSWorkspace.shared.open(KeiraBrand.websiteURL) }
            Button("Contact Support") { NSWorkspace.shared.open(KeiraBrand.supportURL) }
            Divider()
            Button("Show Renderer Log in Finder") { store.revealSceneRuntimeLog() }
        }
    }
}

private struct LibraryViewCommands: View {
    let store: WallpaperStore
    let library: LibraryCommands

    var body: some View {
        Button("All Wallpapers") {
            library.navigate(.library)
            store.libraryFilter = .all
        }.keyboardShortcut("1")
        if store.settings.enablesWorkshopDiscovery {
            Button("Discover Wallpapers") { library.navigate(.discover) }.keyboardShortcut("2")
            Button("Discover Collections", action: library.browseCollections)
        }
        Button("Favorites") {
            library.navigate(.library)
            store.libraryFilter = .favorites
        }.keyboardShortcut("3")
        Button("Hidden Wallpapers") {
            library.navigate(.library)
            store.libraryFilter = .hidden
        }
        Divider()
        let compact = library.compact.wrappedValue
        if let discovery = library.discovery {
            Button("Back", action: discovery.goBack)
                .keyboardShortcut("[")
                .disabled(compact || !discovery.canGoBack)
            Button("Forward", action: discovery.goForward)
                .keyboardShortcut("]")
                .disabled(compact || !discovery.canGoForward)
            Divider()
        }
        let expandedTitle = library.discovery == nil ? "Show Full Library" : "Show Discover Grid"
        Button(compact ? expandedTitle : "Show Compact Browser") {
            library.compact.wrappedValue.toggle()
        }
        .keyboardShortcut("b", modifiers: [.command, .shift])
        .disabled(!library.canToggleCompact)
        Button(library.sidebar.wrappedValue ? "Hide Sidebar" : "Show Sidebar") {
            library.sidebar.wrappedValue.toggle()
        }
        .keyboardShortcut("s", modifiers: [.control, .command])
        .disabled(compact)
        Button(library.inspector.wrappedValue ? "Hide Inspector" : "Show Inspector") {
            library.inspector.wrappedValue.toggle()
        }
        .keyboardShortcut("i", modifiers: [.command, .option])
        .disabled(compact)
        if library.discovery == nil {
            Button(library.collections.wrappedValue ? "Hide Collections" : "Show Collections") {
                library.collections.wrappedValue.toggle()
            }.disabled(compact)
        }
        Divider()
        Menu("Sort By") {
            if let discovery = library.discovery {
                WorkshopSortMenuItems(store: discovery, recommendations: library.recommendations)
            } else {
                LibrarySortMenuItems(store: store)
            }
        }
        if let discovery = library.discovery {
            Button("Refresh Discover") { discovery.requestRefresh() }
                .keyboardShortcut("r")
                .disabled(discovery.isLoading || compact)
        } else {
            Button("Refresh Library") { store.refresh(showNotice: true) }
                .keyboardShortcut("r")
                .disabled(store.isRefreshing)
        }
        Divider()
    }
}

private struct EditorLayerActions: View {
    let session: EditorSession

    var body: some View {
        if session.web == nil {
            Group {
                if let packed = session.packed {
                    PackedAddLayerMenu(state: packed).disabled(packed.soloID != nil)
                } else {
                    EditorAddLayerMenu(session: session)
                }
                Button("Duplicate Layer") { session.performLayerCommand(.duplicate) }
                    .keyboardShortcut("d")
                    .disabled(!session.canDuplicateLayer)
                Button("Delete Layer", role: .destructive) { session.performLayerCommand(.delete) }
                    .disabled(!session.canDeleteLayer)
            }
            .disabled(session.busy || session.interactive)
        }
    }
}

private struct EditorFileCommands: View {
    @Bindable var session: EditorSession

    var body: some View {
        Group {
            EditorProjectActions(session: session)
            if let packed = session.packed {
                Button("Save Copy to Library") { packed.publish() }
                    .keyboardShortcut("s")
                    .disabled(packed.saved != nil && !packed.dirty)
            } else if let web = session.web {
                Button("Export Web Project…") { web.export() }.keyboardShortcut("s")
                Button("Run Preview") { web.run() }.keyboardShortcut("r")
            } else {
                Button("Save Draft") { _ = session.save() }.keyboardShortcut("s")
                Button(session.onExport == nil ? "Export…" : "Export & Add…") { session.export() }
                    .disabled(!session.canExport)
            }
        }.disabled(session.busy || session.showCode || session.showNewScene)
    }
}
