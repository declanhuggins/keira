import Foundation

/// A Wallpaper Engine project that has been discovered without executing any of its content.
public struct WallpaperProject: Identifiable, Equatable, Sendable {
    public typealias Kind = WallpaperKind

    public let id: String
    public let directoryURL: URL
    public let title: String
    public let description: String?
    public let kind: Kind
    public let entryURL: URL?
    public let previewURL: URL?
    public let workshopID: String?
    /// Attribution only. This never participates in Steam identity or permissions.
    let sourceWorkshopID: String?
    public let properties: [WallpaperProperty]
    public let fileSize: Int64?
    public let contentRating: WallpaperContentRating
    public let tags: [String]
    public let supportsAudioResponse: Bool
    public let sourceHint: LibraryProjectSource?

    // Apple catalog titles are proper names, even when the language
    // recognizer guesses a foreign word for a short name like Catalina.
    var translatesTitle: Bool { sourceHint != .macOS }

    func displayTitle(translations: [String: String]) -> String {
        translatesTitle ? translations[title] ?? title : title
    }

    public init(
        id: String,
        directoryURL: URL,
        title: String,
        description: String? = nil,
        kind: Kind,
        entryURL: URL? = nil,
        previewURL: URL? = nil,
        workshopID: String? = nil,
        sourceWorkshopID: String? = nil,
        properties: [WallpaperProperty] = [],
        fileSize: Int64? = nil,
        contentRating: WallpaperContentRating = .mature,
        tags: [String] = [],
        supportsAudioResponse: Bool = false,
        sourceHint: LibraryProjectSource? = nil
    ) {
        self.id = id
        self.directoryURL = directoryURL
        self.title = title
        self.description = description
        self.kind = kind
        self.entryURL = entryURL
        self.previewURL = previewURL
        self.workshopID = workshopID
        self.sourceWorkshopID = sourceWorkshopID
        self.properties = properties
        self.fileSize = fileSize
        self.contentRating = contentRating
        self.tags = tags
        self.supportsAudioResponse = supportsAudioResponse
        self.sourceHint = sourceHint
    }
}

/// The content rating authored in Wallpaper Engine's `project.json` manifest.
///
/// Known values have dedicated cases for predictable filtering. Future values
/// are retained verbatim instead of being silently discarded. Missing or
/// undefined ratings conservatively fall back to `mature` so every wallpaper
/// has an enforceable age rating.
public enum WallpaperContentRating: Hashable, Codable, Identifiable, Sendable {
    case everyone
    case questionable
    case mature
    case other(String)

    public static let standardCases: [WallpaperContentRating] = [
        .everyone,
        .questionable,
        .mature,
    ]

    public init(projectValue: String?) {
        guard let value = projectValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            self = .mature
            return
        }

        switch value.lowercased() {
        case "everyone": self = .everyone
        case "questionable": self = .questionable
        case "mature": self = .mature
        case "unspecified", "undefined": self = .mature
        default: self = .other(value)
        }
    }

    public var id: String {
        switch self {
        case .everyone: "everyone"
        case .questionable: "questionable"
        case .mature: "mature"
        case .other(let value): "other:\(value)"
        }
    }

    public var title: String {
        switch self {
        case .everyone: "Everyone"
        case .questionable: "Questionable"
        case .mature: "Mature"
        case .other(let value): value
        }
    }

    /// The global content-safety preference specifically gates Wallpaper
    /// Engine's two restricted standard ratings. Forward-compatible custom
    /// ratings remain visible until Keira can classify them explicitly.
    public var isRestrictedMatureContent: Bool {
        self == .questionable || self == .mature
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(projectValue: try container.decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(title)
    }
}

public enum WallpaperKind: String, Codable, CaseIterable, Sendable {
    case scene
    case web
    case video
    case image
    case application
    case unknown

    /// Wallpaper Engine's current wallpaper formats. Legacy executable
    /// projects remain parseable so old manifests fail safely, but they are no
    /// longer presented as a library type.
    static let libraryCases: [WallpaperKind] = [.scene, .video, .web, .image]

    public init(projectType: String?) {
        guard let projectType else {
            self = .unknown
            return
        }

        switch projectType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "scene": self = .scene
        case "web": self = .web
        case "video": self = .video
        case "image": self = .image
        case "application", "app": self = .application
        default: self = .unknown
        }
    }

    public var title: String {
        switch self {
        case .scene: "Scene"
        case .web: "Web"
        case .video: "Video"
        case .image: "Image"
        case .application: "Application"
        case .unknown: "Unknown"
        }
    }
}

