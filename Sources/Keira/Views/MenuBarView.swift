import AppKit
import SwiftUI

/// Requests survive scene creation, including a quiet menu-bar-only launch.
@MainActor @Observable
final class MenuNavigation {
    enum LibraryPage { case compact, playlists, discover, favorites }
    var library: LibraryPage?
    var settings: SettingsCategory?
    fileprivate let panel = MenuPanelReference()
}

enum MenuTitle {
    static func compact(_ title: String) -> String {
        let line = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if line.isEmpty { return "Untitled" }
        return line.count <= 30 ? line : String(line.prefix(29)) + "…"
    }
}

/// A system pause will end on its own. A user pause persists until explicitly released.
enum MenuPlaybackControl: Equatable {
    case idle, stopped, starting, playing, automatic, manual

    init(hasWallpaper: Bool, loading: Bool, manuallyPaused: Bool, action: PlaybackPolicyAction) {
        if loading { self = .starting }
        else if !hasWallpaper { self = .idle }
        else if manuallyPaused { self = .manual }
        else if action == .pause || action == .stopAndRelease { self = .automatic }
        else { self = .playing }
    }

    var title: String {
        switch self {
        case .idle, .stopped: "Play"
        case .playing: "Pause"
        case .starting: "Starting…"
        case .automatic, .manual: "Resume"
        }
    }

    var symbol: String {
        switch self {
        case .automatic, .manual, .stopped, .idle: "play.fill"
        case .starting: "hourglass"
        default: "pause.fill"
        }
    }

    func status(action: PlaybackPolicyAction, reason: PlaybackPolicyReason, forced: Bool) -> String {
        switch self {
        case .idle: return "No live wallpaper"
        case .stopped: return "Stopped"
        case .starting: return "Starting…"
        case .manual: return "Paused"
        case .playing where forced: return "Playing until the rule ends"
        case .playing where action != .mute: return "Playing"
        case .automatic, .playing: break
        }

        let state = action == .mute ? "Muted" : "Paused"
        switch reason {
        case .visibleApplication: return state + " for another app"
        case .fullscreenApplication: return state + " for a full-screen app"
        case .applicationAudio: return state + " for other audio"
        case .batteryPower: return state + " on battery"
        case .lowBattery: return state + " for low battery"
        case .lowPowerMode: return state + " in Low Power Mode"
        case .applicationRule: return state + " by an app rule"
        case .systemSleep: return state + " during sleep"
        case .displaySleep: return state + " while the display sleeps"
        case .inactiveUserSession: return state + " while away"
        case .manualPause, .normalPlayback: return state
        }
    }

    var canToggle: Bool { self != .idle && self != .starting && self != .automatic }

    func primaryAction(canForcePlay: Bool) -> MenuPlaybackAction {
        if self == .automatic && canForcePlay { return .forcePlay }
        return .control(self)
    }
}

enum MenuPlaybackAction: Equatable {
    case control(MenuPlaybackControl)
    case forcePlay

    var isEnabled: Bool {
        switch self {
        case .forcePlay: true
        case .control(let control): control.canToggle
        }
    }

    var title: String {
        switch self {
        case .control(let control): control.title
        case .forcePlay: "Resume"
        }
    }

    var symbol: String {
        switch self {
        case .control(let control): control.symbol
        case .forcePlay: "play.fill"
        }
    }
}

extension WallpaperStore {
    var menuControl: MenuPlaybackControl {
        if appliedProjectID == nil, !applyLifecycle.isLoading, stoppedProject != nil { return .stopped }
        return MenuPlaybackControl(hasWallpaper: appliedProjectID != nil, loading: applyLifecycle.isLoading,
                            manuallyPaused: playbackDecision.reason == .manualPause, action: playbackDecision.action)
    }

    var primaryPlaybackAction: MenuPlaybackAction {
        menuControl.primaryAction(canForcePlay: playbackDecision.canForcePlay)
    }

