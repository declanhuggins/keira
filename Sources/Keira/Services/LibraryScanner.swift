import Foundation

struct LibraryScanResult: Sendable {
    let projects: [WallpaperProject]
    let warnings: [String]
}

struct LibraryScanner: Sendable {
    /// Unchanged projects are reparsed periodically as a bounded fallback for
    /// nested in-place payload edits, which do not necessarily update the
    /// project directory's modification date.
    static let defaultCacheValidityInterval: TimeInterval = 30 * 60

    private let projectLoader: @Sendable (URL) throws -> WallpaperProject
    private let metadataCache: LibraryProjectMetadataCache

    init(
        cacheValidityInterval: TimeInterval = Self.defaultCacheValidityInterval,
        currentTime: @escaping @Sendable () -> TimeInterval = {
            ProcessInfo.processInfo.systemUptime
        },
        projectLoader: @escaping @Sendable (URL) throws -> WallpaperProject = { directory in
            try ProjectParser().parse(directoryURL: directory)
        }
    ) {
        self.projectLoader = projectLoader
        metadataCache = LibraryProjectMetadataCache(
            validityInterval: cacheValidityInterval,
            currentTime: currentTime
        )
    }

    func scan(
        workshopContentDirectories: [URL],
        customRoots: [URL],
        bundledProjectDirectory: URL?
    ) -> LibraryScanResult {
        // Automatically discovered Steam roots need an authoritative Workshop
        // ledger so an in-progress download cannot enter the library. Explicit
        // custom/import roots are different: the user may have copied a bare
        // `content/431960` directory from another machine, where that Steam
        // ledger is intentionally absent. Keep both discovery paths so an
        // explicit root wins even when the locator also recognizes it as a
        // Steam-shaped content directory.
        let automaticProjectDirectories = discoverProjectDirectories(
            in: workshopContentDirectories,
            workshopLedgerPolicy: .required
        )
        let explicitProjectDirectories = discoverProjectDirectories(
            in: customRoots + [bundledProjectDirectory].compactMap { $0 },
            workshopLedgerPolicy: .whenPresent
        )
        var projectDirectoriesByPath: [String: URL] = [:]
        for directory in automaticProjectDirectories + explicitProjectDirectories {
            projectDirectoriesByPath[directory.path] = directory
        }
        let projectDirectories = projectDirectoriesByPath.values.sorted { $0.path < $1.path }
        var projectsByID: [String: WallpaperProject] = [:]
        var warnings: [String] = []

        for directory in projectDirectories {
            do {
                let project = try metadataCache.project(
                    for: directory,
                    loader: projectLoader
                )
                // Wallpaper Engine no longer exposes executable Application
                // wallpapers. Keep the parser case for defensive handling of
                // old manifests, but do not surface those projects in Keira's
                // current library.
                guard project.kind != .application else { continue }
                if projectsByID[project.id] == nil {
                    projectsByID[project.id] = project
                }
            } catch {
                warnings.append("\(directory.lastPathComponent): \(error.localizedDescription)")
            }
        }

        let projects = projectsByID.values.sorted {
            let titleOrder = $0.title.localizedStandardCompare($1.title)
            return titleOrder == .orderedSame ? $0.id < $1.id : titleOrder == .orderedAscending
        }
        return LibraryScanResult(projects: projects, warnings: warnings)
    }

