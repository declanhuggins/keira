import Foundation

/// Adapts Apple wallpaper assets into Keira's existing image/video project
/// model. Local assets remain in place; catalog aerials stream only when played.
struct MacOSWallpaperLibrary: Sendable {
    struct Roots: Sendable {
        let desktopPictures: URL
        let idleAssets: URL
        let additionalMedia: [URL]
        let aerialExtensionResources: URL?
        let desktopPictureCatalog: URL?

        init(
            desktopPictures: URL,
            idleAssets: URL,
            additionalMedia: [URL],
            aerialExtensionResources: URL? = nil,
            desktopPictureCatalog: URL? = nil
        ) {
            self.desktopPictures = desktopPictures
            self.idleAssets = idleAssets
            self.additionalMedia = additionalMedia
            self.aerialExtensionResources = aerialExtensionResources
            self.desktopPictureCatalog = desktopPictureCatalog
        }

        static let system = Roots(
            desktopPictures: URL(
                fileURLWithPath: "/System/Library/Desktop Pictures",
                isDirectory: true
            ),
            idleAssets: URL(
                fileURLWithPath: "/Library/Application Support/com.apple.idleassetsd",
                isDirectory: true
            ),
            additionalMedia: [
                URL(
                    fileURLWithPath: "/Library/Application Support/com.apple.MobileAsset/DesktopPicture",
                    isDirectory: true
                ),
                URL(
                    fileURLWithPath: "/Library/Application Support/com.apple.MobileAsset/TVIdleScreen",
                    isDirectory: true
                ),
            ],
            aerialExtensionResources: URL(
                fileURLWithPath: "/System/Library/ExtensionKit/Extensions/WallpaperAerialsExtension.appex/Contents/Resources",
                isDirectory: true
            ),
            desktopPictureCatalog: URL(
                fileURLWithPath: "/System/Library/AssetsV2/com_apple_MobileAsset_DesktopPicture/com_apple_MobileAsset_DesktopPicture.xml",
                isDirectory: false
            )
        )
    }

    private struct CatalogMetadata: Sendable {
        var title: String?
        var tags: Set<String> = []
    }

    private struct AerialCatalog: Decodable {
        let assets: [AerialAsset]
        let categories: [AerialCategory]
    }

    private struct AerialAsset: Decodable {
        struct Variant: Decodable {
            let appearance: String?
            let orientation: String?
        }

        let id: String
        let accessibilityLabel: String?
        let localizedNameKey: String?
        let shotID: String?
        let categories: [String]
        let subcategories: [String]
        let videoURL: URL
        let variant: Variant?

        enum CodingKeys: String, CodingKey {
            case id
            case accessibilityLabel
            case localizedNameKey
            case shotID
            case categories
            case subcategories
            case videoURL = "url-4K-SDR-240FPS"
            case variant
        }
    }

    private struct AerialCategory: Decodable {
        struct Subcategory: Decodable {
            let id: String
            let localizedNameKey: String?
        }

        let id: String
        let localizedNameKey: String?
        let subcategories: [Subcategory]
    }

    private struct DesktopPictureDescriptor: Decodable {
        let mobileAssetID: String
        let thumbnailPath: String
        let isDynamic: Bool?
        let isSolar: Bool?
        let width: Int?
        let height: Int?
    }

    private struct DesktopPictureAsset {
        let id: String
        let downloadURL: URL
        let downloadSize: Int64?
    }