    func performMenuPlaybackAction() {
        switch primaryPlaybackAction {
        case .control(.stopped):
            if let stoppedProject { applyManually(project: stoppedProject, remember: true) }
        case .forcePlay:
            setForcePlay(true)
        case .control(.manual):
            // Releasing a manual pause can reveal an automatic pause underneath.
            toggleManualPause()
            if primaryPlaybackAction == .forcePlay { setForcePlay(true) }
        case .control(.playing):
            toggleManualPause()
        case .control(.idle), .control(.starting), .control(.automatic): break
        }
    }

    var canStopPlayback: Bool {
        appliedProjectID != nil || applyLifecycle.isLoading || activeRotationName != nil
    }
}

// Scope the chrome to panel controls. Commands inside each native menu
// should retain their system labels, spacing and keyboard highlighting.
enum PanelControlKind {
    case playback, playlist, open, utility, footerIcon
}

private struct PanelIcon: LabelStyle {
    let size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Label {
            configuration.title
        } icon: {
            configuration.icon.frame(width: size, height: size)
        }
        .labelStyle(.iconOnly)
        .contentShape(Rectangle())
    }
}

extension Menu {
    /// Keep the disclosure arrow and the symbol in one pull-down target.
    @MainActor func panelActionMenu() -> some View {
        self.menuStyle(.button)
            .buttonStyle(PanelMenuButtonStyle())
            .menuIndicator(.hidden)
            .labelStyle(PanelIcon(size: 18))
    }
}

private struct PanelMenuButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        // SwiftUI omits the automatic menu indicator with a custom button style.
        HStack(spacing: 5) {
            configuration.label.imageScale(.large)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .accessibilityHidden(true)
        }
        .frame(width: 48, height: 32)
        .contentShape(Rectangle())
        .background(.primary.opacity(configuration.isPressed ? 0.10 : 0), in: .rect(cornerRadius: 7))
        .controlHoverHighlight(in: .rect(cornerRadius: 7))
        .opacity(isEnabled ? 1 : 0.45)
    }
}

struct PanelSpeakerIcon: View {
    let muted: Bool
    @ScaledMetric(relativeTo: .body) private var symbolSize: CGFloat = 13

    var body: some View {
        // The speaker bodies are 2.5 points apart at 13 pt. Scale the font
        // first so ScaledMetric doesn't round the half-shift to a whole pixel.
        let adjustment = symbolSize * (1.25 / 13)
        Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            .font(.system(size: symbolSize))
            .contentTransition(.identity)
            .offset(x: muted ? -adjustment : adjustment)
            .transaction { $0.animation = nil }
    }
}

extension View {
    @ViewBuilder
    func panelControl(_ kind: PanelControlKind) -> some View {
        switch kind {
        case .playback:
            self.buttonStyle(.bordered).buttonBorderShape(.capsule)
                .controlSize(.large).lineLimit(1)
                .controlHoverHighlight(in: Capsule())
                .frame(height: 32)
        case .open:
            self.lineLimit(1).buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: 6))
                .controlSize(.regular).fixedSize()
                .controlHoverHighlight(in: .rect(cornerRadius: 6))
                .frame(height: 32)
        case .utility, .footerIcon:
            self.labelStyle(PanelIcon(size: 32))
                .imageScale(kind == .footerIcon ? .large : .medium)
                .buttonStyle(.plain)
                .controlHoverHighlight(in: Circle())
        case .playlist:
            self.buttonStyle(.borderless).menuIndicator(.visible)
                .lineLimit(1)
                .controlHoverHighlight(in: .rect(cornerRadius: 6).inset(by: -3))
        }
    }
}

struct MenuRotationControls: View {
    let store: WallpaperStore
    let collection: WallpaperPlaylist?
    let hasChoices: Bool

