import Foundation
import XCTest

@testable import Keira

final class MacOSWallpaperLibraryTests: XCTestCase {
    func testDiscoversCatalogDesktopPicturesAndIgnoresAppleScreenSaverExtensions() throws {
        try withTemporaryDirectory { root in
            let desktop = root.appendingPathComponent("Desktop Pictures", isDirectory: true)
            let thumbnails = desktop.appendingPathComponent(".thumbnails", isDirectory: true)
            let idleAssets = root.appendingPathComponent("idleassetsd", isDirectory: true)
            let extensions = root.appendingPathComponent("Extensions", isDirectory: true)
            for directory in [desktop, thumbnails, idleAssets, extensions] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }

            let thumbnail = thumbnails.appendingPathComponent("Big Sur Mountains.heic")
            try Data("preview".utf8).write(to: thumbnail)
            let descriptor: [String: Any] = [
                "mobileAssetID": "Big Sur Mountains",
                "thumbnailPath": thumbnail.path,
                "isDynamic": false,
                "isSolar": false,
                "width": 6016,
                "height": 6016,
            ]
            try PropertyListSerialization.data(
                fromPropertyList: descriptor,
                format: .xml,
                options: 0
            ).write(to: desktop.appendingPathComponent("Big Sur Mountains.madesktop"))

            let catalogURL = root.appendingPathComponent("DesktopPictures.xml")
            let catalog: [String: Any] = [
                "Assets": [[
                    "DesktopPictureID": "Big Sur Mountains",
                    "_DownloadSize": 13_553_232,
                    "__BaseURL": "https://updates.cdn-apple.com/2025/mobileassets/072-29818/example/",
                    "__RelativePath": "com_apple_MobileAsset_DesktopPicture/example.zip",
                ]],
            ]
            try PropertyListSerialization.data(
                fromPropertyList: catalog,
                format: .xml,
                options: 0
            ).write(to: catalogURL)

            for index in 0 ..< 10 {
                let bundle = extensions.appendingPathComponent("Saver\(index).appex", isDirectory: true)
                let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
                try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
                let info: [String: Any] = [
                    "CFBundleIdentifier": "com.apple.test.saver\(index)",
                    "CFBundleDisplayName": "Saver \(index)",
                    "CFBundlePackageType": "XPC!",
                    "NSExtension": [
                        "NSExtensionPointIdentifier": "com.apple.screensaver",
                    ],
                ]
                try PropertyListSerialization.data(
                    fromPropertyList: info,
                    format: .xml,
                    options: 0
                ).write(to: bundle.appendingPathComponent("Contents/Info.plist"))
            }

            let projects = MacOSWallpaperLibrary(
                roots: .init(
                    desktopPictures: desktop,
                    idleAssets: idleAssets,
                    additionalMedia: [],
                    desktopPictureCatalog: catalogURL
                )
            ).discover()

            let picture = try XCTUnwrap(projects.first { $0.title == "Big Sur Mountains" })
            XCTAssertEqual(picture.kind, .image)
            XCTAssertEqual(picture.previewURL, thumbnail)
            XCTAssertTrue(picture.canApply)
            XCTAssertTrue(picture.tags.contains("Pictures"))
            XCTAssertFalse(projects.contains { $0.id.hasPrefix("macos-screensaver:") })
            XCTAssertFalse(projects.contains { $0.tags.contains("Screen Saver") })
        }
    }

    func testDiscoversInstalledImagesAndLandscapeVideosWithSearchMetadata() throws {
        try withTemporaryDirectory { root in
            let desktop = root.appendingPathComponent("Desktop Pictures", isDirectory: true)
            let idleAssets = root.appendingPathComponent("idleassetsd", isDirectory: true)
            let customer = idleAssets.appendingPathComponent("Customer", isDirectory: true)
            let snapshots = idleAssets.appendingPathComponent("snapshots", isDirectory: true)
            let wallpaper = desktop.appendingPathComponent(".wallpapers/Sonoma", isDirectory: true)
            let thumbnails = desktop.appendingPathComponent(".thumbnails", isDirectory: true)
            for directory in [desktop, customer, snapshots, wallpaper, thumbnails] {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true
                )
            }

            try Data("image".utf8).write(to: desktop.appendingPathComponent("Mac Blue.heic"))
            try Data("thumbnail".utf8).write(
                to: thumbnails.appendingPathComponent("Ignored.heic")
            )
            try Data("video".utf8).write(
                to: wallpaper.appendingPathComponent("Sonoma Graphic Light Landscape.mov")
            )
            try Data("preview".utf8).write(
                to: wallpaper.appendingPathComponent("Sonoma Graphic Light Landscape Thumbnail.png")
            )
            try Data("preview".utf8).write(
                to: wallpaper.appendingPathComponent("Sonoma Graphic Light Landscape Thumbnail@2x.png")
            )
            try Data("portrait".utf8).write(
                to: wallpaper.appendingPathComponent("Sonoma Graphic Light Portrait.mov")
            )

            let aerialID = "6324F6EB-E0F1-468F-AC2E-A983EBDDD53B"
            try Data("aerial".utf8).write(to: customer.appendingPathComponent("\(aerialID).mov"))
            try Data("preview".utf8).write(
                to: snapshots.appendingPathComponent("asset-preview-\(aerialID).jpg")
            )
            let catalog = """
            [{"id":"\(aerialID)","accessibilityLabel":"Patagonia Mountains","category":"Landscape"}]
            """
            try Data(catalog.utf8).write(to: customer.appendingPathComponent("entries.json"))

            let projects = MacOSWallpaperLibrary(
                roots: .init(
                    desktopPictures: desktop,
                    idleAssets: idleAssets,
                    additionalMedia: []
                )
            ).discover()

            XCTAssertEqual(projects.count, 3)
            let image = try XCTUnwrap(projects.first { $0.title == "Mac Blue" })
            XCTAssertEqual(image.kind, .image)
            XCTAssertEqual(image.sourceHint, .macOS)
            XCTAssertTrue(image.tags.contains("Mac"))
            XCTAssertTrue(image.tags.contains("Pictures"))

            let sonoma = try XCTUnwrap(projects.first { $0.title.contains("Sonoma") })
            XCTAssertEqual(sonoma.kind, .video)
            XCTAssertEqual(
                sonoma.previewURL,
                wallpaper.appendingPathComponent("Sonoma Graphic Light Landscape Thumbnail@2x.png")
            )
            XCTAssertTrue(sonoma.tags.contains("Dynamic"))
            XCTAssertTrue(sonoma.tags.contains("Landscape"))

            let aerial = try XCTUnwrap(projects.first { $0.title == "Patagonia Mountains" })
            XCTAssertEqual(aerial.previewURL, snapshots.appendingPathComponent("asset-preview-\(aerialID).jpg"))
            XCTAssertTrue(aerial.tags.contains("Landscape"))
        }
    }

    func testRejectsSymlinkedMedia() throws {
        try withTemporaryDirectory { root in
            let desktop = root.appendingPathComponent("Desktop Pictures", isDirectory: true)
            try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
            let outside = root.appendingPathComponent("outside.mov")
            try Data("video".utf8).write(to: outside)
            try FileManager.default.createSymbolicLink(
                at: desktop.appendingPathComponent("linked.mov"),
                withDestinationURL: outside
            )

            let projects = MacOSWallpaperLibrary(
                roots: .init(
                    desktopPictures: desktop,
                    idleAssets: root.appendingPathComponent("missing"),
                    additionalMedia: []
                )
            ).discover()
            XCTAssertTrue(projects.isEmpty)
        }
    }

    func testDiscoversBundledAerialCatalogAsTrustedVideoProjects() throws {
        try withTemporaryDirectory { root in
            let desktop = root.appendingPathComponent("Desktop Pictures", isDirectory: true)
            let idleAssets = root.appendingPathComponent("idleassetsd", isDirectory: true)
            let resources = root.appendingPathComponent("Aerial Resources", isDirectory: true)
            for directory in [desktop, idleAssets, resources] {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true
                )
            }

            let landscapeID = "6324F6EB-E0F1-468F-AC2E-A983EBDDD53B"
            let portraitID = "001C94AE-2BA4-4E77-A202-F7DE60E8B1C8"
            let untrustedID = "DD47D8E1-CB66-4C12-BFEA-2ADB0D8D1E2E"
            for id in [landscapeID, portraitID, untrustedID] {
                try Data("preview".utf8).write(
                    to: resources.appendingPathComponent("\(id).png")
                )
            }
            let catalog = """
            {
              "assets": [
                {
                  "id": "\(landscapeID)",
                  "accessibilityLabel": "Yosemite Falls",
                  "localizedNameKey": "YOSEMITE_FALLS_NAME",
                  "shotID": "YOSEMITE_FALLS",
                  "categories": ["landscapes"],
                  "subcategories": ["yosemite", "region"],
                  "url-4K-SDR-240FPS": "https://sylvan.apple.com/itunes-assets/Aerials126/Yosemite.mov",
                  "variant": {"orientation": "landscape"}
                },
                {
                  "id": "\(portraitID)",
                  "accessibilityLabel": "Portrait",
                  "categories": ["landscapes"],
                  "subcategories": [],
                  "url-4K-SDR-240FPS": "https://sylvan.apple.com/itunes-assets/Aerials126/Portrait.mov",
                  "variant": {"orientation": "portrait"}
                },
                {
                  "id": "\(untrustedID)",
                  "accessibilityLabel": "Untrusted",
                  "categories": ["landscapes"],
                  "subcategories": [],
                  "url-4K-SDR-240FPS": "https://example.com/itunes-assets/Aerials126/Untrusted.mov"
                }
              ],
              "categories": [
                {
                  "id": "landscapes",
                  "localizedNameKey": "AerialCategoryLandscapes",
                  "subcategories": [
                    {"id": "yosemite", "localizedNameKey": "AerialSubcategoryYosemite"},
                    {"id": "region", "localizedNameKey": "AerialSubcategoryAfricaandtheMiddleEast"}
                  ]
                }
              ]
            }
            """
            try Data(catalog.utf8).write(to: resources.appendingPathComponent("entries.json"))

            let projects = MacOSWallpaperLibrary(
                roots: .init(
                    desktopPictures: desktop,
                    idleAssets: idleAssets,
                    additionalMedia: [],
                    aerialExtensionResources: resources
                )
            ).discover()

            XCTAssertEqual(projects.count, 1)
            let project = try XCTUnwrap(projects.first)
            XCTAssertEqual(project.id, "macos-aerial:\(landscapeID.lowercased())")
            XCTAssertEqual(project.title, "Yosemite Falls")
            XCTAssertEqual(project.kind, .video)
            XCTAssertEqual(project.sourceHint, .macOS)
            XCTAssertEqual(
                project.entryURL,
                URL(string: "https://sylvan.apple.com/itunes-assets/Aerials126/Yosemite.mov")
            )
            XCTAssertTrue(project.canApply)
            XCTAssertTrue(project.tags.contains("Landscape"))
            XCTAssertTrue(project.tags.contains("Yosemite"))
            XCTAssertTrue(project.tags.contains("Africaandthe Middle East"))
            let about = try XCTUnwrap(project.description)
            XCTAssertFalse(about.contains("Africaandthe"))
            XCTAssertFalse(about.contains("Yosemite"))
            XCTAssertTrue(about.contains("4K"))
            XCTAssertTrue(about.contains("Lock Screen"))
            XCTAssertEqual(WallpaperDescriptionDocument.immediatePlainText(about),
                           WallpaperDescriptionParser().parse(about))
            XCTAssertNil(WallpaperDescriptionDocument.immediatePlainText("[img]local.jpg[/img]"))
            XCTAssertNil(WallpaperDescriptionDocument.immediatePlainText(String(repeating: "x", count: 513)))
            XCTAssertTrue(project.tags.contains("Dynamic"))
        }
    }
}
