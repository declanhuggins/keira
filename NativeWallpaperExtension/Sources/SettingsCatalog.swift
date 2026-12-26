// SPDX-License-Identifier: MIT
import Foundation
import ImageIO
import UniformTypeIdentifiers

let keiraCurrentChoiceIdentifier = "com.keiraengine.keira.current"

/// The single Keira tile is a pointer into the host's catalog. Encode just
/// our fixed subset of the WallpaperTypes schema and let the OS decode it.
struct SettingsCatalog: Encodable {
    struct Key: Encodable { let id: String }
    enum Removal: Encodable { case none }
    enum Refresh: Encodable { case `default` }
    enum Badge: Encodable { case none, video, dynamic }
    enum Artwork: Encodable { case image(url: URL) }
    struct Source: Encodable {
        let provider: String
        let files: [URL]
        let configuration: Data
        let identifier = keiraCurrentChoiceIdentifier
    }
    struct Choice: Encodable {
        struct Reference: Encodable { let descriptor: Source }
        let id: Reference
        let thumbnail: Artwork
        let localizedDescription = "Current Keira wallpaper"
        let name = "Keira"
        let isDownloaded = true
        let options: [String] = []
    }
    struct Tile: Encodable {
        let id = Key(id: keiraCurrentChoiceIdentifier)
        let localizedName = "Keira"
        let choice: Choice
        let thumbnail: Artwork
        let contentBadge: Badge
        let disposability = Removal.none
        let sortOrder = 0
        let showInTopLevel = true
    }
    struct Section: Encodable {
        let items: [Tile]
        let localizedName = "Keira"
        let id = Key(id: "com.keiraengine.keira.live-wallpapers")
        let sortID = Key(id: "com.keiraengine.keira.live-wallpapers")
        let shouldHideItemLabels = false
        let sortOrder = 0
        let disposability = Removal.none
    }
    struct Page: Encodable {
        let groups: [Section]
        let refreshPolicy = Refresh.default
        let isModificationDisabled = true
    }
    let desktop: Page
    let screenSaver: Page

    init(store: PublicationStore, provider: String) {
        var groups = [Section]()
        if let entry = store.selected(), let file = store.media(entry),
           let preview = store.poster(entry, thumbnail: true) ?? Self.placeholder(in: store.documents) {
            let source = Source(provider: provider, files: [file], configuration: Data(entry.id.utf8))
            let artwork = Artwork.image(url: preview)
            let tile = Tile(choice: Choice(id: .init(descriptor: source), thumbnail: artwork),
                            thumbnail: artwork, contentBadge: entry.isMovie ? .video : (entry.kind == "scene" ? .dynamic : .none))
            groups.append(Section(items: [tile]))
        }
        desktop = Page(groups: groups)
        screenSaver = desktop
    }

    // A legacy movie without a published thumbnail still needs a valid image
    // URL. Never write inside the host's generation directory.
    private static func placeholder(in directory: URL) -> URL? {
        let target = directory.appendingPathComponent("keira-tile.png")
        guard let context = CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(red: 0.07, green: 0.12, blue: 0.17, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        context.setFillColor(gray: 1, alpha: 1)
        context.addLines(between: [CGPoint(x: 140, y: 60), CGPoint(x: 190, y: 90), CGPoint(x: 140, y: 120)])
        context.fillPath()
        let bytes = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil),
              let image = context.makeImage() else { return nil }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { return nil }
        do { try (bytes as Data).write(to: target, options: .atomic); return target } catch { return nil }
    }
}