    var body: some View {
        let name = collection?.name ?? "Favorites"
        let playing = collection.map { store.activePlaylistID == $0.id } ?? (store.rotatingFavoriteID != nil)
        let active = store.activeRotationName
        HStack(spacing: 4) {
            Button("Play \(name)", systemImage: "play.fill") {
                if let collection { store.startPlaylist(collection.id) }
                else { store.startFavoritesRotation() }
            }
            .panelControl(.utility).help("Start rotating \(name)")
            .disabled(playing || !hasChoices || store.applyLifecycle.isLoading)
            Button("Next Wallpaper", systemImage: "forward.end.fill") { store.advanceActivePlaylist() }
                .panelControl(.utility).help(active.map { "Next in \($0)" } ?? "Next wallpaper")
                .disabled(active == nil || store.applyLifecycle.isLoading)
            Button("Stop Rotation", systemImage: "stop.circle") { store.stopPlaylist() }
                .panelControl(.utility).help(active.map { "Stop rotating \($0)" } ?? "Stop rotation")
                .disabled(active == nil)
        }
        .fixedSize()
    }
}

struct MenuBarView: View {
    let store: WallpaperStore
    let navigation: MenuNavigation
    @State private var browsingID: UUID?
    @State private var hoveredID: String?
    @Environment(\.openWindow) private var openWindow
    private var panel: MenuPanelReference { navigation.panel }

