import Darwin
import Foundation

public struct ScenePackageEntry: Equatable, Sendable {
    public let path: String
    public let offset: UInt32
    public let length: UInt32
}

public enum ScenePackageError: Error, Equatable, LocalizedError, Sendable {
    case unreadablePackage(String)
    case malformedPackage(String)
    case unsupportedVersion(String)
    case unsafeEntryPath(String)
    case unsafeDestination(String)
    case duplicateEntryPath(String)
    case outputAlreadyExists(String)

    public var errorDescription: String? {
        switch self {
        case let .unreadablePackage(reason):
            "The Scene package could not be read: \(reason)"
        case let .malformedPackage(reason):
            "The Scene package is malformed: \(reason)"
        case let .unsupportedVersion(version):
            "Scene package version \(version) is not supported."
        case let .unsafeEntryPath(path):
            "The Scene package contains an unsafe path: \(path)"
        case let .unsafeDestination(path):
            "The extraction destination is not a new, safe folder: \(path)"
        case let .duplicateEntryPath(path):
            "The Scene package contains the same output path more than once: \(path)"
        case let .outputAlreadyExists(path):
            "Extraction stopped because a file already exists: \(path)"
        }
    }
}

/// Safe reader for known Wallpaper Engine `PKGV0001` through `PKGV0025` containers.
///
/// Entry payload offsets are relative to the first byte after the file table.
/// The extractor validates every range before writing and refuses absolute,
/// parent-relative, URL-like, and duplicate output paths.
public struct ScenePackageExtractor: Sendable {
    public init() {}

    public func entries(in packageURL: URL) throws -> [ScenePackageEntry] {
        let archive = try readArchive(at: packageURL)
        return archive.entries
    }

    /// Reads one validated entry without extracting the package to disk.
    ///
    /// Metadata consumers use this for `scene.json`; the same table and range
    /// validation as full extraction is applied before any payload is returned.
    public func data(
        forEntryNamed requestedPath: String,
        in packageURL: URL
    ) throws -> Data? {
        let archive = try readArchive(at: packageURL)
        let normalizedRequest = requestedPath
            .replacingOccurrences(of: "\\", with: "/")
            .lowercased(with: Locale(identifier: "en_US_POSIX"))
        guard let entry = archive.entries.first(where: {
            $0.path.replacingOccurrences(of: "\\", with: "/")
                .lowercased(with: Locale(identifier: "en_US_POSIX")) == normalizedRequest
        }) else {
            return nil
        }

        let start = archive.contentBase + Int(entry.offset)
        let end = start + Int(entry.length)
        return archive.data.subdata(in: start ..< end)
    }

    /// Inspect a private snapshot once, including the names of opaque assets.
    /// Never decompress or allocate unbounded metadata for sharing.
    func inspectForSharing(_ package: URL, visit: (String, Data?) throws -> Void) throws {
        let archive = try readArchive(at: package, editing: true)
        var budget = 64 * 1024 * 1024
        for entry in archive.entries {
            try Task.checkCancellation()
            let name = entry.path.replacingOccurrences(of: "\\", with: "/")
            var metadata: Data?
            if ["json", "js", "frag", "vert", "glsl", "h"].contains((name as NSString).pathExtension.lowercased()) {
                let start = archive.contentBase + Int(entry.offset)
                budget -= Int(entry.length)
                guard budget >= 0, entry.length <= 16_777_216 else {
                    throw ScenePackageError.malformedPackage("oversized Scene metadata")
                }
                metadata = archive.data.subdata(in: start..<(start + Int(entry.length)))
            }
            try visit(name, metadata)
        }
    }

    /// A packed Scene stays packed. Read only the editable JSON and locate its
    /// two table fields so a private clone can retain every opaque asset.
    struct EditableEntry: Sendable {
        let json: Data
        let tableOffset: UInt64
        let payloadOffset: UInt64
        let relativeOffset: UInt32
    }

