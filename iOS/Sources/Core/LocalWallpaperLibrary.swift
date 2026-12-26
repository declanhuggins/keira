import Foundation

public struct LibraryScanResult: Sendable {
    public let projects: [WallpaperProject]
    public let rejectedItemCount: Int

    public init(projects: [WallpaperProject], rejectedItemCount: Int) {
        self.projects = projects
        self.rejectedItemCount = rejectedItemCount
    }
}

public enum LocalWallpaperLibraryError: Error, LocalizedError, Sendable {
    case unsafeRemovalTarget
    case removalFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsafeRemovalTarget:
            "Keira refused to delete a wallpaper outside its on-device library."
        case .removalFailed(let detail):
            "Keira could not delete the wallpaper: \(detail)"
        }
    }
}

public actor LocalWallpaperLibrary {
    private let roots: [URL]
    private let parser: ProjectParser
    private let fileManager = FileManager.default

    public init(root: URL, parser: ProjectParser = ProjectParser()) {
        roots = [root.standardizedFileURL]
        self.parser = parser
    }

    public init(roots: [URL], parser: ProjectParser = ProjectParser()) {
        var seen = Set<String>()
        self.roots = roots.compactMap { root in
            let normalized = root.standardizedFileURL
            return seen.insert(normalized.path).inserted ? normalized : nil
        }
        self.parser = parser
    }

    public func scan() -> LibraryScanResult {
        var projects: [WallpaperProject] = []
        var seenProjectIDs = Set<String>()
        var rejected = 0
        var remainingEntries = 100_000
        for root in roots where remainingEntries > 0 {
            guard let children = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            for child in children.prefix(remainingEntries) {
                remainingEntries -= 1
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else {
                    rejected += 1
                    continue
                }
                do {
                    let project = try parser.parse(directoryURL: child)
                    guard project.kind != .application, project.kind != .unknown else {
                        rejected += 1
                        continue
                    }
                    // Roots are priority ordered. A complete desktop snapshot therefore
                    // supersedes the standalone preview carrying the same Workshop ID.
                    if seenProjectIDs.insert(project.id).inserted {
                        projects.append(project)
                    }
                } catch {
                    rejected += 1
                }
            }
        }
        projects.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return LibraryScanResult(projects: projects, rejectedItemCount: rejected)
    }

    /// Removes every validated on-device rendition matching a visible project.
    /// Callers must supply a project produced by this library's parser;
    /// arbitrary paths, roots, nested paths, and symbolic-link targets are
    /// rejected. This prevents a lower-priority preview copy from reappearing
    /// immediately after its matching desktop rendition is deleted.
    public func remove(_ project: WallpaperProject) throws {
        let target = project.directoryURL.standardizedFileURL
        guard roots.contains(where: {
            target.deletingLastPathComponent().standardizedFileURL.path == $0.path
        }) else {
            throw LocalWallpaperLibraryError.unsafeRemovalTarget
        }
        do {
            try validateRemovalDirectory(target)
            let parsedTarget = try parser.parse(directoryURL: target)
            guard parsedTarget.id == project.id else {
                throw LocalWallpaperLibraryError.unsafeRemovalTarget
            }

            var removalTargets = [target.path: target]
            for root in roots {
                let rootValues = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
                    throw LocalWallpaperLibraryError.unsafeRemovalTarget
                }
                let children = try fileManager.contentsOfDirectory(
                    at: root,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                )
                for child in children.prefix(100_000) {
                    let candidate = child.standardizedFileURL
                    guard candidate.path != target.path,
                          let parsed = try? parser.parse(directoryURL: candidate),
                          parsed.id == project.id else { continue }
                    try validateRemovalDirectory(candidate)
                    removalTargets[candidate.path] = candidate
                }
            }

            for candidate in removalTargets.values {
                try fileManager.removeItem(at: candidate)
            }
        } catch let error as LocalWallpaperLibraryError {
            throw error
        } catch {
            throw LocalWallpaperLibraryError.removalFailed(error.localizedDescription)
        }
    }

    private func validateRemovalDirectory(_ target: URL) throws {
        guard roots.contains(where: {
            target.deletingLastPathComponent().standardizedFileURL.path == $0.path
        }) else {
            throw LocalWallpaperLibraryError.unsafeRemovalTarget
        }
        let values = try target.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw LocalWallpaperLibraryError.unsafeRemovalTarget
        }
    }
}