    private var current: WallpaperProject? {
        let id = store.applyLifecycle.isLoading ? store.applyLifecycle.projectID : store.appliedProjectID
        if let id { return store.project(withID: id) }
        return store.stoppedProject
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            nowPlaying
            transport
            if let notice = store.notice, notice.style == .error || notice.style == .warning {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text(notice.message).font(.callout).lineLimit(3).help(notice.message)
                    Spacer(minLength: 0)
                    Button("Dismiss", systemImage: "xmark") { store.dismissNotice() }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                        .controlHoverHighlight(in: Circle().inset(by: -4))
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                let choices = store.menuWallpapers(in: browsedCollection)
                playlistRow(hasChoices: !choices.isEmpty)
                collectionStrip(choices)
            }
            .onAppear { browsingID = store.activePlaylistID }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 356)
        .fixedSize(horizontal: false, vertical: true)
        .background(MenuPanelAnchor(reference: panel).frame(width: 0, height: 0))
    }

    private var nowPlaying: some View {
        HStack(alignment: .center, spacing: 12) {
            if let project = current {
                thumbnail(project, side: 76)
            } else {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.title).foregroundStyle(.secondary)
                    .frame(width: 76, height: 76)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            }
            VStack(alignment: .leading, spacing: 4) {
                WallpaperText(current?.title ?? (store.canStopPlayback ? "Live Wallpaper" : "Keira"), allowsTranslation: current?.translatesTitle == true)
                    .font(.headline).lineLimit(2).help(current?.title ?? "Keira")
                MenuPlaybackStatus(store: store)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let project = current {
                FavoriteButton(isFavorite: store.isFavorite(project), placement: .menuBar,
                               projectTitle: project.title) { store.toggleFavorite(project) }
            }
        }
    }

    private var transport: some View {
        HStack(spacing: 8) {
            MenuPauseButton(store: store)
            MenuAudioButton(store: store)
            Menu("More") {
                PlaybackRuleCommands(store: store, showSettings: { showSettings($0) })
                if !store.displayProfiles.isEmpty {
                    Menu("Display Profiles", systemImage: "display.2") {
                        ForEach(store.displayProfiles) { profile in
                            Button(MenuTitle.compact(profile.name)) { _ = store.loadDisplayProfile(id: profile.id) }
                        }
                    }
                }
                if let project = current, store.appliedProjectID != nil {
                    Divider()
                    addToCollection(project)
                    Button("Show in Finder", systemImage: "folder") {
                        panel.dismiss()
                        store.reveal(project)
                    }
                }
                Divider()
                Button("Stop Live Wallpaper", systemImage: "stop.fill") { store.clearWallpaper() }
                    .disabled(!store.canStopPlayback)
                    .help("Stop the wallpaper and collection rotation")
                    .accessibilityHint("Also stops collection rotation")
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .fixedSize()
            .frame(height: 32)
            .accessibilityHint("Wallpaper actions and playback rules")
            .help("More wallpaper actions and playback rules")
        }
        .controlSize(.regular)
    }

    private var browsedCollection: WallpaperPlaylist? {
        browsingID.flatMap(store.playlist(withID:))
    }

    private func playlistRow(hasChoices: Bool) -> some View {
        HStack(spacing: 4) {
            Menu {
                Button("Favorites", systemImage: browsedCollection == nil ? "checkmark" : "heart") { browsingID = nil }
                if !store.playlists.isEmpty { Divider() }
                ForEach(store.playlists) { playlist in
                    Button(MenuTitle.compact(playlist.name),
                           systemImage: browsingID == playlist.id ? "checkmark" : playlist.icon.rawValue) {
                        browsingID = playlist.id
                    }
                }
                Divider()
                Button("Manage Collections", systemImage: "macwindow") { showLibrary(.playlists) }
            } label: {
                Label(browsedCollection.map { MenuTitle.compact($0.name) } ?? "Favorites",
                      systemImage: browsedCollection?.icon.rawValue ?? "heart")
                    .lineLimit(1)
            }
            .menuStyle(.button)
            .panelControl(.playlist)
            .help("Browse favorites and collections")
            Spacer(minLength: 0)
            MenuRotationControls(store: store, collection: browsedCollection, hasChoices: hasChoices)
            Button("Show All") {
                if let collection = browsedCollection { store.selectLibraryPlaylist(collection.id) }
                showLibrary(browsedCollection == nil ? .favorites : .playlists)
            }
            .buttonStyle(.borderless).font(.callout).fixedSize()
            .controlHoverHighlight(in: .rect(cornerRadius: 6).inset(by: -3))
        }
    }

    @ViewBuilder private func collectionStrip(_ choices: [WallpaperProject]) -> some View {
        let currentID = current?.id
        if choices.isEmpty {
            Text(browsedCollection == nil ? "No favorites yet" : "No available wallpapers")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).frame(height: 64)
        } else {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(choices) { project in
                        let selected = currentID == project.id
                        let shape = RoundedRectangle(cornerRadius: 10)
                        Button {
                            store.applyManually(project: project, remember: true)
                        } label: {
                            Color.clear
                                .frame(width: 64, height: 64)
                                .overlay { thumbnail(project, side: 64) }
                                .overlay {
                                    if selected {
                                        shape.strokeBorder(Color.accentColor, lineWidth: 3)
                                    } else if hoveredID == project.id {
                                        shape.fill(.black.opacity(0.32))
                                        Image(systemName: "play.fill").foregroundStyle(.white)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(store.applyLifecycle.isLoading)
                        .onHover { inside in
                            if inside { hoveredID = project.id }
                            else if hoveredID == project.id { hoveredID = nil }
                        }
                        .accessibilityLabel("Apply \(project.title)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help("Apply \(project.title)")
                        .contextMenu {
                            Button("Apply as Wallpaper", systemImage: "desktopcomputer") {
                                store.applyManually(project: project, remember: true)
                            }.disabled(store.applyLifecycle.isLoading)
                            Button(store.isFavorite(project) ? "Remove from Favorites" : "Add to Favorites",
                                   systemImage: store.isFavorite(project) ? "heart.slash" : "heart") {
                                store.toggleFavorite(project)
                            }
                            addToCollection(project)
                            Divider()
                            Button("Show in Finder", systemImage: "folder") {
                                panel.dismiss()
                                store.reveal(project)
                            }
                        }
                    }
                }
            }
            .frame(height: 64)
            .scrollIndicators(.hidden)
            .id(browsedCollection?.id)
        }
    }

    @ViewBuilder private func addToCollection(_ project: WallpaperProject) -> some View {
        if !store.playlists.isEmpty {
            Menu("Add to Collection", systemImage: "text.badge.plus") {
                ForEach(store.playlists) { playlist in
                    Button(MenuTitle.compact(playlist.name)) {
                        store.addProjectIDs([project.id], to: playlist.id)
                    }
                    .disabled(playlist.items.contains { $0.wallpaperID == project.id })
                }
            }
            .disabled(!store.playlistsAreEditable)
        }
    }

    private func thumbnail(_ project: WallpaperProject, side: CGFloat) -> some View {
        ProjectPreview(project: project, contentRevision: store.libraryContentGeneration, playsAnimatedPreview: false)
            .id(project.id)
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Button("Open Keira") { showLibrary() }
                .panelControl(.open)
                .help("Show the Keira library window")
            Spacer(minLength: 4)
            libraryMenu
            Button("Settings…", systemImage: "gearshape") { showSettings() }
                .panelControl(.footerIcon)
                .help("Open Settings")
            Divider().frame(height: 18)
            Button("Quit Keira", systemImage: "power") { NSApplication.shared.terminate(nil) }
                .panelControl(.footerIcon).help("Quit Keira")
        }
    }

    private var libraryMenu: some View {
        Menu("Library", systemImage: "square.grid.2x2") {
            Button("Compact Browser", systemImage: "chevron.right.2") { showLibrary(.compact) }
            if store.settings.enablesWorkshopDiscovery {
                Button("Discover Wallpapers", systemImage: "safari") { showLibrary(.discover) }
            }
            Divider()
            Button(store.isRefreshing ? "Refreshing…" : "Refresh Library", systemImage: "arrow.clockwise") {
                store.refresh(showNotice: true)
            }
            .disabled(store.isRefreshing)
            Button("Import Wallpapers…", systemImage: "square.and.arrow.down") {
                showLibrary()
                DispatchQueue.main.async { store.importWallpaperProjects() }
            }
            Button("Add Library Folder…", systemImage: "folder.badge.plus") {
                showLibrary()
                DispatchQueue.main.async { store.addLibraryFolder() }
            }
        }
        .panelActionMenu()
        .help("Library actions")
    }

    private func showLibrary(_ page: MenuNavigation.LibraryPage? = nil) {
        panel.dismiss()
        navigation.library = page
        let presenter = ApplicationPresentationController.shared
        if !presenter.activateExistingWorkspace(.library) {
            presenter.prepareToPresentWorkspace()
            openWindow(id: "library")
        }
    }

    private func showSettings(_ category: SettingsCategory? = nil) {
        panel.dismiss()
        navigation.settings = category
        let presenter = ApplicationPresentationController.shared
        if !presenter.activateExistingWorkspace(.settings) {
            presenter.prepareToPresentWorkspace()
            openWindow(id: "settings")
        }
    }
}