    func editableEntry(named path: String, in package: URL) throws -> EditableEntry {
        let archive = try readArchive(at: package, editing: true)
        var seen = Set<String>()
        var match: (ScenePackageEntry, Int)?
        var cursor = 16 // length-prefixed eight-byte version and entry count
        var assetEnd = 0
        for entry in archive.entries {
            _ = try safeOutputURL(for: entry.path, under: package.deletingLastPathComponent())
            let key = entry.path.replacingOccurrences(of: "\\", with: "/").lowercased()
            guard !key.contains("//"), !key.hasSuffix("/"), seen.insert(key).inserted else {
                throw ScenePackageError.unsafeEntryPath(entry.path)
            }
            cursor += 4 + entry.path.utf8.count
            if key == path.lowercased() {
                match = (entry, cursor)
            } else {
                assetEnd = max(assetEnd, Int(entry.offset) + Int(entry.length))
            }
            cursor += 8
        }
        guard let (entry, offset) = match, cursor == archive.contentBase,
              (1...16_777_216).contains(entry.length) else {
            throw ScenePackageError.malformedPackage("missing or oversized Scene JSON")
        }
        let start = archive.contentBase + Int(entry.offset)
        // Reuse the tail on subsequent edits. Never truncate another entry.
        let target = start + Int(entry.length) == archive.data.count && assetEnd <= Int(entry.offset)
            ? start : archive.data.count
        guard let relative = UInt32(exactly: target - archive.contentBase) else {
            throw ScenePackageError.malformedPackage("package too large to edit")
        }
        return EditableEntry(json: archive.data.subdata(in: start ..< start + Int(entry.length)),
                             tableOffset: UInt64(offset), payloadOffset: UInt64(target), relativeOffset: relative)
    }

    @discardableResult
    public func extract(
        packageURL: URL,
        to destinationDirectoryURL: URL,
        overwrite: Bool = false
    ) throws -> [URL] {
        let archive = try readArchive(at: packageURL)
        let fileManager = FileManager.default
        let requestedDestination = destinationDirectoryURL.standardizedFileURL
        try fileManager.createDirectory(
            at: requestedDestination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let destination = requestedDestination.deletingLastPathComponent()
            .resolvingSymlinksInPath()
            .appendingPathComponent(requestedDestination.lastPathComponent, isDirectory: true)

        var destinationIsDirectory: ObjCBool = false
        let destinationExists = fileManager.fileExists(
            atPath: destination.path,
            isDirectory: &destinationIsDirectory
        )
        if destinationExists {
            let values = try destination.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
            ])
            guard destinationIsDirectory.boolValue,
                  values.isDirectory == true,
                  values.isSymbolicLink != true else {
                throw ScenePackageError.unsafeDestination(destination.path)
            }
            if !overwrite {
                let contents = try fileManager.contentsOfDirectory(atPath: destination.path)
                guard contents.isEmpty else {
                    throw ScenePackageError.outputAlreadyExists(destination.path)
                }
            }
        }

