import AppKit
import Foundation

// Keep production logging away from the user's Documents directory.
func extensionLog(_ message: String) {}

enum WallpaperCatalogTests {
    private static let provider = "com.keiraengine.keira.wallpaper-extension"

    static func run() async throws {
        let fm = FileManager.default
        let documents = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let library = VideoLibrary(documents: documents)
        let id = UUID().uuidString
        let videos = documents.appendingPathComponent("videos", isDirectory: true)
        let directory = videos.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: documents) }

        let metadata = directory.appendingPathComponent("metadata.json")
        let selection = documents.appendingPathComponent("active-selection.json")
        let media = directory.appendingPathComponent("wallpaper.first.png")
        let data = try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "entryID": id])
        try data.write(to: selection)
        guard let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let pixels = image.representation(using: .png, properties: [:]) else {
            preconditionFailure("Could not create the test wallpaper")
        }
        try pixels.write(to: media)

        // The source arrives before metadata. A catalog query must not
        // synthesize metadata, delete staged files or publish a partial entry.
        let empty = await settingsViewModels(library: library, bundleID: provider)
        precondition(empty.desktop?.groups.isEmpty == true && empty.screenSaver?.groups.isEmpty == true)
        precondition(fm.fileExists(atPath: media.path) && !fm.fileExists(atPath: metadata.path))

        var entry = VideoEntry(id: id, name: "A private project title", filename: media.lastPathComponent,
                               kind: "image", duration: 0, fps: 0, resolution: .zero, dateAdded: Date())
        let original = try JSONEncoder().encode(entry)
        try original.write(to: metadata, options: .atomic)
        let models = await settingsViewModels(library: library, bundleID: provider)
        for model in [models.desktop, models.screenSaver] {
            guard let groups = model?.groups, groups.count == 1, let group = groups.first,
                  group.items.count == 1, let item = group.items.first else {
                preconditionFailure("Both Wallpaper Settings catalogs should have one Keira tile")
            }
            precondition(group.localizedName == "Keira" && item.localizedName == "Keira")
            precondition(item.choice.name == "Keira" && item.choice.localizedDescription == "Current Keira wallpaper")
            precondition(item.id.id == keiraCurrentChoiceIdentifier && item.id.descriptor.files == [media])
            precondition(item.id.descriptor.provider.rawValue == provider)
            precondition(item.id.descriptor.configuration == Data(id.utf8))
            struct Box { let rawValue: ChoiceID }
            let request = WallpaperChoiceRequest(Box(rawValue: item.id))
            precondition(request.isCurrent && request.entryID == id)
            var foreign = item.id.descriptor
            foreign.identifier = "other.choice"
            precondition(WallpaperChoiceRequest(foreign).entryID == nil)
        }
        precondition(library.preferredChoice(fallback: UUID().uuidString) == id)
        precondition(library.videoURL(forChoice: UUID().uuidString) == nil)
        let intact = try Data(contentsOf: metadata)
        precondition(intact == original && !fm.fileExists(atPath: documents.appendingPathComponent("library.json").path))

        // The same UUID can point at a new immutable generation or roll back.
        let next = directory.appendingPathComponent("wallpaper.next.png")
        try pixels.write(to: next)
        entry.filename = next.lastPathComponent
        try JSONEncoder().encode(entry).write(to: metadata, options: .atomic)
        precondition(library.refreshActiveSelectionEntry()?.filename == next.lastPathComponent)
        precondition(library.videoURL(forChoice: id) == next)
        try original.write(to: metadata, options: .atomic)
        precondition(library.refreshActiveSelectionEntry()?.filename == media.lastPathComponent)
        precondition(library.videoURL(forChoice: id) == media)

        // An otherwise valid JSON file remains invalid if oversized or linked.
        for (url, content, limit) in [(selection, data, 65_536), (metadata, original, 1_048_576)] {
            try (content + Data(repeating: 32, count: limit)).write(to: url, options: .atomic)
            precondition(library.refreshActiveSelectionEntry() == nil)
            let backup = url.appendingPathExtension("backup")
            try content.write(to: backup)
            try fm.removeItem(at: url)
            try fm.createSymbolicLink(at: url, withDestinationURL: backup)
            precondition(library.refreshActiveSelectionEntry() == nil)
            try fm.removeItem(at: url)
            try fm.moveItem(at: backup, to: url)
        }

        entry.kind = "application"
        try JSONEncoder().encode(entry).write(to: metadata)
        precondition(library.refreshEntry(id: id) == nil)
        precondition(library.videoURL(forChoice: id) == nil, "A bad publication left stale metadata cached")
        entry.kind = nil
        entry.filename = "../wallpaper.mov"
        try JSONEncoder().encode(entry).write(to: metadata)
        precondition(library.refreshEntry(id: id) == nil)
        entry.filename = media.lastPathComponent
        let variant = directory.appendingPathComponent("variant.mp4")
        entry.variants = [VideoVariant(filename: variant.lastPathComponent, fps: 24, resolution: .zero)]
        try JSONEncoder().encode(entry).write(to: metadata)
        try fm.createSymbolicLink(at: variant, withDestinationURL: next)
        precondition(library.refreshEntry(id: id)?.id == id)
        precondition(library.bestVariantURL(for: id, policy: .minimal) == media)
        try fm.removeItem(at: media)
        try fm.createSymbolicLink(at: media, withDestinationURL: next)
        precondition(library.videoURL(forChoice: id) == nil)
        precondition(library.refreshEntry(id: id) == nil)
        try fm.removeItem(at: media)
        try pixels.write(to: media)

        let renamed = videos.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.moveItem(at: directory, to: renamed)
        try fm.createSymbolicLink(at: directory, withDestinationURL: renamed)
        precondition(library.refreshActiveSelectionEntry() == nil)
        precondition(library.videoURL(forChoice: id) == nil)
        precondition(library.refreshEntry(id: renamed.lastPathComponent) == nil)
        precondition(library.videoURL(forChoice: nil) == nil)
        let legacy = documents.appendingPathComponent("wallpaper.mov")
        try pixels.write(to: legacy)
        precondition(library.videoURL(forChoice: nil) == legacy)
        precondition(library.videoURL(forChoice: id) == nil)

        struct LegacyChoice { let identifier: String }
        precondition(WallpaperChoiceRequest(LegacyChoice(identifier: id)).entryID == id)
        struct Decoy { let unrelated: LegacyChoice }
        precondition(WallpaperChoiceRequest(Decoy(unrelated: LegacyChoice(identifier: id))).entryID == nil)
        final class Cycle { var rawValue: Cycle? }
        let cycle = Cycle()
        cycle.rawValue = cycle
        defer { cycle.rawValue = nil }
        precondition(WallpaperChoiceRequest(cycle).entryID == nil)
        print("WallpaperCatalogTests passed")
    }
}
