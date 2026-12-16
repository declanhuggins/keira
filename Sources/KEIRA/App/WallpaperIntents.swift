import AppIntents
import Foundation

enum WallpaperIntentError: LocalizedError {
    case unavailable, stopped, noPlaylist
    var errorDescription: String? {
        switch self {
        case .unavailable: "Open Keira and choose an available wallpaper in your library."
        case .stopped: "Apply a wallpaper before changing playback."
        case .noPlaylist: "Start a collection in Keira first."
        }
    }
}

struct MacWallpaperEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Keira Wallpaper"
    static let defaultQuery = MacWallpaperQuery()
    let id: String
    let title: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

struct MacWallpaperQuery: EntityStringQuery {
    @MainActor private func matches(_ ids: Set<String>? = nil, search: String = "") async -> [MacWallpaperEntity] {
        guard let store = WallpaperAutomation.shared.store else { return [] }
        if store.isRefreshing { await store.refreshAndWait() }
        return store.projects.lazy.filter { project in
            (ids?.contains(project.id) ?? true) && (search.isEmpty || project.title.localizedStandardContains(search))
                && store.allowsAutomation(project)
        }.prefix(ids?.count ?? 100).map { MacWallpaperEntity(id: $0.id, title: $0.title) }
    }

    func entities(for identifiers: [String]) async throws -> [MacWallpaperEntity] { await matches(Set(identifiers)) }
    func entities(matching string: String) async throws -> [MacWallpaperEntity] { await matches(search: string) }
    func suggestedEntities() async throws -> [MacWallpaperEntity] { await matches() }
}

struct SetMacWallpaperIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Keira Wallpaper"
    static let description = IntentDescription("Apply a wallpaper from your local Mac library.")
    @Parameter(title: "Wallpaper") var wallpaper: MacWallpaperEntity
    static var parameterSummary: some ParameterSummary { Summary("Set \(\.$wallpaper)") }

    @MainActor func perform() async throws -> some IntentResult {
        guard let store = WallpaperAutomation.shared.store,
              let project = store.project(withID: wallpaper.id), store.allowsAutomation(project)
        else { throw WallpaperIntentError.unavailable }
        store.applyManually(project: project, remember: true)
        return .result()
    }
}

struct ToggleMacWallpaperIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause or Resume Keira"
    @MainActor func perform() async throws -> some IntentResult {
        guard let store = WallpaperAutomation.shared.store, store.appliedProjectID != nil
        else { throw WallpaperIntentError.stopped }
        store.toggleManualPause()
        return .result()
    }
}

struct NextMacWallpaperIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Keira Wallpaper"
    @MainActor func perform() async throws -> some IntentResult {
        guard let store = WallpaperAutomation.shared.store, store.activeRotationName != nil
        else { throw WallpaperIntentError.noPlaylist }
        store.advanceActivePlaylist()
        return .result()
    }
}

struct MacWallpaperFocus: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Choose a Keira Wallpaper"
    static let description = IntentDescription("Display a wallpaper for the duration of this Focus.")
    @Parameter(title: "Wallpaper") var wallpaper: MacWallpaperEntity?
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(wallpaper?.title ?? "Default wallpaper")")
    }
    @MainActor func perform() async throws -> some IntentResult {
        WallpaperAutomation.shared.focus(wallpaper?.id)
        return .result()
    }
}

struct MacWallpaperShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ToggleMacWallpaperIntent(), phrases: [
            "Toggle \(.applicationName) playback", "Pause or resume \(.applicationName)"
        ], shortTitle: "Pause or Resume", systemImageName: "playpause")
        AppShortcut(intent: NextMacWallpaperIntent(), phrases: [
            "Next wallpaper in \(.applicationName)"
        ], shortTitle: "Next Wallpaper", systemImageName: "forward.end")
        AppShortcut(intent: SetMacWallpaperIntent(), phrases: [
            "Set a wallpaper in \(.applicationName)"
        ], shortTitle: "Set Wallpaper", systemImageName: "photo")
    }
}