        let stagingDirectory = destination.deletingLastPathComponent().appendingPathComponent(
            ".\(destination.lastPathComponent).keira-staging-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(
            at: stagingDirectory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        var installed = false
        defer {
            if !installed {
                try? fileManager.removeItem(at: stagingDirectory)
            }
        }

        var outputURLs: [URL] = []
        var canonicalPaths = Set<String>()

        for entry in archive.entries {
            _ = try safeOutputURL(for: entry.path, under: stagingDirectory)
            let canonicalPath = entry.path
                .replacingOccurrences(of: "\\", with: "/")
                .split(separator: "/", omittingEmptySubsequences: true)
                .joined(separator: "/")
                .precomposedStringWithCanonicalMapping
                .lowercased(with: Locale(identifier: "en_US_POSIX"))
            guard canonicalPaths.insert(canonicalPath).inserted else {
                throw ScenePackageError.duplicateEntryPath(entry.path)
            }
            outputURLs.append(try safeOutputURL(for: entry.path, under: destination))
        }

        for entry in archive.entries {
            let outputURL = try safeOutputURL(for: entry.path, under: stagingDirectory)
            try fileManager.createDirectory(
                at: outputURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            let start = archive.contentBase + Int(entry.offset)
            let end = start + Int(entry.length)
            let payload = archive.data.subdata(in: start ..< end)
            try payload.write(to: outputURL, options: .atomic)
        }

        do {
            if destinationExists {
                let result = stagingDirectory.path.withCString { stagingPath in
                    destination.path.withCString { destinationPath in
                        renamex_np(stagingPath, destinationPath, UInt32(RENAME_SWAP))
                    }
                }
                guard result == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                // The previous destination now occupies the staging path.
                installed = true
                do {
                    try fileManager.removeItem(at: stagingDirectory)
                } catch {
                    throw ScenePackageError.unsafeDestination(
                        "The new extraction was installed, but the previous folder could not be removed at \(stagingDirectory.path): \(error.localizedDescription)"
                    )
                }
            } else {
                try fileManager.moveItem(at: stagingDirectory, to: destination)
                installed = true
            }
        } catch let error as ScenePackageError {
            throw error
        } catch {
            throw ScenePackageError.unsafeDestination(error.localizedDescription)
        }

        return outputURLs
    }

    private func readArchive(at packageURL: URL, editing: Bool = false) throws -> Archive {
        let data: Data
        do {
            data = try Data(contentsOf: packageURL, options: [.mappedIfSafe])
        } catch {
            throw ScenePackageError.unreadablePackage(error.localizedDescription)
        }

        var cursor = Cursor(data: data)
        let version = try cursor.readString(label: "version")
        guard Self.isSupportedVersion(version) else {
            throw ScenePackageError.unsupportedVersion(version)
        }

        let entryCount = try cursor.readUInt32(label: "file count")
        guard entryCount <= 100_000 else {
            throw ScenePackageError.malformedPackage("file count exceeds the safety limit")
        }

        var entries: [ScenePackageEntry] = []
        entries.reserveCapacity(Int(entryCount))
        for _ in 0 ..< entryCount {
            let path = try cursor.readString(label: "entry path")
            if editing && (path.utf8.count > 1023 || cursor.offset > 16_777_216) {
                throw ScenePackageError.malformedPackage("oversized package table")
            }
            let offset = try cursor.readUInt32(label: "entry offset")
            let length = try cursor.readUInt32(label: "entry length")
            entries.append(ScenePackageEntry(path: path, offset: offset, length: length))
        }

        let contentBase = cursor.offset
        let availableContentLength = data.count - contentBase
        for entry in entries {
            let (endOffset, overflow) = UInt64(entry.offset)
                .addingReportingOverflow(UInt64(entry.length))
            guard !overflow, endOffset <= UInt64(availableContentLength) else {
                throw ScenePackageError.malformedPackage(
                    "entry \(entry.path) points outside the package"
                )
            }
        }

        return Archive(data: data, entries: entries, contentBase: contentBase)
    }

    private static func isSupportedVersion(_ version: String) -> Bool {
        guard version.utf8.count == 8, version.hasPrefix("PKGV"), version.utf8.suffix(4).allSatisfy({ (48...57).contains($0) }),
              let number = Int(version.suffix(4)) else { return false }
        return (1 ... 25).contains(number)
    }

    private func safeOutputURL(for untrustedPath: String, under destination: URL) throws -> URL {
        guard !untrustedPath.isEmpty, !untrustedPath.contains("\0") else {
            throw ScenePackageError.unsafeEntryPath(untrustedPath)
        }

        let normalized = untrustedPath.replacingOccurrences(of: "\\", with: "/")
        guard !normalized.hasPrefix("/"), !normalized.hasPrefix("//"),
              !normalized.contains("://") else {
            throw ScenePackageError.unsafeEntryPath(untrustedPath)
        }

        let components = normalized.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty,
              components.allSatisfy({ $0 != "." && $0 != ".." && !$0.contains(":") }) else {
            throw ScenePackageError.unsafeEntryPath(untrustedPath)
        }

        var outputURL = destination
        for component in components {
            outputURL.appendPathComponent(String(component), isDirectory: false)
        }
        outputURL = outputURL.standardizedFileURL

        let rootPath = destination.standardizedFileURL.path
        guard outputURL.path.hasPrefix(rootPath + "/") else {
            throw ScenePackageError.unsafeEntryPath(untrustedPath)
        }
        return outputURL
    }
}

private extension ScenePackageExtractor {
    struct Archive {
        let data: Data
        let entries: [ScenePackageEntry]
        let contentBase: Int
    }

    struct Cursor {
        let data: Data
        private(set) var offset = 0

        mutating func readUInt32(label: String) throws -> UInt32 {
            guard offset >= 0, offset <= data.count, data.count - offset >= 4 else {
                throw ScenePackageError.malformedPackage("truncated \(label)")
            }
            let value = data[offset ..< offset + 4].enumerated().reduce(UInt32(0)) { result, pair in
                result | (UInt32(pair.element) << UInt32(pair.offset * 8))
            }
            offset += 4
            return value
        }

        mutating func readString(label: String) throws -> String {
            let byteCount = try readUInt32(label: "\(label) length")
            guard byteCount <= 1_048_576 else {
                throw ScenePackageError.malformedPackage("\(label) exceeds the safety limit")
            }

            let count = Int(byteCount)
            guard offset >= 0, offset <= data.count, count <= data.count - offset else {
                throw ScenePackageError.malformedPackage("truncated \(label)")
            }
            let bytes = data[offset ..< offset + count]
            offset += count

            guard let value = String(data: bytes, encoding: .utf8) else {
                throw ScenePackageError.malformedPackage("\(label) is not valid UTF-8")
            }
            return value
        }
    }
}
