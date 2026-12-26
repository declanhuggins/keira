import Foundation

public enum ProjectParserError: Error, Equatable, LocalizedError, Sendable {
    case directoryNotFound(URL)
    case projectFileNotFound(URL)
    case unreadableProjectFile(URL, String)
    case invalidProjectFile(URL, String)
    case unsafeProjectPath(field: String, value: String)

    public var errorDescription: String? {
        switch self {
        case .directoryNotFound(let url):
            "Wallpaper directory does not exist: \(url.path)"
        case .projectFileNotFound(let url):
            "No project.json was found at \(url.path)"
        case .unreadableProjectFile(let url, let reason):
            "Could not read \(url.path): \(reason)"
        case .invalidProjectFile(let url, let reason):
            "Invalid Wallpaper Engine manifest at \(url.path): \(reason)"
        case .unsafeProjectPath(let field, let value):
            "The manifest's \(field) path escapes the wallpaper directory: \(value)"
        }
    }
}

public enum ProjectParsingMode: Sendable {
    case library
    case playbackBootstrap
}

/// Reads the documented `project.json` metadata without loading or executing wallpaper content.
public struct ProjectParser: Sendable {
    static let maximumPropertyCount = 512
    static let maximumOptionsPerProperty = 128

    public init() {}

    public func parse(
        directoryURL: URL,
        mode: ProjectParsingMode = .library
    ) throws -> WallpaperProject {
        let fileManager = FileManager.default
        let directoryURL = directoryURL.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false

        guard fileManager.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw ProjectParserError.directoryNotFound(directoryURL)
        }

        let projectFileURL = directoryURL.appendingPathComponent("project.json", isDirectory: false)
        guard fileManager.fileExists(atPath: projectFileURL.path) else {
            throw ProjectParserError.projectFileNotFound(projectFileURL)
        }

        let data: Data
        do {
            data = try Data(contentsOf: projectFileURL, options: [.mappedIfSafe])
        } catch {
            throw ProjectParserError.unreadableProjectFile(projectFileURL, error.localizedDescription)
        }

        let root: [String: JSONValue]
        do {
            root = try JSONDecoder().decode([String: JSONValue].self, from: data)
        } catch {
            throw ProjectParserError.invalidProjectFile(projectFileURL, error.localizedDescription)
        }

        let entryURL = try safeProjectURL(
            root["file"]?.stringValue,
            field: "file",
            projectDirectoryURL: directoryURL
        )
        let previewURL = try safeProjectURL(
            root["preview"]?.stringValue,
            field: "preview",
            projectDirectoryURL: directoryURL
        )
        let workshopID = normalizedWorkshopID(root["workshopid"])
            ?? normalizedWorkshopID(.string(directoryURL.lastPathComponent))
        let fallbackTitle = directoryURL.lastPathComponent.isEmpty
            ? "Untitled Wallpaper"
            : directoryURL.lastPathComponent

