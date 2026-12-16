import Foundation

public enum ApplicationRulesPersistenceError: Error, Equatable, LocalizedError, Sendable {
    case unsupportedSchemaVersion(Int)
    case refusingToOverwriteUnsupportedSchemaVersion(Int)
    case invalidRuleSet(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let version):
            "The application-rules file uses unsupported schema version \(version)."
        case .refusingToOverwriteUnsupportedSchemaVersion(let version):
            "Keira will not overwrite application-rules schema version \(version)."
        case .invalidRuleSet(let reason):
            "The application rules are invalid: \(reason)"
        }
    }
}

/// Versioned JSON persistence for application rules.
///
/// The schema header is decoded before the document body, so future versions
/// can add incompatible rule representations without being mistaken for a
/// corrupt current-version file. Saves also refuse to replace an existing
/// unknown schema, preserving it for a newer Keira build.
public struct ApplicationRulesPersistence: Sendable {
    public static let currentSchemaVersion = 1

    public let fileURL: URL
    public let fallbackFileURL: URL?

    public init(fileURL: URL? = nil, fallbackFileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
            self.fallbackFileURL = fallbackFileURL
        } else {
            self.fileURL = Self.defaultFileURL
            self.fallbackFileURL = nil
        }
    }

    public static var defaultFileURL: URL {
        KEIRAFileSystemPaths.current.applicationSupportRoot
            .appendingPathComponent("application-rules.json", isDirectory: false)
    }

    /// A missing file represents a new, empty rule set.
    public func load() throws -> ApplicationRuleSet {
        guard let sourceURL = existingReadURL else {
            return .empty
        }

        let data = try Data(contentsOf: sourceURL)
        let schemaVersion = try Self.decodeSchemaVersion(from: data)
        guard schemaVersion == Self.currentSchemaVersion else {
            throw ApplicationRulesPersistenceError.unsupportedSchemaVersion(schemaVersion)
        }

        let document = try Self.makeDecoder().decode(PersistedApplicationRules.self, from: data)
        let ruleSet = ApplicationRuleSet(rules: document.rules)
        try Self.validate(ruleSet)
        return ruleSet
    }

    /// Validates first, protects unknown existing schemas, then atomically
    /// replaces the current-version file.
    public func save(_ ruleSet: ApplicationRuleSet) throws {
        try Self.validate(ruleSet)
        try protectUnknownExistingSchema()

        let document = PersistedApplicationRules(
            schemaVersion: Self.currentSchemaVersion,
            rules: ruleSet.rules
        )
        let data = try Self.makeEncoder().encode(document)

        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try data.write(to: fileURL, options: .atomic)
    }

    private func protectUnknownExistingSchema() throws {
        guard let sourceURL = existingReadURL else { return }

        let existingData = try Data(contentsOf: sourceURL)
        let existingVersion = try Self.decodeSchemaVersion(from: existingData)
        guard existingVersion == Self.currentSchemaVersion else {
            throw ApplicationRulesPersistenceError
                .refusingToOverwriteUnsupportedSchemaVersion(existingVersion)
        }
    }

    private var existingReadURL: URL? {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            return fileURL
        }
        if let fallbackFileURL,
           FileManager.default.fileExists(atPath: fallbackFileURL.path) {
            return fallbackFileURL
        }
        return nil
    }

    private static func validate(_ ruleSet: ApplicationRuleSet) throws {
        var ruleIDs = Set<UUID>()

        for rule in ruleSet.rules {
            guard ruleIDs.insert(rule.id).inserted else {
                throw ApplicationRulesPersistenceError.invalidRuleSet(
                    "rule ID \(rule.id.uuidString) appears more than once"
                )
            }
            guard ApplicationBundleIdentifierKey.isValidForPersistence(
                rule.bundleIdentifier
            ) else {
                throw ApplicationRulesPersistenceError.invalidRuleSet(
                    "rule \(rule.id.uuidString) has an invalid bundle identifier"
                )
            }
            guard ApplicationRule.supportedPriorityRange.contains(rule.priority) else {
                throw ApplicationRulesPersistenceError.invalidRuleSet(
                    "rule \(rule.id.uuidString) has priority \(rule.priority) outside "
                        + "\(ApplicationRule.supportedPriorityRange)"
                )
            }
            switch rule.contentAction {
            case .wallpaper(let projectID) where projectID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                throw ApplicationRulesPersistenceError.invalidRuleSet(
                    "rule \(rule.id.uuidString) has an empty wallpaper ID"
                )
            case .wallpaper, .playlist, .displayProfile, .none:
                break
            }
        }
    }

    private static func decodeSchemaVersion(from data: Data) throws -> Int {
        try makeDecoder().decode(SchemaHeader.self, from: data).schemaVersion
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        JSONDecoder()
    }
}

private struct SchemaHeader: Decodable {
    let schemaVersion: Int
}

private struct PersistedApplicationRules: Codable {
    let schemaVersion: Int
    let rules: [ApplicationRule]
}
