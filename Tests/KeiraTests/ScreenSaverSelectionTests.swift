import Foundation
import XCTest
@testable import Keira

final class ScreenSaverSelectionTests: XCTestCase {
    func testMacOSWallpaperStoreSelectionOverridesStaleLegacyPreference() throws {
        let selectedURL = URL(fileURLWithPath: "/Users/test/Library/Screen Savers/Keira.saver")
        let store = wallpaperStore(
            currentIdleChoice: try screenSaverChoice(path: selectedURL.path)
        )

        XCTAssertTrue(KeiraScreenSaverSelection.isSelected(
            selectedURL,
            wallpaperStoreValue: store,
            legacyPath: "/System/Library/ExtensionKit/Extensions/Ventura.appex"
        ))
    }

    func testNativeIdleChoiceOverridesLegacyStandaloneSelection() {
        let url = URL(fileURLWithPath: "/Users/test/Library/Screen Savers/Keira.saver")
        let store = wallpaperStore(currentIdleChoice: [
            "Provider": NativeWallpaperExtensionPublisher.extensionBundleIdentifier
        ])
        XCTAssertFalse(KeiraScreenSaverSelection.isSelected(
            url, wallpaperStoreValue: store, legacyPath: url.path
        ))
    }

    func testSaverSetupUsesOneStatusAndTreatsStandaloneSaverAsOptional() {
        func status(enabled: Bool = true, native: Bool = true, live: Bool = false,
                    selected: Bool = false, installed: Bool = true, standalone: Bool = false) -> SaverSetupStatus {
            SaverSetupStatus(enabled: enabled, nativeAvailable: native, nativeReady: live,
                             nativeSelected: selected, saverInstalled: installed, saverSelected: standalone)
        }
        XCTAssertEqual(status(enabled: false, live: true), .off)
        XCTAssertEqual(status(live: true, selected: true), .live)
        XCTAssertEqual(status(live: true, installed: false), .live)
        XCTAssertEqual(status(selected: true), .selected)
        XCTAssertEqual(status(standalone: true), .standalone)
        XCTAssertEqual(status(), .chooseNative)
        XCTAssertEqual(status(native: false), .chooseStandalone)
        XCTAssertEqual(status(native: false, installed: false), .installStandalone)
    }

    func testLegacyPreferenceRemainsFallback() {
        let selectedURL = URL(fileURLWithPath: "/Users/test/Library/Screen Savers/Keira.saver")

        XCTAssertTrue(KeiraScreenSaverSelection.isSelected(
            selectedURL,
            wallpaperStoreValue: nil,
            legacyPath: selectedURL.path
        ))
        XCTAssertFalse(KeiraScreenSaverSelection.isSelected(
            selectedURL,
            wallpaperStoreValue: nil,
            legacyPath: "/Library/Screen Savers/Other.saver"
        ))
    }

    func testHistoricalNamedSpaceDoesNotCountAsCurrentSelection() throws {
        let selectedURL = URL(fileURLWithPath: "/Users/test/Library/Screen Savers/Keira.saver")
        let store: [String: Any] = [
            "Spaces": [
                "historical-space": [
                    "Default": idleRecord(choice: try screenSaverChoice(path: selectedURL.path)),
                ],
            ],
        ]

        XCTAssertFalse(KeiraScreenSaverSelection.isSelected(
            selectedURL,
            wallpaperStoreValue: store,
            legacyPath: nil
        ))
    }

    func testUnrelatedIdleProviderDoesNotCount() {
        let selectedURL = URL(fileURLWithPath: "/Users/test/Library/Screen Savers/Keira.saver")
        let store = wallpaperStore(currentIdleChoice: [
            "Provider": "com.apple.wallpaper.choice.image",
            "Configuration": Data(selectedURL.path.utf8),
        ])

        XCTAssertFalse(KeiraScreenSaverSelection.isSelected(
            selectedURL,
            wallpaperStoreValue: store,
            legacyPath: nil
        ))
    }

    private func wallpaperStore(currentIdleChoice: [String: Any]) -> [String: Any] {
        ["SystemDefault": idleRecord(choice: currentIdleChoice)]
    }

    private func idleRecord(choice: [String: Any]) -> [String: Any] {
        [
            "Idle": [
                "Content": [
                    "Choices": [choice],
                ],
            ],
        ]
    }

    private func screenSaverChoice(path: String) throws -> [String: Any] {
        let fileURL = URL(fileURLWithPath: path).absoluteString
        let configuration = try PropertyListSerialization.data(
            fromPropertyList: [
                "module": ["relative": fileURL],
            ],
            format: .binary,
            options: 0
        )
        return [
            "Provider": KeiraScreenSaverSelection.screenSaverProviderIdentifier,
            "Configuration": configuration,
            "Files": [],
        ]
    }
}