    private static let imageExtensions: Set<String> = ["heic", "heif", "jpg", "jpeg", "png", "tif", "tiff"]
    private static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]
    private static let maximumCatalogBytes = 8 * 1_024 * 1_024
    private static let maximumCatalogNodes = 25_000

    let roots: Roots

    init(roots: Roots = .system) {
        self.roots = roots
    }

    func discover() -> [WallpaperProject] {
        var projectsByID: [String: WallpaperProject] = [:]
        let catalog = catalogMetadata(in: roots.idleAssets)
        let searchRoots = [roots.desktopPictures]
            + [roots.idleAssets.appendingPathComponent("Customer", isDirectory: true)]
            + roots.additionalMedia
        let discoveredMedia = searchRoots.flatMap(mediaFiles)

        let desktopPictureProjects = desktopPictureProjects(installedMedia: discoveredMedia)
        let describedLocalPaths = Set(desktopPictureProjects.compactMap { project in
            project.entryURL?.isFileURL == true
                ? project.entryURL?.standardizedFileURL.resolvingSymlinksInPath().path
                : nil
        })
        for project in desktopPictureProjects {
            projectsByID[project.id] = project
        }

        for fileURL in discoveredMedia {
            let canonicalURL = fileURL.standardizedFileURL.resolvingSymlinksInPath()
            guard !describedLocalPaths.contains(canonicalURL.path),
                  let project = project(
                    for: canonicalURL,
                    catalog: catalog
                  ) else { continue }
            projectsByID[project.id] = project
        }

        for project in aerialCatalogProjects() {
            projectsByID[project.id] = project
        }

        return projectsByID.values.sorted {
            let titleOrder = $0.title.localizedStandardCompare($1.title)
            return titleOrder == .orderedSame ? $0.id < $1.id : titleOrder == .orderedAscending
        }
    }

    private func desktopPictureProjects(installedMedia: [URL]) -> [WallpaperProject] {
        let fileManager = FileManager.default
        let descriptorURLs = (try? fileManager.contentsOfDirectory(
            at: roots.desktopPictures,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ))?.filter { $0.pathExtension.lowercased() == "madesktop" } ?? []
        guard !descriptorURLs.isEmpty else { return [] }

        let assetsByID = desktopPictureAssets()
        var installedMediaByStem: [String: URL] = [:]
        for mediaURL in installedMedia where Self.imageExtensions.contains(
            mediaURL.pathExtension.lowercased()
        ) {
            installedMediaByStem[
                mediaURL.deletingPathExtension().lastPathComponent.lowercased(),
                default: mediaURL
            ] = installedMediaByStem[
                mediaURL.deletingPathExtension().lastPathComponent.lowercased()
            ] ?? mediaURL
        }

        return descriptorURLs.compactMap { descriptorURL in
            guard Self.isRegularNonSymlinkFile(descriptorURL),
                  let data = try? Data(contentsOf: descriptorURL),
                  data.count <= 128 * 1_024,
                  let descriptor = try? PropertyListDecoder().decode(
                    DesktopPictureDescriptor.self,
                    from: data
                  ) else { return nil }
            let assetID = descriptor.mobileAssetID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !assetID.isEmpty else { return nil }

            let previewCandidate = URL(fileURLWithPath: descriptor.thumbnailPath)
                .standardizedFileURL.resolvingSymlinksInPath()
            let desktopRoot = roots.desktopPictures.standardizedFileURL.resolvingSymlinksInPath()
            guard previewCandidate.isFileURL,
                  Self.isContained(previewCandidate, in: desktopRoot),
                  Self.isRegularNonSymlinkFile(previewCandidate) else { return nil }

            let localEntryURL = installedMediaByStem[assetID.lowercased()]
            let remoteAsset = assetsByID[assetID.lowercased()]
            guard let entryURL = localEntryURL ?? remoteAsset?.downloadURL else { return nil }

            var tags: Set<String> = ["Apple", "Image", "macOS", "Pictures"]
            tags.formUnion(Self.inferredTags(for: descriptorURL, kind: .image))
            if descriptor.isDynamic == true { tags.insert("Dynamic") }
            if descriptor.isSolar == true { tags.insert("Solar") }
            let orderedTags = tags.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            return WallpaperProject(
                id: "macos-picture:\(Self.stableIdentifier(assetID))",
                directoryURL: roots.desktopPictures,
                title: descriptorURL.deletingPathExtension().lastPathComponent,
                description: localEntryURL == nil
                    ? "Included with macOS. Keira downloads Apple's full-resolution picture when first applied. \(orderedTags.joined(separator: ", "))."
                    : "Included with macOS. \(orderedTags.joined(separator: ", ")).",
                kind: .image,
                entryURL: entryURL,
                previewURL: previewCandidate,
                fileSize: localEntryURL.flatMap {
                    (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                } ?? remoteAsset?.downloadSize,
                contentRating: .everyone,
                tags: orderedTags,
                sourceHint: .macOS
            )
        }
    }

    private func desktopPictureAssets() -> [String: DesktopPictureAsset] {
        guard let catalogURL = roots.desktopPictureCatalog,
              Self.isRegularNonSymlinkFile(catalogURL),
              let size = try? catalogURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= Self.maximumCatalogBytes,
              let data = try? Data(contentsOf: catalogURL),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any],
              let assets = root["Assets"] as? [[String: Any]] else { return [:] }

        var result: [String: DesktopPictureAsset] = [:]
        for asset in assets.prefix(Self.maximumCatalogNodes) {
            guard let id = asset["DesktopPictureID"] as? String,
                  let base = asset["__BaseURL"] as? String,
                  let relative = asset["__RelativePath"] as? String,
                  let baseURL = URL(string: base),
                  let downloadURL = URL(string: relative, relativeTo: baseURL)?.absoluteURL,
                  AppleDesktopPictureSourcePolicy.allows(downloadURL) else { continue }
            let downloadSize = (asset["_DownloadSize"] as? NSNumber)?.int64Value
            result[id.lowercased()] = DesktopPictureAsset(
                id: id,
                downloadURL: downloadURL,
                downloadSize: downloadSize
            )
        }
        return result
    }

    private func aerialCatalogProjects() -> [WallpaperProject] {
        guard let resources = roots.aerialExtensionResources,
              let rootValues = try? resources.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
              ]), rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
            return []
        }
        let canonicalResources = resources.standardizedFileURL.resolvingSymlinksInPath()
        let catalogURL = canonicalResources.appendingPathComponent("entries.json")
        guard Self.isRegularNonSymlinkFile(catalogURL),
              let size = (try? catalogURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
              size <= Self.maximumCatalogBytes,
              let data = try? Data(contentsOf: catalogURL),
              let catalog = try? JSONDecoder().decode(AerialCatalog.self, from: data) else {
            return []
        }

        let categoryTags = Dictionary(uniqueKeysWithValues: catalog.categories.map {
            ($0.id, Self.aerialCategoryTags(for: $0.localizedNameKey ?? $0.id))
        })
        let subcategoryTags = Dictionary(uniqueKeysWithValues: catalog.categories.flatMap {
            $0.subcategories.compactMap { subcategory -> (String, String)? in
                guard let label = Self.aerialMetadataLabel(subcategory.localizedNameKey) else {
                    return nil
                }
                return (subcategory.id, label)
            }
        })

        return catalog.assets.compactMap { asset in
            guard asset.variant?.orientation?.lowercased() != "portrait",
                  AppleAerialVideoSourcePolicy.allows(asset.videoURL) else {
                return nil
            }
            let previewCandidates = [
                canonicalResources.appendingPathComponent("\(asset.id).png"),
                roots.idleAssets.appendingPathComponent("snapshots/asset-preview-\(asset.id).jpg"),
            ]
            let allowedPreviewRoots = [canonicalResources, roots.idleAssets]
                .map { $0.standardizedFileURL.resolvingSymlinksInPath() }
            guard let previewURL = previewCandidates.first(where: { candidate in
                guard Self.isRegularNonSymlinkFile(candidate) else { return false }
                let canonical = candidate.standardizedFileURL.resolvingSymlinksInPath()
                return allowedPreviewRoots.contains { Self.isContained(canonical, in: $0) }
            }) else {
                return nil
            }

            var tags: Set<String> = ["Aerial", "Apple", "Dynamic", "macOS"]
            for categoryID in asset.categories {
                tags.formUnion(categoryTags[categoryID] ?? [])
            }
            for subcategoryID in asset.subcategories {
                if let label = subcategoryTags[subcategoryID], !label.isEmpty {
                    tags.insert(label)
                }
            }
            let title = Self.aerialTitle(for: asset)
            let orderedTags = tags.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            return WallpaperProject(
                id: "macos-aerial:\(asset.id.lowercased())",
                directoryURL: canonicalResources,
                title: title,
                description: "Included with macOS. Full 4K Aerial video; streams for desktop playback and is cached on demand for Lock Screen use. \(orderedTags.joined(separator: ", ")).",
                kind: .video,
                entryURL: asset.videoURL,
                previewURL: previewURL,
                contentRating: .everyone,
                tags: orderedTags,
                sourceHint: .macOS
            )
        }
    }

    private func mediaFiles(in suppliedRoot: URL) -> [URL] {
        let fileManager = FileManager.default
        guard let rootValues = try? suppliedRoot.resourceValues(forKeys: [
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ]), rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
            return []
        }

        let root = suppliedRoot.standardizedFileURL.resolvingSymlinksInPath()
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else { return [] }

        var files: [URL] = []
        for case let candidate as URL in enumerator {
            let relativeComponents = Array(candidate.pathComponents.dropFirst(root.pathComponents.count))
            if relativeComponents.contains(".thumbnails") || relativeComponents.contains("snapshots") {
                if (try? candidate.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            if candidate.deletingPathExtension().lastPathComponent.localizedCaseInsensitiveContains("portrait") {
                continue
            }
            let stem = candidate.deletingPathExtension().lastPathComponent.lowercased()
            if stem.hasSuffix(" thumbnail") || stem.hasSuffix(" thumbnail@2x") {
                continue
            }
            let ext = candidate.pathExtension.lowercased()
            guard Self.imageExtensions.contains(ext) || Self.videoExtensions.contains(ext),
                  let values = try? candidate.resourceValues(forKeys: [
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                  ]), values.isRegularFile == true, values.isSymbolicLink != true else {
                continue
            }
            let canonical = candidate.standardizedFileURL.resolvingSymlinksInPath()
            guard Self.isContained(canonical, in: root) else { continue }
            files.append(canonical)
        }
        return files
    }

    private func project(
        for fileURL: URL,
        catalog: [String: CatalogMetadata]
    ) -> WallpaperProject? {
        let ext = fileURL.pathExtension.lowercased()
        let kind: WallpaperKind
        if Self.imageExtensions.contains(ext) {
            kind = .image
        } else if Self.videoExtensions.contains(ext) {
            kind = .video
        } else {
            return nil
        }

        let identifier = fileURL.deletingPathExtension().lastPathComponent
        let metadata = catalog[identifier.lowercased()]
        let fallbackTitle = Self.isUUID(identifier)
            ? "macOS Aerial \(identifier.prefix(8))"
            : (kind == .image ? identifier : Self.humanized(identifier))
        let cleanedTitle = metadata?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = if let cleanedTitle, !cleanedTitle.isEmpty {
            cleanedTitle
        } else {
            fallbackTitle
        }
        var tags = metadata?.tags ?? []
        tags.formUnion(Self.inferredTags(for: fileURL, kind: kind))
        if kind == .image, let picture = AppleDynamicPicture.read(fileURL) {
            tags.insert("Dynamic")
            if picture.timed { tags.insert(picture.solar ? "Solar" : "Time of Day") }
        }
        let orderedTags = tags.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?
            .int64Value

        return WallpaperProject(
            id: "macos:\(fileURL.path)",
            directoryURL: fileURL.deletingLastPathComponent(),
            title: title,
            description: "Included with macOS. \(orderedTags.joined(separator: ", ")).",
            kind: kind,
            entryURL: fileURL,
            previewURL: previewURL(for: fileURL, kind: kind),
            fileSize: size,
            contentRating: .everyone,
            tags: orderedTags,
            sourceHint: .macOS
        )
    }

    private func previewURL(for fileURL: URL, kind: WallpaperKind) -> URL? {
        guard kind == .video else { return fileURL }
        let parent = fileURL.deletingLastPathComponent()
        let stem = fileURL.deletingPathExtension().lastPathComponent
        let candidates = [
            parent.appendingPathComponent("\(stem) Thumbnail@2x.png"),
            parent.appendingPathComponent("\(stem) Thumbnail.png"),
            roots.idleAssets.appendingPathComponent("snapshots/asset-preview-\(stem).jpg"),
        ]
        return candidates.first(where: Self.isRegularNonSymlinkFile)
    }

    private func catalogMetadata(in root: URL) -> [String: CatalogMetadata] {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else { return [:] }

        var result: [String: CatalogMetadata] = [:]
        var catalogCount = 0
        for case let url as URL in enumerator {
            guard catalogCount < 12 else { break }
            let name = url.lastPathComponent.lowercased()
            guard name == "entries.json" || name == "manifest.json" || name == "assets.json" else {
                continue
            }
            guard let values = try? url.resourceValues(forKeys: [
                .isRegularFileKey,
                .fileSizeKey,
                .isSymbolicLinkKey,
            ]), values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size <= Self.maximumCatalogBytes,
                  let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) else { continue }
            catalogCount += 1
            var remainingNodes = Self.maximumCatalogNodes
            Self.collectCatalogMetadata(object, inheritedTags: [], into: &result, remaining: &remainingNodes)
        }
        return result
    }

    private static func collectCatalogMetadata(
        _ value: Any,
        inheritedTags: Set<String>,
        into result: inout [String: CatalogMetadata],
        remaining: inout Int
    ) {
        guard remaining > 0 else { return }
        remaining -= 1
        if let array = value as? [Any] {
            for child in array {
                collectCatalogMetadata(child, inheritedTags: inheritedTags, into: &result, remaining: &remaining)
            }
            return
        }
        guard let dictionary = value as? [String: Any] else { return }

        var tags = inheritedTags
        for key in ["category", "subcategory", "collection", "group", "type"] {
            if let tag = localizedString(dictionary[key]), !tag.isEmpty {
                tags.insert(humanized(tag))
            }
        }
        let title = ["accessibilityLabel", "localizedName", "title", "name"]
            .lazy.compactMap { localizedString(dictionary[$0]) }.first
        var identifiers = ["id", "assetID", "identifier", "uuid"]
            .compactMap { localizedString(dictionary[$0]) }
        for key in ["url", "downloadURL", "path"] {
            if let value = localizedString(dictionary[key]),
               let component = URL(string: value)?.deletingPathExtension().lastPathComponent,
               !component.isEmpty {
                identifiers.append(component)
            }
        }
        for identifier in identifiers {
            let key = identifier.lowercased()
            var metadata = result[key] ?? CatalogMetadata()
            metadata.title = metadata.title ?? title
            metadata.tags.formUnion(tags)
            result[key] = metadata
        }
        for child in dictionary.values {
            collectCatalogMetadata(child, inheritedTags: tags, into: &result, remaining: &remaining)
        }
    }

    private static func localizedString(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        guard let values = value as? [String: Any] else { return nil }
        for key in ["en", "en_US", "en-GB", "Base"] {
            if let value = values[key] as? String { return value }
        }
        return values.values.compactMap { $0 as? String }.first
    }

    private static func inferredTags(for url: URL, kind: WallpaperKind) -> Set<String> {
        let text = url.path.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        var tags: Set<String> = ["Apple", "macOS"]
        tags.insert(kind == .video ? "Dynamic" : "Pictures")
        let groups: [(String, [String])] = [
            ("Cityscape", ["city", "cityscape", "downtown", "skyline"]),
            ("Underwater", ["underwater", "ocean", "sea ", "coral", "jellyfish", "shark"]),
            ("Earth", ["earth", "moon", "space", "galaxy", "aurora", "aerial"]),
            ("Landscape", ["landscape", "mountain", "desert", "beach", "lake", "forest", "valley", "canyon", "waterfall", "coast", "sonoma", "ventura", "monterey", "big sur", "catalina"]),
            ("Mac", ["mac ", "macos", "imac", "hello", "radial", "grid", "motion", "light stream", "chroma", "studio color"]),
        ]
        for (tag, keywords) in groups where keywords.contains(where: text.contains) {
            tags.insert(tag)
        }
        return tags
    }

    private static func aerialTitle(for asset: AerialAsset) -> String {
        if let label = asset.accessibilityLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
           !label.isEmpty {
            if label.caseInsensitiveCompare("macOS") == .orderedSame,
               let appearance = asset.variant?.appearance, !appearance.isEmpty {
                return "macOS \(humanized(appearance))"
            }
            return label
        }
        if let label = aerialMetadataLabel(asset.localizedNameKey) {
            return label
        }
        if let shotID = asset.shotID, !shotID.isEmpty {
            return humanized(shotID)
        }
        return "macOS Aerial \(asset.id.prefix(8))"
    }

    private static func aerialCategoryTags(for value: String) -> Set<String> {
        let normalized = value.lowercased()
        if normalized.contains("dynamic") { return ["Dynamic"] }
        if normalized.contains("landscape") { return ["Landscape"] }
        if normalized.contains("cities") || normalized.contains("city") { return ["Cityscape"] }
        if normalized.contains("underwater") { return ["Underwater"] }
        if normalized.contains("space") { return ["Earth", "Space"] }
        if normalized.contains("mac") { return ["Mac"] }
        return aerialMetadataLabel(value).map { [$0] } ?? []
    }

    private static func aerialMetadataLabel(_ value: String?) -> String? {
        guard var value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        for prefix in [
            "AerialSubcategoryDescription",
            "AerialSubcategoryCities",
            "AerialSubcategory",
            "AerialCategory",
        ] where value.hasPrefix(prefix) {
            value.removeFirst(prefix.count)
            break
        }
        let spaced = value.replacingOccurrences(
            of: "([a-z0-9])([A-Z])",
            with: "$1 $2",
            options: .regularExpression
        )
        let label = humanized(spaced).trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? nil : label
    }

    private static func humanized(_ value: String) -> String {
        value.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(separator: " ")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    private static func isUUID(_ value: String) -> Bool {
        UUID(uuidString: value) != nil
    }

    private static func stableIdentifier(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .unicodeScalars
            .map { scalar in
                CharacterSet.alphanumerics.contains(scalar) ? String(scalar) : "-"
            }
            .joined()
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
            .lowercased()
    }

    private static func isRegularNonSymlinkFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    private static func isContained(_ candidate: URL, in root: URL) -> Bool {
        candidate.pathComponents.starts(with: root.pathComponents)
    }
}
