import Darwin
import Foundation

public enum ProjectParserError: Error, Equatable, LocalizedError, Sendable {
    case missingDirectory
    case missingManifest
    case unsafeManifest
    case manifestTooLarge
    case invalidManifest
    case unsafePath(String)

    public var errorDescription: String? {
        switch self {
        case .missingDirectory: "The wallpaper directory is missing."
        case .missingManifest: "The wallpaper has no project.json manifest."
        case .unsafeManifest: "The wallpaper manifest is not a safe regular file."
        case .manifestTooLarge: "The wallpaper manifest exceeds the 4 MiB limit."
        case .invalidManifest: "The wallpaper manifest is not valid JSON."
        case .unsafePath(let path): "The wallpaper manifest contains an unsafe path: \(path)"
        }
    }
}

public struct ProjectParser: Sendable {
    public static let maximumManifestBytes = 4 * 1_024 * 1_024
    public static let maximumTitleBytes = 512
    public static let maximumSummaryBytes = 8 * 1_024

    public init() {}

    public func parse(directoryURL sourceURL: URL) throws -> WallpaperProject {
        let directoryURL = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        let directoryValues = try? directoryURL.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey,
        ])
        guard directoryValues?.isDirectory == true else { throw ProjectParserError.missingDirectory }
        guard directoryValues?.isSymbolicLink != true else { throw ProjectParserError.missingDirectory }

        let manifestURL = directoryURL.appendingPathComponent("project.json", isDirectory: false)
        let manifestData = try readManifest(at: manifestURL)

        let root: [String: JSONValue]
        do {
            root = try JSONDecoder().decode(
                [String: JSONValue].self,
                from: manifestData
            )
        } catch {
            throw ProjectParserError.invalidManifest
        }

        let entryURL = try safeProjectURL(
            root["file"]?.stringValue,
            under: directoryURL
        )
        let previewURL = try safeProjectURL(
            root["preview"]?.stringValue,
            under: directoryURL
        )
        let workshopID = normalizedWorkshopID(root["workshopid"])
            ?? (try? WorkshopIdentifier(parsing: directoryURL.lastPathComponent))
        let title = boundedText(root["title"]?.stringValue, maximumBytes: Self.maximumTitleBytes)
            ?? workshopID?.rawValue
            ?? directoryURL.lastPathComponent
        let tags = boundedTags(root["tags"])
        let supportsAudio = root["general"]?.objectValue?["supportsaudioprocessing"]?.boolValue ?? false

        return WallpaperProject(
            id: workshopID?.rawValue ?? directoryURL.path,
            directoryURL: directoryURL,
            title: title.isEmpty ? "Untitled Wallpaper" : title,
            summary: boundedText(
                root["description"]?.stringValue,
                maximumBytes: Self.maximumSummaryBytes
            ),
            kind: WallpaperKind(projectValue: root["type"]?.stringValue),
            entryURL: entryURL,
            previewURL: previewURL,
            workshopID: workshopID,
            contentRating: WallpaperContentRating(projectValue: root["contentrating"]?.stringValue),
            tags: tags,
            supportsAudioResponse: supportsAudio
        )
    }

    private func safeProjectURL(_ source: String?, under root: URL) throws -> URL? {
        guard let source = normalizedText(source) else { return nil }
        guard source.utf8.count <= 16_384, !source.contains("\0") else {
            throw ProjectParserError.unsafePath(source)
        }
        let normalized = source.replacingOccurrences(of: "\\", with: "/")
        let looksLikeDrivePath = normalized.count >= 2
            && normalized[normalized.index(after: normalized.startIndex)] == ":"
        guard !normalized.hasPrefix("/"), !normalized.hasPrefix("//"),
              !looksLikeDrivePath, !normalized.contains("://") else {
            throw ProjectParserError.unsafePath(source)
        }
        let components = normalized.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty, components.allSatisfy({ $0 != ".." }) else {
            throw ProjectParserError.unsafePath(source)
        }

        var candidate = root
        for component in components where component != "." {
            candidate.appendPathComponent(String(component), isDirectory: false)
        }
        candidate = candidate.standardizedFileURL
        guard isContained(candidate, in: root),
              isContained(candidate.resolvingSymlinksInPath(), in: root) else {
            throw ProjectParserError.unsafePath(source)
        }
        return candidate
    }

    private func normalizedWorkshopID(_ value: JSONValue?) -> WorkshopIdentifier? {
        switch value {
        case .string(let value): try? WorkshopIdentifier(parsing: value)
        case .number(let value) where value.isFinite && value.rounded(.towardZero) == value:
            try? WorkshopIdentifier(parsing: String(format: "%.0f", value))
        default: nil
        }
    }

    private func boundedTags(_ value: JSONValue?) -> [String] {
        var seen = Set<String>()
        return (value?.arrayValue ?? []).prefix(128).compactMap(\.stringValue).compactMap { tag in
            guard let tag = normalizedText(tag), tag.utf8.count <= 256 else { return nil }
            let key = tag.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            return seen.insert(key).inserted ? tag : nil
        }
    }

    private func normalizedText(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    private func boundedText(_ value: String?, maximumBytes: Int) -> String? {
        guard let value = normalizedText(value) else { return nil }
        guard value.utf8.count > maximumBytes else { return value }
        var result = ""
        result.reserveCapacity(min(value.count, maximumBytes))
        var byteCount = 0
        for character in value {
            let characterBytes = String(character).utf8.count
            guard byteCount + characterBytes <= maximumBytes else { break }
            result.append(character)
            byteCount += characterBytes
        }
        return result.isEmpty ? nil : result
    }

    private func readManifest(at url: URL) throws -> Data {
        let descriptor = url.path.withCString {
            Darwin.open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        }
        guard descriptor >= 0 else {
            if errno == ENOENT { throw ProjectParserError.missingManifest }
            throw ProjectParserError.unsafeManifest
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var information = stat()
        guard fstat(descriptor, &information) == 0,
              information.st_mode & S_IFMT == S_IFREG,
              information.st_size >= 0 else {
            throw ProjectParserError.unsafeManifest
        }
        guard information.st_size <= Self.maximumManifestBytes else {
            throw ProjectParserError.manifestTooLarge
        }
        do {
            let data = try handle.read(upToCount: Self.maximumManifestBytes + 1) ?? Data()
            guard data.count == Int(information.st_size) else {
                throw ProjectParserError.unsafeManifest
            }
            return data
        } catch let error as ProjectParserError {
            throw error
        } catch {
            throw ProjectParserError.unsafeManifest
        }
    }

    private func isContained(_ candidate: URL, in root: URL) -> Bool {
        let candidatePath = candidate.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
    }
}
