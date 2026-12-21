import AppIntents
import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class AppIntentRouter {
    static let shared = AppIntentRouter()
    var pendingWorkshopInput: String?
    var pendingExportProjectID: String?

    private init() {}
}

// Shortcuts stores the original type identifiers in saved automations.
// Keep those identifiers stable across Swift type and module renames.
enum KeiraWallpaperFraming: String, AppEnum {
    static let persistentIdentifier = "KEIRAWallpaperFraming"

    case fill
    case fit

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Wallpaper Framing"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .fill: "Fill Screen",
        .fit: "Fit Entire Image",
    ]

    var crop: WallpaperCrop {
        WallpaperCrop(mode: self == .fill ? .fill : .fit)
    }
}

struct KeiraWallpaperEntity: AppEntity, Identifiable, Hashable, Sendable {
    static let persistentIdentifier = "KEIRAWallpaperEntity"

    let id: String
    let title: String

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Keira Wallpaper"
    static let defaultQuery = KeiraWallpaperQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "Keira library item")
    }
}

struct KeiraWallpaperQuery: EntityQuery {
    static let persistentIdentifier = "KEIRAWallpaperQuery"

    func entities(for identifiers: [KeiraWallpaperEntity.ID]) async throws -> [KeiraWallpaperEntity] {
        let wanted = Set(identifiers)
        return await availableEntities().filter { wanted.contains($0.id) }
    }

    func suggestedEntities() async throws -> [KeiraWallpaperEntity] {
        await availableEntities()
    }

    func defaultResult() async -> KeiraWallpaperEntity? {
        await availableEntities().first
    }

    private func availableEntities() async -> [KeiraWallpaperEntity] {
        let result = await LocalWallpaperLibrary(roots: [AppPaths.workshopRoot]).scan()
        let settings = AppPersistence.loadSettings()
        let hiddenIDs = AppPersistence.loadHidden()
        return result.projects.compactMap { project in
            guard !hiddenIDs.contains(project.id),
                  settings.allowsMatureContent || project.contentRating == .everyone,
                  let stillURL = project.preferredStillURL,
                  SafeImageLoader.isValidImage(at: stillURL) else { return nil }
            return KeiraWallpaperEntity(id: project.id, title: project.title)
        }
    }
}

struct GetKeiraWallpaperIntent: AppIntent {
    static let persistentIdentifier = "GetKEIRAWallpaperIntent"

    static let title: LocalizedStringResource = "Get Keira Wallpaper"
    static let description = IntentDescription(
        "Returns a Keira still image for Apple’s Set Wallpaper Photo action or another Shortcut."
    )
    static let openAppWhenRun = false

    @Parameter(title: "Wallpaper")
    var wallpaper: KeiraWallpaperEntity?

    @Parameter(title: "Framing", default: .fill)
    var framing: KeiraWallpaperFraming

    static var parameterSummary: some ParameterSummary {
        Summary("Get \(\.$wallpaper) framed to \(\.$framing)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog {
        let result = await LocalWallpaperLibrary(roots: [AppPaths.workshopRoot]).scan()
        let settings = AppPersistence.loadSettings()
        let hiddenIDs = AppPersistence.loadHidden()
        let eligibleProjects = result.projects.filter { project in
            guard !hiddenIDs.contains(project.id),
                  settings.allowsMatureContent || project.contentRating == .everyone,
                  let stillURL = project.preferredStillURL else { return false }
            return SafeImageLoader.isValidImage(at: stillURL)
        }
        let project: WallpaperProject?
        if let wallpaper {
            project = eligibleProjects.first { $0.id == wallpaper.id }
        } else {
            project = eligibleProjects.first
        }
        guard let project else {
            throw KeiraIntentError.noStillWallpaper
        }
        let data = try await WallpaperExportCoordinator.renderedShortcutJPEG(
            project: project,
            crop: framing.crop
        )
        let file = IntentFile(
            data: data,
            filename: "Keira-\(project.id).jpg",
            type: .jpeg
        )
        return .result(
            value: file,
            dialog: "The phone-sized Keira export is ready. Connect this result to Apple’s Set Wallpaper Photo action."
        )
    }
}

struct GetLatestKeiraExportIntent: AppIntent {
    static let persistentIdentifier = "GetLatestKEIRAExportIntent"