// A MenuBarExtra window stays open for playback actions. Dismiss only its
// own window when routing to another workspace, even if a submenu has focus.
@MainActor private final class MenuPanelReference {
    weak var window: NSWindow?
    func dismiss() { window?.orderOut(nil) }
}

private struct MenuPanelAnchor: NSViewRepresentable {
    let reference: MenuPanelReference

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.reference = reference
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) {
        view.reference = reference
        reference.window = view.window
    }

    final class Anchor: NSView {
        weak var reference: MenuPanelReference?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reference?.window = window
        }
    }
}

// Observe policy changes in the commands, independently of the menu trigger.
private struct PlaybackRuleCommands: View {
    let store: WallpaperStore
    let showSettings: (SettingsCategory) -> Void

    var body: some View {
        Section("Playback Rules") {
            PlaybackOverrideActions(store: store)
            Button("Playback Settings…") { showSettings(.playback) }
            Button("Application Rules…") { showSettings(.applicationRules) }
        }
    }
}

struct PlaybackOverrideActions: View {
    let store: WallpaperStore

    var body: some View {
        if store.playbackDecision.isForced {
            Button("Use Playback Rules") { store.setForcePlay(false) }
        } else if store.appliedProjectID != nil {
            if store.menuControl == .automatic {
                Button("Keep Paused") { store.toggleManualPause() }
            } else if store.playbackDecision.action == .mute && store.playbackDecision.canForcePlay {
                Button("Ignore Audio Rule") { store.setForcePlay(true) }
            }
        }
    }
}

private struct MenuPlaybackStatus: View {
    let store: WallpaperStore

    var body: some View {
        Text(status)
            .font(.callout).foregroundStyle(.secondary)
            .lineLimit(2).help(status)
    }

