import Foundation

public enum WallpaperKind: String, Codable, CaseIterable, Sendable {
    case scene
    case web
    case video
    case image
    case application
    case unknown

    public init(projectValue: String?) {
        switch projectValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "scene": self = .scene
        case "web": self = .web
        case "video": self = .video
        case "image": self = .image
        case "application", "app": self = .application
        default: self = .unknown
        }
    }

    public var title: String { rawValue.capitalized }
}

public enum WallpaperContentRating: String, Codable, CaseIterable, Sendable {
    case everyone
    case questionable
    case mature

    public init(projectValue: String?) {
        switch projectValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "everyone": self = .everyone
        case "questionable": self = .questionable
        default: self = .mature
        }
    }
}

public enum MobilePlaybackSupport: String, Codable, Sendable {
    case native
    case previewOnly
    case blocked
}

public struct WallpaperProject: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let directoryURL: URL
    public let title: String
    public let summary: String?
    public let kind: WallpaperKind
    public let entryURL: URL?
    public let previewURL: URL?
    public let workshopID: WorkshopIdentifier?
    public let contentRating: WallpaperContentRating
    public let tags: [String]
    public let supportsAudioResponse: Bool

    public init(
        id: String,
        directoryURL: URL,
        title: String,
        summary: String? = nil,
        kind: WallpaperKind,
        entryURL: URL? = nil,
        previewURL: URL? = nil,
        workshopID: WorkshopIdentifier? = nil,
        contentRating: WallpaperContentRating = .mature,
        tags: [String] = [],
        supportsAudioResponse: Bool = false
    ) {
        self.id = id
        self.directoryURL = directoryURL
        self.title = title
        self.summary = summary
        self.kind = kind
        self.entryURL = entryURL
        self.previewURL = previewURL
        self.workshopID = workshopID
        self.contentRating = contentRating
        self.tags = tags
        self.supportsAudioResponse = supportsAudioResponse
    }

    public var mobilePlaybackSupport: MobilePlaybackSupport {
        switch kind {
        case .image, .video: .native
        case .scene, .web: .previewOnly
        case .application, .unknown: .blocked
        }
    }

    public var preferredStillURL: URL? {
        if kind == .image, let entryURL { return entryURL }
        return previewURL
    }
}

public enum JSONValue: Equatable, Codable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([String: JSONValue].self) { self = .object(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else {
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

    public var objectValue: [String: JSONValue]? {
        guard case .object(let value) = self else { return nil }
        return value
    }

    public var arrayValue: [JSONValue]? {
        guard case .array(let value) = self else { return nil }
        return value
    }

    public var boolValue: Bool? {
        switch self {
        case .bool(let value): value
        case .number(let value): value.isFinite ? value != 0 : nil
        case .string(let value):
            switch value.lowercased() {
            case "true", "yes", "1": true
            case "false", "no", "0": false
            default: nil
            }
        default: nil
        }
    }
}