    static let title: LocalizedStringResource = "Get Latest Keira Export"
    static let description = IntentDescription(
        "Returns the exact crop most recently prepared with Set with Shortcuts in Keira."
    )
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let data = try await WallpaperShortcutHandoff.shared.load()
        let file = IntentFile(
            data: data,
            filename: "Keira-latest-wallpaper.jpg",
            type: .jpeg
        )
        return .result(value: file)
    }
}

struct OpenKeiraWallpaperStudioIntent: AppIntent {
    static let persistentIdentifier = "OpenKEIRAWallpaperStudioIntent"

    static let title: LocalizedStringResource = "Open Keira Wallpaper Studio"
    static let description = IntentDescription(
        "Opens Keira’s crop, format, Photos, and wallpaper setup workflow for a library item."
    )
    static let openAppWhenRun = true

    @Parameter(title: "Wallpaper")
    var wallpaper: KeiraWallpaperEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$wallpaper) in Wallpaper Studio")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        await MainActor.run {
            AppIntentRouter.shared.pendingExportProjectID = wallpaper.id
        }
        return .result(dialog: "Opening Keira’s wallpaper export controls.")
    }
}

struct AddKeiraWorkshopWallpaperIntent: AppIntent {
    static let persistentIdentifier = "AddKEIRAWorkshopWallpaperIntent"

    static let title: LocalizedStringResource = "Add Workshop Wallpaper"
    static let description = IntentDescription(
        "Opens Keira with a Wallpaper Engine Workshop ID ready to acquire."
    )
    static let openAppWhenRun = true

    @Parameter(title: "Workshop ID or Link")
    var workshopInput: String

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$workshopInput) to Keira")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let identifier: WorkshopIdentifier
        do { identifier = try WorkshopIdentifier(parsing: workshopInput) }
        catch { throw KeiraIntentError.invalidWorkshopID }
        await MainActor.run {
            AppIntentRouter.shared.pendingWorkshopInput = identifier.rawValue
        }
        return .result(dialog: "Opening Keira to acquire Workshop \(identifier.rawValue).")
    }
}

struct KeiraAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: GetKeiraWallpaperIntent(),
            phrases: [
                "Get a wallpaper from \(.applicationName)",
                "Choose a \(.applicationName) wallpaper",
            ],
            shortTitle: "Get Wallpaper",
            systemImageName: "photo.on.rectangle"
        )
        AppShortcut(
            intent: GetLatestKeiraExportIntent(),
            phrases: [
                "Get my latest export from \(.applicationName)",
                "Get my latest \(.applicationName) wallpaper",
            ],
            shortTitle: "Latest Export",
            systemImageName: "photo.badge.arrow.down"
        )
        AppShortcut(
            intent: AddKeiraWorkshopWallpaperIntent(),
            phrases: [
                "Add a Workshop wallpaper with \(.applicationName)",
            ],
            shortTitle: "Add Workshop Wallpaper",
            systemImageName: "arrow.down.to.line.compact"
        )
        AppShortcut(
            intent: OpenKeiraWallpaperStudioIntent(),
            phrases: [
                "Open wallpaper studio in \(.applicationName)",
            ],
            shortTitle: "Wallpaper Studio",
            systemImageName: "crop"
        )
    }
}

private enum KeiraIntentError: Error, LocalizedError {
    case noStillWallpaper
    case invalidWorkshopID

    var errorDescription: String? {
        switch self {
        case .noStillWallpaper: "No Keira wallpaper with still artwork is available yet."
        case .invalidWorkshopID: "Enter a nonzero numeric Workshop ID or a complete Workshop link."
        }
    }
}
