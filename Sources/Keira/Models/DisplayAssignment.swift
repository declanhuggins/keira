import AppKit
import CoreGraphics
import Foundation

/// A durable identity derived from the display UUID exposed by CoreGraphics.
/// Unlike `CGDirectDisplayID`, this value normally survives reconnects and restarts.
struct ConnectedDisplayDescriptor: Identifiable, Equatable, Sendable {
    let id: String
    let runtimeDisplayID: CGDirectDisplayID
    let name: String
    let pixelWidth: Int
    let pixelHeight: Int
    let scale: Double
    let isPrimary: Bool

    var detail: String {
        "\(pixelWidth) × \(pixelHeight) pixels · \(scale.formatted())× scale"
    }

    @MainActor
    static var current: [ConnectedDisplayDescriptor] {
        let primaryRuntimeID = NSScreen.screens.first?.directDisplayID
        return NSScreen.screens.compactMap { screen in
            guard let runtimeDisplayID = screen.directDisplayID else { return nil }
            return ConnectedDisplayDescriptor(
                id: stableIdentifier(for: runtimeDisplayID),
                runtimeDisplayID: runtimeDisplayID,
                name: screen.localizedName,
                pixelWidth: Int(screen.frame.width * screen.backingScaleFactor),
                pixelHeight: Int(screen.frame.height * screen.backingScaleFactor),
                scale: screen.backingScaleFactor,
                isPrimary: runtimeDisplayID == primaryRuntimeID
            )
        }
    }

    static func stableIdentifier(for displayID: CGDirectDisplayID) -> String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else {
            return "runtime-\(displayID)"
        }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

enum DisplayContentAssignment: Codable, Equatable, Sendable {
    case wallpaper(projectID: String)
    case playlist(playlistID: UUID)

    private enum CodingKeys: String, CodingKey { case kind, projectID, playlistID }
    private enum Kind: String, Codable { case wallpaper, playlist }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .wallpaper:
            self = .wallpaper(projectID: try container.decode(String.self, forKey: .projectID))
        case .playlist:
            self = .playlist(playlistID: try container.decode(UUID.self, forKey: .playlistID))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .wallpaper(let projectID):
            try container.encode(Kind.wallpaper, forKey: .kind)
            try container.encode(projectID, forKey: .projectID)
        case .playlist(let playlistID):
            try container.encode(Kind.playlist, forKey: .kind)
            try container.encode(playlistID, forKey: .playlistID)
        }
    }
}

/// A stable, named snapshot of the complete display-content configuration.
/// Display UUID keys deliberately remain in snapshots when a monitor is
/// disconnected so reconnecting it restores the intended content.
struct DisplayProfile: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var layoutMode: WallpaperDisplayMode
    var defaultContent: DisplayContentAssignment?
    var assignments: [String: DisplayContentAssignment]

    init(
        id: UUID = UUID(),
        name: String,
        layoutMode: WallpaperDisplayMode,
        defaultContent: DisplayContentAssignment?,
        assignments: [String: DisplayContentAssignment]
    ) {
        self.id = id
        self.name = name
        self.layoutMode = layoutMode
        self.defaultContent = defaultContent
        self.assignments = assignments
    }
}

extension NSScreen {
    var directDisplayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) }
    }

    var stableDisplayIdentifier: String? {
        directDisplayID.map(ConnectedDisplayDescriptor.stableIdentifier(for:))
    }
}