    private func discoverProjectDirectories(
        in roots: [URL],
        workshopLedgerPolicy: WorkshopLedgerPolicy
    ) -> [URL] {
        let fileManager = FileManager.default
        var results: [String: URL] = [:]

        for suppliedRoot in roots {
            let root = suppliedRoot.standardizedFileURL.resolvingSymlinksInPath()
            let unresolvedCandidates = [
                root,
                root.appendingPathComponent("steamapps/workshop/content/431960", isDirectory: true),
                root.appendingPathComponent("workshop/content/431960", isDirectory: true),
                root.appendingPathComponent("content/431960", isDirectory: true),
            ]

            for unresolvedCandidate in unresolvedCandidates {
                guard let candidate = validatedDirectory(
                    unresolvedCandidate,
                    containedIn: root
                ) else { continue }

                if validatedProjectDirectory(candidate, containedIn: root) != nil {
                    results[candidate.path] = candidate
                    continue
                }

                guard let children = try? fileManager.contentsOfDirectory(
                    at: candidate,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }

                let completedSteamItemIDs = completedSteamItemIDs(
                    for: candidate,
                    policy: workshopLedgerPolicy
                )

                for child in children {
                    guard let canonicalChild = validatedDirectory(child, containedIn: root),
                          Self.isContained(canonicalChild, in: candidate) else { continue }
                    if let completedSteamItemIDs,
                       !completedSteamItemIDs.contains(child.lastPathComponent) {
                        continue
                    }
                    if validatedProjectDirectory(canonicalChild, containedIn: root) != nil {
                        results[canonicalChild.path] = canonicalChild
                    }
                }
            }
        }

        return results.values.sorted { $0.path < $1.path }
    }

    private enum WorkshopLedgerPolicy {
        /// Automatically located Steam libraries fail closed without a ledger.
        case required
        /// Explicit imports use a ledger when one exists, while copied bare
        /// `content/431960` folders remain usable without one.
        case whenPresent
    }

    func hasCompletedWorkshopItem(_ id: String, in directories: [URL]) -> Bool {
        guard WorkshopLinks(id) != nil else { return false }
        return directories.contains { root in
            let folder = root.appendingPathComponent(id, isDirectory: true)
            guard validatedProjectDirectory(folder, containedIn: root) != nil else { return false }
            return completedSteamItemIDs(for: root, policy: .required)?.contains(id) == true
        }
    }

    /// Returns nil for ordinary/imported folders and a (possibly empty)
    /// allowlist for a Steam `content/431960` directory. An existing but
    /// malformed or symlinked ledger always fails closed.
    private func completedSteamItemIDs(
        for candidate: URL,
        policy: WorkshopLedgerPolicy
    ) -> Set<String>? {
        guard candidate.lastPathComponent == SteamLibraryLocator.wallpaperEngineAppID,
              candidate.deletingLastPathComponent().lastPathComponent.caseInsensitiveCompare("content") == .orderedSame,
              candidate.deletingLastPathComponent().deletingLastPathComponent()
                .lastPathComponent.caseInsensitiveCompare("workshop") == .orderedSame else {
            return nil
        }

        let workshopDirectory = candidate.deletingLastPathComponent().deletingLastPathComponent()
        let manifestURL = workshopDirectory.appendingPathComponent(
            "appworkshop_\(SteamLibraryLocator.wallpaperEngineAppID).acf",
            isDirectory: false
        )
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: manifestURL.path) else {
            return policy == .required ? [] : nil
        }
        guard let values = try? manifestURL.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ]),
            values.isRegularFile == true,
            values.isSymbolicLink != true
        else { return [] }
        return (try? SteamWorkshopStateReader().read(manifestURL: manifestURL).completedItemIDs) ?? []
    }

    private func validatedDirectory(_ url: URL, containedIn root: URL) -> URL? {
        guard let values = try? url.resourceValues(forKeys: [
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ]),
            values.isDirectory == true,
            values.isSymbolicLink != true
        else { return nil }
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        return Self.isContained(canonical, in: root) ? canonical : nil
    }

    private func validatedProjectDirectory(_ directory: URL, containedIn root: URL) -> URL? {
        guard let canonicalDirectory = validatedDirectory(directory, containedIn: root) else {
            return nil
        }
        let manifestURL = canonicalDirectory.appendingPathComponent("project.json", isDirectory: false)
        guard let values = try? manifestURL.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ]),
            values.isRegularFile == true,
            values.isSymbolicLink != true,
            Self.isContained(manifestURL.resolvingSymlinksInPath(), in: canonicalDirectory)
        else { return nil }
        return canonicalDirectory
    }

    private static func isContained(_ candidate: URL, in root: URL) -> Bool {
        let rootComponents = root.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let candidateComponents = candidate.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        return candidateComponents.starts(with: rootComponents)
    }
}

