import XCTest
@testable import KEIRA

final class KEIRAIdentityTests: XCTestCase {
    func testBrandIdentityAndPublicLinksAreCentralized() {
        XCTAssertEqual(KEIRABrand.productName, "Keira")
        XCTAssertEqual(
            KEIRABrand.expandedName,
            "Keira Engine for Interactive Rendering & Animation"
        )
        XCTAssertEqual(KEIRABrand.websiteURL.absoluteString, "https://keiraengine.com")
        XCTAssertEqual(KEIRABrand.secondaryWebsiteURL.absoluteString, "https://getkeira.app")
        XCTAssertEqual(KEIRABrand.updatesURL, KEIRABrand.secondaryWebsiteURL)
        XCTAssertEqual(KEIRABrand.supportURL.absoluteString, "https://keiraengine.com/support")
        XCTAssertEqual(KEIRABrand.privacyURL.absoluteString, "https://keiraengine.com/privacy")
        XCTAssertEqual(KEIRABrand.helpURL.absoluteString, "https://keiraengine.com/help")
    }

    func testPackagedNamesAndSharedIconMatchTheBrand() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func plist(_ path: String) throws -> [String: Any] {
            let data = try Data(contentsOf: root.appendingPathComponent(path))
            return try XCTUnwrap(PropertyListSerialization.propertyList(
                from: data, format: nil
            ) as? [String: Any])
        }
        let mac = try plist("script/KEIRA-Info.plist")
        let mobile = try plist("iOS/Sources/Resources/Info.plist")
        for bundle in [mac, mobile] {
            XCTAssertEqual(bundle["CFBundleDisplayName"] as? String, KEIRABrand.productName)
            XCTAssertEqual(bundle["CFBundleName"] as? String, KEIRABrand.productName)
        }
        XCTAssertEqual(mac["CFBundleExecutable"] as? String, "Keira")
        let iconName = try XCTUnwrap(mac["CFBundleIconName"] as? String)
        let icon = "Sources/KEIRA/Resources/\(iconName).icon"
        let project = try String(contentsOf: root.appendingPathComponent(
            "iOS/KEIRAiOS.xcodeproj/project.pbxproj"
        ), encoding: .utf8)
        XCTAssertTrue(project.contains("../\(icon)"))
        let data = try Data(contentsOf: root.appendingPathComponent("\(icon)/icon.json"))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let platforms = try XCTUnwrap(document["supported-platforms"] as? [String: String])
        XCTAssertEqual(platforms["squares"], "shared")
    }

    func testCanonicalStorageAndServicesUseOnlyKEIRAIdentity() {
        XCTAssertTrue(
            ApplicationRulesPersistence.defaultFileURL.path.contains(
                "/Library/Application Support/Keira/"
            )
        )
        XCTAssertTrue(
            PlaylistPersistence.defaultFileURL.path.contains(
                "/Library/Application Support/Keira/"
            )
        )
        XCTAssertTrue(
            WallpaperPropertyPersistence().fileURL.path.contains(
                "/Library/Application Support/Keira/"
            )
        )
        XCTAssertTrue(
            ScreenSaverHandoffWriter.defaultFileURL.path.contains(
                "/Library/Application Support/Keira/"
            )
        )
        XCTAssertTrue(
            CompanionSyncClient.defaultDestinationRoot.path.contains(
                "/Library/Application Support/Keira/"
            )
        )
        XCTAssertNil(ApplicationRulesPersistence().fallbackFileURL)
        XCTAssertNil(PlaylistPersistence().fallbackFileURL)
        XCTAssertNil(WallpaperPropertyPersistence().fallbackFileURL)
        XCTAssertNil(ScreenSaverHandoffWriter().fallbackFileURL)
        XCTAssertEqual(
            NativeWallpaperExtensionPublisher.extensionBundleIdentifier,
            "com.keiraengine.keira.wallpaper-extension"
        )
        XCTAssertEqual(
            NativeWallpaperExtensionPublisher.providerHostBundleIdentifier,
            "com.keiraengine.keira.wallpaper-provider"
        )
        XCTAssertEqual(
            NativeWallpaperExtensionPublisher.containingAppURL.path,
            FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Application Support/Keira/KeiraWallpaperProvider.app"
        )
        XCTAssertEqual(
            SceneRendererComponentManifest.componentIdentifier,
            "com.keiraengine.keira.scene-renderer"
        )
        XCTAssertEqual(CompanionTokenStore.defaultService, "com.keiraengine.keira.companion")
        XCTAssertEqual(CompanionSyncClient.markerFileName, ".keira-sync.json")
    }

    func testSceneProviderUsesOnlyTheKEIRAProtocolMarker() {
        XCTAssertEqual(SceneRuntimeLocator.protocolMarkerName, "KEIRASceneProviderProtocolVersion")
    }
}
