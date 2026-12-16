import Foundation
import XCTest
@testable import KEIRA

final class SteamWorkshopStateReaderTests: XCTestCase {
    func testKeepsOnlyIndividuallyCompletedItemsWhileOtherDownloadsArePending() throws {
        try withTemporaryDirectory { root in
            let manifest = root.appendingPathComponent("appworkshop_431960.acf")
            try writeUTF8(workshopState(needsDownload: "1"), to: manifest)

            XCTAssertEqual(
                try SteamWorkshopStateReader().read(manifestURL: manifest),
                expectedState(isComplete: false)
            )
        }
    }

    func testAllowsOnlyInstalledItemsAtTheirLatestManifest() throws {
        try withTemporaryDirectory { root in
            let manifest = root.appendingPathComponent("appworkshop_431960.acf")
            try writeUTF8(workshopState(needsDownload: "0"), to: manifest)

            XCTAssertEqual(
                try SteamWorkshopStateReader().read(manifestURL: manifest),
                expectedState(isComplete: true)
            )
        }
    }

    func testLibraryScannerDoesNotIngestAnItemWhoseManifestIsStillOutdated() throws {
        try withTemporaryDirectory { root in
            let content = root.appendingPathComponent("steamapps/workshop/content/431960")
            try writeJSON(
                ["title": "Partial", "type": "web", "file": "index.html"],
                to: content.appendingPathComponent("222/project.json")
            )
            try writeUTF8("<html></html>", to: content.appendingPathComponent("222/index.html"))
            try writeUTF8(
                workshopState(needsDownload: "1"),
                to: root.appendingPathComponent("steamapps/workshop/appworkshop_431960.acf")
            )

            let result = LibraryScanner().scan(
                workshopContentDirectories: [content],
                customRoots: [],
                bundledProjectDirectory: nil
            )
            XCTAssertTrue(result.projects.isEmpty)
        }
    }

    func testLibraryScannerFailsClosedWhenSteamWorkshopLedgerIsMissing() throws {
        try withTemporaryDirectory { root in
            let content = root.appendingPathComponent("steamapps/workshop/content/431960")
            try writeJSON(
                ["title": "Partial", "type": "web", "file": "index.html"],
                to: content.appendingPathComponent("111/project.json")
            )
            try writeUTF8("<html></html>", to: content.appendingPathComponent("111/index.html"))

            let result = LibraryScanner().scan(
                workshopContentDirectories: [content],
                customRoots: [],
                bundledProjectDirectory: nil
            )
            XCTAssertTrue(result.projects.isEmpty)
        }
    }

    func testLibraryScannerIngestsExplicitlyImportedWorkshopFolderWithoutLedger() throws {
        try withTemporaryDirectory { root in
            let content = root.appendingPathComponent("steamapps/workshop/content/431960")
            try writeJSON(
                ["title": "Copied", "type": "web", "file": "index.html"],
                to: content.appendingPathComponent("111/project.json")
            )
            try writeUTF8("<html></html>", to: content.appendingPathComponent("111/index.html"))

            let result = LibraryScanner().scan(
                // WallpaperStore's locator may recognize the explicit root as
                // Steam-shaped too. Its presence in customRoots must preserve
                // the user's import authorization when the ledger is absent.
                workshopContentDirectories: [content],
                customRoots: [content],
                bundledProjectDirectory: nil
            )

            XCTAssertEqual(result.projects.map(\.title), ["Copied"])
            XCTAssertTrue(result.warnings.isEmpty)
        }
    }

    func testLibraryScannerEnforcesLedgerForExplicitSteamLibraryRoot() throws {
        try withTemporaryDirectory { root in
            let content = root.appendingPathComponent("steamapps/workshop/content/431960")
            try writeJSON(
                ["title": "Complete", "type": "web", "file": "index.html"],
                to: content.appendingPathComponent("111/project.json")
            )
            try writeUTF8("<html></html>", to: content.appendingPathComponent("111/index.html"))
            try writeJSON(
                ["title": "Incomplete", "type": "web", "file": "index.html"],
                to: content.appendingPathComponent("222/project.json")
            )
            try writeUTF8("<html></html>", to: content.appendingPathComponent("222/index.html"))
            try writeUTF8(
                workshopState(needsDownload: "1"),
                to: root.appendingPathComponent("steamapps/workshop/appworkshop_431960.acf")
            )

            let result = LibraryScanner().scan(
                workshopContentDirectories: [],
                customRoots: [root],
                bundledProjectDirectory: nil
            )

            XCTAssertEqual(result.projects.map(\.title), ["Complete"])
            XCTAssertTrue(result.warnings.isEmpty)
        }
    }