/// A scanner is copied into each detached refresh task, so the cache is a
/// reference type intentionally shared by those copies. All mutable state is
/// protected by the lock; project parsing itself happens outside the lock so a
/// slow recursive size calculation cannot block unrelated cache reads.
private final class LibraryProjectMetadataCache: @unchecked Sendable {
    private struct Fingerprint: Equatable, Sendable {
        /// Exact manifest bytes ensure an edit is never hidden by coarse or
        /// deliberately preserved file timestamps.
        let manifestData: Data
        let directoryModificationDate: Date?
        let directoryFileNumber: UInt64?
    }

    private struct Entry: Sendable {
        let fingerprint: Fingerprint
        let project: WallpaperProject
        let cachedAt: TimeInterval
    }

    private let validityInterval: TimeInterval
    private let currentTime: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    init(
        validityInterval: TimeInterval,
        currentTime: @escaping @Sendable () -> TimeInterval
    ) {
        self.validityInterval = max(0, validityInterval)
        self.currentTime = currentTime
    }

    func project(
        for directoryURL: URL,
        loader: @Sendable (URL) throws -> WallpaperProject
    ) throws -> WallpaperProject {
        let directoryURL = directoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let key = directoryURL.path
        guard let fingerprint = Self.fingerprint(for: directoryURL) else {
            removeEntry(for: key)
            return try loader(directoryURL)
        }

        let now = currentTime()
        if let cached = freshEntry(for: key, fingerprint: fingerprint, now: now) {
            return cached.project
        }

        do {
            let project = try loader(directoryURL)
            // Do not cache a parse that raced an on-disk update. Returning it
            // is harmless for this scan, and the next refresh will reparse.
            if Self.fingerprint(for: directoryURL) == fingerprint {
                store(
                    Entry(fingerprint: fingerprint, project: project, cachedAt: now),
                    for: key
                )
            } else {
                removeEntry(for: key, matching: fingerprint)
            }
            return project
        } catch {
            // A changed or invalid manifest must not fall back to stale cached
            // metadata from an earlier successful scan.
            removeEntry(for: key, matching: fingerprint)
            throw error
        }
    }

    private func freshEntry(
        for key: String,
        fingerprint: Fingerprint,
        now: TimeInterval
    ) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key], entry.fingerprint == fingerprint else {
            return nil
        }
        let age = now - entry.cachedAt
        guard age >= 0, age < validityInterval else { return nil }
        return entry
    }

    private func store(_ entry: Entry, for key: String) {
        lock.lock()
        entries[key] = entry
        lock.unlock()
    }

    private func removeEntry(for key: String) {
        lock.lock()
        entries[key] = nil
        lock.unlock()
    }

    private func removeEntry(for key: String, matching fingerprint: Fingerprint) {
        lock.lock()
        if entries[key]?.fingerprint == fingerprint {
            entries[key] = nil
        }
        lock.unlock()
    }

    private static func fingerprint(for directoryURL: URL) -> Fingerprint? {
        let manifestURL = directoryURL.appendingPathComponent("project.json", isDirectory: false)
        // Read a stable byte snapshot. A retained memory mapping can observe
        // later in-place writes and would no longer be a valid fingerprint.
        guard let manifestData = try? Data(contentsOf: manifestURL),
              let attributes = try? FileManager.default.attributesOfItem(atPath: directoryURL.path) else {
            return nil
        }
        return Fingerprint(
            manifestData: manifestData,
            directoryModificationDate: attributes[.modificationDate] as? Date,
            directoryFileNumber: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        )
    }
}
