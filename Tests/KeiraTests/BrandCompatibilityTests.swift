import XCTest
@testable import Keira

final class KeiraIdentityTests: XCTestCase {
    func testBrandIdentityAndPublicLinksAreCentralized() {
        XCTAssertEqual(KeiraBrand.productName, "Keira")
        XCTAssertEqual(
            KeiraBrand.expandedName,
            "Keira Engine for Interactive Rendering & Animation"
        )
        XCTAssertEqual(KeiraBrand.websiteURL.absoluteString, "https://keiraengine.com")
        XCTAssertEqual(KeiraBrand.updatesURL.absoluteString, "https://app.keiraengine.com/updates")
        XCTAssertEqual(KeiraBrand.supportURL.absoluteString, "https://app.keiraengine.com/support")
        XCTAssertEqual(KeiraBrand.privacyURL.absoluteString, "https://app.keiraengine.com/privacy")
        XCTAssertEqual(KeiraBrand.helpURL.absoluteString, "https://app.keiraengine.com/help")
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
        let license = try String(contentsOf: root.appendingPathComponent("LICENSE"), encoding: .utf8)
        XCTAssertTrue(license.contains("Copyright (c) 2026 Keira contributors"))
        let mac = try plist("script/lib/Keira-Info.plist")
        let mobile = try plist("iOS/Sources/Resources/Info.plist")
        for bundle in [mac, mobile] {
            XCTAssertEqual(bundle["CFBundleDisplayName"] as? String, KeiraBrand.productName)
            XCTAssertEqual(bundle["CFBundleName"] as? String, KeiraBrand.productName)
        }
        XCTAssertEqual(mac["CFBundleExecutable"] as? String, "Keira")
        let iconName = try XCTUnwrap(mac["CFBundleIconName"] as? String)
        XCTAssertEqual(iconName, KeiraBrand.productName)
        let icon = "Sources/Keira/Resources/\(iconName).icon"
        let project = try String(contentsOf: root.appendingPathComponent(
            "iOS/KeiraiOS.xcodeproj/project.pbxproj"
        ), encoding: .utf8)
        XCTAssertTrue(project.contains("../\(icon)"))
        let data = try Data(contentsOf: root.appendingPathComponent("\(icon)/icon.json"))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let platforms = try XCTUnwrap(document["supported-platforms"] as? [String: String])
        XCTAssertEqual(platforms["squares"], "shared")
    }

    func testCanonicalStorageAndServicesUseOnlyKeiraIdentity() {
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

    func testSceneProviderUsesOnlyTheKeiraProtocolMarker() {
        XCTAssertEqual(SceneRuntimeLocator.protocolMarkerName, "KeiraSceneProviderProtocolVersion")
    }
}