/// A forward-compatible representation of a Wallpaper Engine user property.
public struct WallpaperProperty: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let title: String
    public let kind: WallpaperPropertyKind
    public let value: JSONValue?
    public let minimum: Double?
    public let maximum: Double?
    public let order: Int?
    public let options: [WallpaperPropertyOption]
    public let rawConfiguration: [String: JSONValue]

    public var sliderPrecision: Int {
        let authoredPrecision = rawConfiguration["precision"]?.intValue
        switch rawConfiguration["fraction"] {
        case .bool(false): return 0
        // Wallpaper Engine stores one more than the displayed decimal count.
        case .bool(true): return min(8, max(1, authoredPrecision ?? 2) - 1)
        default: return min(8, max(0, authoredPrecision ?? 0))
        }
    }

    public var sliderStep: Double {
        if let explicit = rawConfiguration["step"]?.doubleValue,
           explicit.isFinite, explicit > 0,
           rawConfiguration["fraction"] != .bool(false) || explicit.rounded() == explicit {
            return explicit
        }
        return sliderPrecision > 0 ? pow(10, -Double(sliderPrecision)) : 1
    }

    public var displayCondition: String? {
        let value = rawConfiguration["condition"]?.stringValue
            ?? rawConfiguration["displaycondition"]?.stringValue
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.count <= 1_024 else { return nil }
        return value
    }

    public init(
        id: String,
        title: String,
        kind: WallpaperPropertyKind,
        value: JSONValue? = nil,
        minimum: Double? = nil,
        maximum: Double? = nil,
        order: Int? = nil,
        options: [WallpaperPropertyOption] = [],
        rawConfiguration: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.value = value
        self.minimum = minimum
        self.maximum = maximum
        self.order = order
        self.options = options
        self.rawConfiguration = rawConfiguration
    }
}

public enum WallpaperPropertyKind: Equatable, Codable, Sendable {
    case color
    case slider
    case bool
    case combo
    case text
    case file
    case directory
    case group
    case groupEnd
    case title
    case description
    case divider
    case image
    case texture
    case userShortcut
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "color": self = .color
        case "slider": self = .slider
        case "bool", "boolean", "checkbox": self = .bool
        case "combo": self = .combo
        case "text", "textinput": self = .text
        case "file": self = .file
        case "directory": self = .directory
        case "group": self = .group
        case "groupend": self = .groupEnd
        case "title": self = .title
        case "description": self = .description
        case "divider": self = .divider
        case "image": self = .image
        case "texture", "scenetexture": self = .texture
        case "usershortcut": self = .userShortcut
        case let value: self = .unknown(value)
        }
    }

    public var rawValue: String {
        switch self {
        case .color: "color"
        case .slider: "slider"
        case .bool: "bool"
        case .combo: "combo"
        case .text: "textinput"
        case .file: "file"
        case .directory: "directory"
        case .group: "group"
        case .groupEnd: "groupend"
        case .title: "title"
        case .description: "description"
        case .divider: "divider"
        case .image: "image"
        case .texture: "texture"
        case .userShortcut: "usershortcut"
        case .unknown(let value): value
        }
    }

    var isLayout: Bool {
        switch self {
        case .group, .groupEnd, .title, .description, .divider, .image: true
        default: false
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct WallpaperPropertyOption: Equatable, Codable, Sendable {
    public let label: String
    public let value: JSONValue

    public init(label: String, value: JSONValue) {
        self.label = label
        self.value = value
    }
}

/// JSON data preserved from a manifest when Keira does not need a stronger schema yet.
public enum JSONValue: Equatable, Codable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()

        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()

        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    public var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    public var doubleValue: Double? {
        switch self {
        case .number(let value): return value
        case .string(let value): return Double(value)
        default: return nil
        }
    }

    public var intValue: Int? {
        guard let value = doubleValue else { return nil }
        return Int(exactly: value)
    }

    public var objectValue: [String: JSONValue]? {
        guard case .object(let value) = self else { return nil }
        return value
    }

    public var arrayValue: [JSONValue]? {
        guard case .array(let value) = self else { return nil }
        return value
    }
}
