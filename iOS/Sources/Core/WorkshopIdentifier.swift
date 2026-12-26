import Foundation

public enum WorkshopIdentifierError: Error, Equatable, LocalizedError, Sendable {
    case missing
    case invalid

    public var errorDescription: String? {
        switch self {
        case .missing:
            "Enter a Wallpaper Engine Workshop ID or link."
        case .invalid:
            "That is not a valid numeric Steam Workshop ID."
        }
    }
}

public struct WorkshopIdentifier: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String

    public init?(rawValue: String) {
        guard let value = UInt64(rawValue), value > 0, String(value) == rawValue else {
            return nil
        }
        self.rawValue = rawValue
    }

    public init(parsing source: String) throws {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { throw WorkshopIdentifierError.missing }
        guard source.utf8.count <= 4_096 else { throw WorkshopIdentifierError.invalid }

        let candidate: String
        if source.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) {
            candidate = source
        } else if let components = URLComponents(string: source),
                  let scheme = components.scheme?.lowercased(),
                  scheme == "https" || scheme == "http",
                  Self.isSteamCommunityHost(components.host),
                  components.path.lowercased().hasSuffix("/filedetails/"),
                  let queryID = components.queryItems?.first(where: {
                      $0.name.localizedCaseInsensitiveCompare("id") == .orderedSame
                  })?.value {
            candidate = queryID
        } else if let url = URL(string: source),
                  url.scheme?.lowercased() == "steam",
                  url.host?.lowercased() == "url",
                  url.pathComponents.dropLast().last?.lowercased() == "communityfilepage",
                  let last = url.pathComponents.last,
                  last.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) {
            candidate = last
        } else {
            throw WorkshopIdentifierError.invalid
        }

        guard candidate.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains),
              let value = UInt64(candidate), value > 0 else {
            throw WorkshopIdentifierError.invalid
        }
        rawValue = String(value)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawValue = try container.decode(String.self, forKey: .rawValue)
        guard let identifier = WorkshopIdentifier(rawValue: rawValue) else {
            throw DecodingError.dataCorruptedError(
                forKey: .rawValue,
                in: container,
                debugDescription: "Workshop ID must be a canonical nonzero UInt64 decimal string"
            )
        }
        self = identifier
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(rawValue, forKey: .rawValue)
    }

    public var workshopURL: URL {
        URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=\(rawValue)")!
    }

    public var steamURL: URL {
        URL(string: "steam://url/CommunityFilePage/\(rawValue)")!
    }

    private enum CodingKeys: String, CodingKey { case rawValue }

    private static func isSteamCommunityHost(_ source: String?) -> Bool {
        guard let host = source?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) else {
            return false
        }
        return host == "steamcommunity.com" || host.hasSuffix(".steamcommunity.com")
    }
}