    private var status: String {
        let decision = store.playbackDecision
        return store.menuControl.status(action: decision.action, reason: decision.reason, forced: decision.isForced)
    }
}

private struct MenuAudioButton: View {
    let store: WallpaperStore

    var body: some View {
        let binding = store.menuMuteBinding
        let decision = store.playbackDecision
        let mutedByRule = store.appliedProjectID != nil && decision.action == .mute
        let muted = binding.wrappedValue || mutedByRule
        let title = muted ? "Unmute" : "Mute"
        let help = mutedByRule ? "Unmute until the current rule ends" : title + " wallpaper audio"
        Button {
            if mutedByRule { store.setForcePlay(true) }
            binding.wrappedValue = !muted
        } label: {
            Label {
                Text(title)
            } icon: {
                PanelSpeakerIcon(muted: muted)
            }
            .frame(maxWidth: .infinity)
        }
        .panelControl(.playback)
        .disabled(store.appliedProjectID == nil || (mutedByRule && !decision.canForcePlay))
        .accessibilityLabel(title + " wallpaper audio")
        .accessibilityHint(mutedByRule ? "Temporarily ignores the current playback rule" : "")
        .help(help)
    }
}

private struct MenuPauseButton: View {
    let store: WallpaperStore

    var body: some View {
        let action = store.primaryPlaybackAction
        let help = action == .forcePlay ? "Resume until the current rule ends" : action.title
        Button { store.performMenuPlaybackAction() } label: {
            Label(action.title, systemImage: action.symbol)
                .frame(maxWidth: .infinity)
        }
        .panelControl(.playback)
        .disabled(!action.isEnabled)
        .help(help)
        .accessibilityHint(action == .forcePlay ? "Temporarily ignores the current playback rule" : "")
    }
}

struct PlaybackMenuActions: View {
    let store: WallpaperStore

    var body: some View {
        let action = store.primaryPlaybackAction
        Button(action.title, systemImage: action.symbol) {
            store.performMenuPlaybackAction()
        }
        .keyboardShortcut("p", modifiers: [.command, .option])
        .disabled(!action.isEnabled)
        Toggle("Mute Wallpaper Audio", systemImage: "speaker.slash", isOn: store.menuMuteBinding)
            .disabled(store.appliedProjectID == nil)
        Button("Stop Live Wallpaper", systemImage: "stop.fill") {
            store.clearWallpaper()
        }
        .keyboardShortcut(".", modifiers: [.command, .option])
        .disabled(!store.canStopPlayback)
    }
}

extension WallpaperStore {
    var menuMuteBinding: Binding<Bool> {
        appliedProjectID == nil ? .constant(false) : wallpaperMuteBinding
    }

    var wallpaperMuteBinding: Binding<Bool> {
        guard let id = appliedProjectID, let project = project(withID: id),
              presentationValues[id]?.muteOverride != nil else { return defaultMuteBinding }
        return Binding(get: { self.presentation(for: project).muteOverride ?? self.settings.muteAudio },
                       set: { muted in
            var value = self.presentation(for: project)
            value.muteOverride = muted
            self.setPresentation(value, for: project)
        })
    }

    var defaultMuteBinding: Binding<Bool> {
        Binding(get: { self.settings.muteAudio }, set: { muted in
            guard self.settings.muteAudio != muted else { return }
            self.settings.muteAudio = muted
            self.muteSettingDidChange()
        })
    }
}

struct PlaylistMenuActions: View {
    let store: WallpaperStore

    var body: some View {
        if store.activeRotationName != nil {
            Button("Stop Rotation", systemImage: "stop.circle") { store.stopPlaylist() }
        }
        if !store.playlists.isEmpty {
            Section("Play Collection") {
                ForEach(store.playlists) { playlist in
                    Button(MenuTitle.compact(playlist.name),
                           systemImage: store.activePlaylistID == playlist.id ? "checkmark" : "play") {
                        store.startPlaylist(playlist.id)
                    }
                    .disabled(playlist.items.isEmpty || store.activePlaylistID == playlist.id)
                }
            }
        }
    }
}