        return WallpaperProject(
            id: workshopID ?? directoryURL.path,
            directoryURL: directoryURL,
            title: nonEmptyString(root["title"]?.stringValue) ?? fallbackTitle,
            description: nonEmptyString(root["description"]?.stringValue),
            kind: WallpaperKind(projectType: root["type"]?.stringValue),
            entryURL: entryURL,
            previewURL: previewURL,
            workshopID: workshopID,
            sourceWorkshopID: normalizedWorkshopID(root["keiraSourceWorkshopID"]),
            properties: parseProperties(from: root),
            fileSize: mode == .library ? directorySize(at: directoryURL) : nil,
            contentRating: WallpaperContentRating(projectValue: root["contentrating"]?.stringValue),
            tags: parseTags(from: root),
            supportsAudioResponse: supportsAudioResponse(in: root)
        )
    }

    private func parseTags(from root: [String: JSONValue]) -> [String] {
        guard let values = root["tags"]?.arrayValue else { return [] }

        var normalizedTags = Set<String>()
        return values.compactMap(\.stringValue).compactMap { value in
            guard let tag = nonEmptyString(value) else { return nil }
            let normalized = tag.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            // Audio responsiveness has its own manifest field and library
            // facet, so do not duplicate it in the general tag taxonomy.
            guard normalized != "audio responsive" else { return nil }
            guard normalizedTags.insert(normalized).inserted else { return nil }
            return tag
        }
    }

    private func supportsAudioResponse(in root: [String: JSONValue]) -> Bool {
        guard let general = root["general"]?.objectValue else { return false }
        return booleanValue(general["supportsaudioprocessing"]) ?? false
    }

    private func booleanValue(_ value: JSONValue?) -> Bool? {
        switch value {
        case .bool(let value):
            return value
        case .number(let value) where value.isFinite:
            return value != 0
        case .string(let value):
            switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        default:
            return nil
        }
    }

    private func parseProperties(from root: [String: JSONValue]) -> [WallpaperProperty] {
        guard let general = root["general"]?.objectValue,
              let propertyObjects = general["properties"]?.objectValue else {
            return []
        }
        let localization = general["localization"]?.objectValue ?? [:]
        let languageCode = WallpaperEngineLanguage.preferredCode()
        func localize(_ label: String) -> String {
            WallpaperEngineLanguage.propertyLabel(label, localization: localization, languageCode: languageCode)
        }

        // Property manifests are untrusted. Keep parsing work bounded and use
        // a stable key order before truncation so an oversized document cannot
        // make the retained controls vary between scans.
        let boundedProperties = propertyObjects
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .prefix(Self.maximumPropertyCount)

        return boundedProperties.compactMap { id, value -> WallpaperProperty? in
            guard let configuration = value.objectValue else { return nil }
            let options = configuration["options"]?.arrayValue?
                .prefix(Self.maximumOptionsPerProperty)
                .compactMap { option -> WallpaperPropertyOption? in
                guard let fields = option.objectValue,
                      let optionValue = fields["value"] else {
                    return nil
                }
                let rawLabel = fields["label"]?.stringValue ?? String(describing: optionValue)
                return WallpaperPropertyOption(
                    label: propertyDisplayText(localize(rawLabel), fallback: String(describing: optionValue)),
                    value: optionValue
                )
                } ?? []

            let rawTitle = localize(nonEmptyString(configuration["text"]?.stringValue) ?? id)
            let rawType = configuration["type"]?.stringValue ?? ""
            let kind: WallpaperPropertyKind = rawType == "text" &&
                (configuration["alerttype"] != nil || configuration["value"] == nil
                 || configuration["value"] == .null || configuration["value"] == .string(""))
                ? .description : WallpaperPropertyKind(rawValue: rawType)
            var displayConfiguration = configuration
            if configuration["text"] != nil {
                displayConfiguration["text"] = .string(rawTitle)
            }

            return WallpaperProperty(
                id: id,
                title: propertyDisplayText(rawTitle, fallback: id),
                kind: kind,
                value: kind.isLayout ? nil : configuration["value"],
                minimum: configuration["min"]?.doubleValue,
                maximum: configuration["max"]?.doubleValue,
                order: (configuration["order"] ?? configuration["index"])?.intValue,
                options: options,
                rawConfiguration: displayConfiguration
            )
        }
        .sorted { lhs, rhs in
            switch (lhs.order, rhs.order) {
            case let (left?, right?) where left != right: left < right
            case (_?, nil): true
            case (nil, _?): false
            default: lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
            }
        }
    }

    private func propertyDisplayText(_ source: String, fallback: String) -> String {
        nonEmptyString(WallpaperPropertyTextParser.plainText(from: source)) ?? fallback
    }

    private func safeProjectURL(
        _ untrustedPath: String?,
        field: String,
        projectDirectoryURL: URL
    ) throws -> URL? {
        guard let untrustedPath = nonEmptyString(untrustedPath) else { return nil }
        guard !untrustedPath.contains("\0") else {
            throw ProjectParserError.unsafeProjectPath(field: field, value: untrustedPath)
        }

        // Workshop manifests are authored on Windows, so treat both separators as path separators.
        let normalizedPath = untrustedPath.replacingOccurrences(of: "\\", with: "/")
        let looksLikeDrivePath = normalizedPath.count >= 2
            && normalizedPath[normalizedPath.index(after: normalizedPath.startIndex)] == ":"
        guard !normalizedPath.hasPrefix("/"),
              !normalizedPath.hasPrefix("//"),
              !looksLikeDrivePath,
              !normalizedPath.contains("://") else {
            throw ProjectParserError.unsafeProjectPath(field: field, value: untrustedPath)
        }

        let components = normalizedPath.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty,
              components.allSatisfy({ $0 != ".." }) else {
            throw ProjectParserError.unsafeProjectPath(field: field, value: untrustedPath)
        }

        var candidateURL = projectDirectoryURL
        for component in components where component != "." {
            candidateURL.appendPathComponent(String(component), isDirectory: false)
        }
        candidateURL = candidateURL.standardizedFileURL

        guard isContained(candidateURL, in: projectDirectoryURL) else {
            throw ProjectParserError.unsafeProjectPath(field: field, value: untrustedPath)
        }

        // Resolving existing symlinks closes the lexical-prefix bypass (project/link -> /outside).
        let resolvedURL = candidateURL.resolvingSymlinksInPath().standardizedFileURL
        guard isContained(resolvedURL, in: projectDirectoryURL) else {
            throw ProjectParserError.unsafeProjectPath(field: field, value: untrustedPath)
        }

        return candidateURL
    }

    private func isContained(_ candidateURL: URL, in directoryURL: URL) -> Bool {
        let directoryPath = directoryURL.standardizedFileURL.path
        let candidatePath = candidateURL.standardizedFileURL.path
        return candidatePath == directoryPath || candidatePath.hasPrefix(directoryPath + "/")
    }

    private func normalizedWorkshopID(_ value: JSONValue?) -> String? {
        let candidate: String?
        switch value {
        case .string(let string):
            candidate = string
        case .number(let number) where number.isFinite && number.rounded(.towardZero) == number:
            candidate = String(format: "%.0f", number)
        default:
            candidate = nil
        }

        guard let result = nonEmptyString(candidate), result != "0",
              result.allSatisfy(\.isNumber) else {
            return nil
        }
        return result
    }

    private func nonEmptyString(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func directorySize(at directoryURL: URL) -> Int64? {
        let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return nil
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: resourceKeys),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let fileSize = values.fileSize else {
                continue
            }
            let (newTotal, overflow) = total.addingReportingOverflow(Int64(fileSize))
            guard !overflow else { return nil }
            total = newTotal
        }
        return total
    }
}