    func testLibraryScannerRejectsSymlinkedProjectEscapingExplicitRoot() throws {
        try withTemporaryDirectory { root in
            let importedRoot = root.appendingPathComponent("Imported")
            let content = importedRoot.appendingPathComponent("content/431960")
            let outsideProject = root.appendingPathComponent("OutsideProject")
            try writeJSON(
                ["title": "Escaped", "type": "web", "file": "index.html"],
                to: outsideProject.appendingPathComponent("project.json")
            )
            try writeUTF8("<html></html>", to: outsideProject.appendingPathComponent("index.html"))
            try FileManager.default.createDirectory(
                at: content,
                withIntermediateDirectories: true
            )
            try FileManager.default.createSymbolicLink(
                at: content.appendingPathComponent("111"),
                withDestinationURL: outsideProject
            )

            let result = LibraryScanner().scan(
                workshopContentDirectories: [],
                customRoots: [importedRoot],
                bundledProjectDirectory: nil
            )

            XCTAssertTrue(result.projects.isEmpty)
            XCTAssertTrue(result.warnings.isEmpty)
        }
    }

    func testReadsAccountSubscriptionDatesFromUserdataLedger() throws {
        try withTemporaryDirectory { root in
            let subscriptions = root.appendingPathComponent("431960_subscriptions.vdf")
            try writeUTF8(
                """
                "subscribedfiles"
                {
                    "appid" "431960"
                    "time_last_updated" "1800000000"
                    "0"
                    {
                        "publishedfileid" "3718564330"
                        "time_subscribed" "1782668842"
                        "disabled_locally" "0"
                    }
                    "1"
                    {
                        "publishedfileid" "42"
                        "time_subscribed" "0"
                    }
                }
                """,
                to: subscriptions
            )

            let state = try SteamWorkshopSubscriptionStateReader().read(
                subscriptionURL: subscriptions
            )

            XCTAssertEqual(
                state.subscribedAtByItemID,
                ["3718564330": Date(timeIntervalSince1970: 1_782_668_842)]
            )
            XCTAssertEqual(state.subscribedItemIDs, ["3718564330", "42"])
        }
    }

    func testSubscriptionLookupReadsTheNewestLocalAccountLedger() throws {
        try withTemporaryDirectory { root in
            let subscriptions = root.appendingPathComponent(
                "userdata/100/ugc/431960_subscriptions.vdf"
            )
            try writeUTF8(
                """
                "subscribedfiles"
                {
                    "appid" "431960"
                    "0" { "publishedfileid" "3718564330" "time_subscribed" "1782668842" }
                }
                """,
                to: subscriptions
            )

            let lookup = SteamWorkshopSubscriptionLookup(
                locator: SteamLibraryLocator(defaultSteamRoot: root)
            )
            XCTAssertTrue(lookup.isSubscribed(to: "3718564330"))
            XCTAssertFalse(lookup.isSubscribed(to: "42"))
        }
    }

    private func workshopState(needsDownload: String) -> String {
        """
        "AppWorkshop"
        {
            "appid" "431960"
            "NeedsUpdate" "0"
            "NeedsDownload" "\(needsDownload)"
            "WorkshopItemsInstalled"
            {
                "111" { "manifest" "900" "timeupdated" "1700000000" }
                "222" { "manifest" "800" "timeupdated" "1700000100" }
            }
            "WorkshopItemDetails"
            {
                "111" { "manifest" "900" "latest_manifest" "900" "timetouched" "0" }
                "222" { "manifest" "800" "latest_manifest" "801" "timetouched" "1700000200" }
            }
        }
        """
    }

    private func expectedState(isComplete: Bool) -> SteamWorkshopState {
        SteamWorkshopState(
            isGloballyComplete: isComplete,
            completedItemIDs: ["111"],
            itemStates: [
                "111": SteamWorkshopItemState(
                    updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    touchedAt: nil
                ),
                "222": SteamWorkshopItemState(
                    updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
                    touchedAt: Date(timeIntervalSince1970: 1_700_000_200)
                ),
            ]
        )
    }
}
