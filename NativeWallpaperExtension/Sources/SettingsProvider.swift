import AppKit
import Foundation

let keiraCurrentChoiceIdentifier = "com.keiraengine.keira.current"

/// Desktop and Idle must describe exactly the same non-removable choice.
func buildSettingsViewModelsXPC() async -> AnyObject? {
    let bundleID = Bundle.main.bundleIdentifier ?? "com.keiraengine.keira.wallpaper-extension"
    let models = await settingsViewModels(library: .shared, bundleID: bundleID)
    return remapToRealXPC(models)
}

func settingsViewModels(library: VideoLibrary, bundleID: String) async -> SettingsViewModels {
    guard let entry = library.refreshActiveSelectionEntry(),
          let thumbnailURL = await library.generateThumbnail(for: entry),
          let mediaURL = library.catalogMediaURL(for: entry)
    else { return pairedCatalog(groups: []) }

    let identifier = keiraCurrentChoiceIdentifier
    let provider = ChoiceProviderID(rawValue: bundleID)
    let thumbnail = Thumbnail.image(url: thumbnailURL)
    let choiceID = ChoiceID(
        id: identifier,
        descriptor: ChoiceIDDescriptor(
            provider: provider,
            identifier: identifier,
            files: [mediaURL],
            configuration: Data(entry.id.utf8),
        ),
    )

    let choiceDescriptor = ChoiceDescriptor(
        id: choiceID,
        provider: provider,
        identifier: identifier,
        name: "Keira",
        localizedDescription: "Current Keira wallpaper",
        thumbnail: thumbnail,
        isDownloaded: true,
        options: [],
    )

    let item = SettingsItem(
        id: choiceID,
        localizedName: "Keira",
        thumbnail: thumbnail,
        choice: choiceDescriptor,
        contentBadge: entry.kind == "image" ? .none : (entry.kind == "scene" ? .dynamic : .video),
        showInTopLevel: true,
        sortOrder: 0,
        disposability: .none,
    )

    let group = SettingsGroup(
        id: GroupID(id: "com.keiraengine.keira.live-wallpapers"),
        items: [item],
        localizedName: "Keira",
        disposability: .none,
        sortOrder: -100,
        sortID: GroupSortID(id: "com.apple.wallpaper.aerials"),
        allChoiceID: nil,
        shouldHideItemLabels: false,
        contextMenu: nil,
        thumbnail: nil,
    )

    return pairedCatalog(groups: [group])
}

private func pairedCatalog(groups: [SettingsGroup]) -> SettingsViewModels {
    let viewModel = SettingsViewModel(groups: groups, refreshPolicy: .default, isModificationDisabled: false)
    return SettingsViewModels(desktop: viewModel, screenSaver: viewModel)
}

func makeEmptyGroupsResponse() -> AnyObject? {
    remapToRealXPC(pairedCatalog(groups: []))
}

/// Archive via ShimViewModelsXPC, remap class name on unarchive to the real XPC type.
///
/// Secure coding cannot be required here: the whole point is to archive our own
/// `ShimViewModelsXPC` and decode it back as the private `WallpaperSettingsViewModelsXPC`
/// via `setClass(_:forClassName:)`, a substitution secure coding is designed to
/// forbid. This is safe because the archive is never persisted or received over
/// any boundary — it is produced and consumed in-process within this one function
/// from values we just constructed, so there is no untrusted input to defend
/// against. The decoded object is handed straight back to WallpaperAgent.
private func remapToRealXPC(_ viewModels: SettingsViewModels) -> AnyObject? {
    let shimXPC = ShimViewModelsXPC(value: viewModels)

    let data: Data
    do {
        data = try NSKeyedArchiver.archivedData(withRootObject: shimXPC, requiringSecureCoding: false)
    } catch {
        extensionLog("  [Remap] Archive failed: \(error)")
        return nil
    }

    guard let realClass = objc_getClass("WallpaperSettingsViewModelsXPC") as? AnyClass else {
        extensionLog("  [Remap] WallpaperSettingsViewModelsXPC class not found")
        return nil
    }

    guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else {
        extensionLog("  [Remap] Failed to create unarchiver")
        return nil
    }
    unarchiver.requiresSecureCoding = false
    unarchiver.decodingFailurePolicy = .setErrorAndReturn
    unarchiver.setClass(realClass, forClassName: "ShimViewModelsXPC")

    let result = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey)
    if let error = unarchiver.error {
        extensionLog("  [Remap] Unarchive error: \(error)")
    }
    unarchiver.finishDecoding()

    if result == nil {
        extensionLog("  [Remap] Decoded result is nil")
    }
    return result as AnyObject?
}
