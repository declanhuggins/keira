import Foundation
import XCTest
@testable import KEIRA

final class LocalSteamInstallInspectorTests: XCTestCase {
    func testReportsInstalledAppAndCompletedWallpaperProjects() throws {
        try withTemporaryDirectory { root in
            try writeUTF8("\"AppState\" {}", to: root.appendingPathComponent("steamapps/appmanifest_431960.acf"))
            try writeUTF8(
                """
                "AppWorkshop"
                {
                    "appid" "431960"
                    "NeedsUpdate" "0"
                    "NeedsDownload" "0"
                    "WorkshopItemsInstalled"
                    {
                        "1234567890" { "manifest" "900" }
                    }
                    "WorkshopItemDetails"
                    {
                        "1234567890" { "manifest" "900" "latest_manifest" "900" }
                    }
                }
                """,
                to: root.appendingPathComponent("steamapps/workshop/appworkshop_431960.acf")
            )
            try writeUTF8(
                "{}",
                to: root.appendingPathComponent(
                    "steamapps/workshop/content/431960/1234567890/project.json"
                )
            )

            XCTAssertEqual(
                LocalSteamInstallInspector(steamRoot: root).inspect(),
                LocalSteamInstallStatus(
                    appIsInstalled: true,
                    workshopStateExists: true,
                    installedWallpaperCount: 1
                )
            )
        }
    }

    func testDoesNotCountSteamFolderWithoutAuthoritativeWorkshopLedger() throws {
        try withTemporaryDirectory { root in
            try writeUTF8(
                "{}",
                to: root.appendingPathComponent(
                    "steamapps/workshop/content/431960/1234567890/project.json"
                )
            )

            XCTAssertEqual(
                LocalSteamInstallInspector(steamRoot: root).inspect().installedWallpaperCount,
                0
            )
        }
    }
}
