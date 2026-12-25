import XCTest
@testable import Keira

final class WallpaperSystemIntegrationPolicyTests: XCTestCase {
    func testLiveNativeProviderIsPublishedWithoutStaticEviction() {
        XCTAssertEqual(
            WallpaperStore.systemIntegrationActions(
                syncSystemWallpaper: true,
                syncScreenSaver: true,
                extensionIsAvailable: true,
                preserveNativeDesktop: true
            ),
            [.publishNative]
        )
    }

    func testStaticDesktopGetsBackupBeforeFirstNativePublication() {
        XCTAssertEqual(
            WallpaperStore.systemIntegrationActions(
                syncSystemWallpaper: true,
                syncScreenSaver: true,
                extensionIsAvailable: true,
                preserveNativeDesktop: false
            ),
            [.syncStaticDesktop, .publishNative]
        )
    }

    func testAutomaticRestoreRefreshesNativeIntegrationWithoutOverwritingSystemWallpaper() {
        XCTAssertEqual(
            WallpaperStore.systemIntegrationActions(
                syncSystemWallpaper: true,
                syncScreenSaver: true,
                extensionIsAvailable: true,
                preserveNativeDesktop: false,
                allowsStaticDesktopSynchronization: false
            ),
            [.publishNative]
        )
        XCTAssertEqual(
            WallpaperStore.systemIntegrationActions(
                syncSystemWallpaper: true,
                syncScreenSaver: true,
                extensionIsAvailable: false,
                preserveNativeDesktop: false,
                allowsStaticDesktopSynchronization: false
            ),
            []
        )
    }

    func testNativeOnlyAndStaticOnlyPlans() {
        XCTAssertEqual(
            WallpaperStore.systemIntegrationActions(
                syncSystemWallpaper: false,
                syncScreenSaver: true,
                extensionIsAvailable: true,
                preserveNativeDesktop: false
            ),
            [.publishNative]
        )
        XCTAssertEqual(
            WallpaperStore.systemIntegrationActions(
                syncSystemWallpaper: true,
                syncScreenSaver: true,
                extensionIsAvailable: false,
                preserveNativeDesktop: false
            ),
            [.syncStaticDesktop]
        )
        XCTAssertEqual(
            WallpaperStore.systemIntegrationActions(
                syncSystemWallpaper: false,
                syncScreenSaver: false,
                extensionIsAvailable: true,
                preserveNativeDesktop: true
            ),
            []
        )
    }

    func testStaticSynchronizationNeverFollowsNativePublication() {
        for syncSystemWallpaper in [false, true] {
            for syncScreenSaver in [false, true] {
                for extensionIsAvailable in [false, true] {
                    for preserveNativeDesktop in [false, true] {
                        let actions = WallpaperStore.systemIntegrationActions(
                            syncSystemWallpaper: syncSystemWallpaper,
                            syncScreenSaver: syncScreenSaver,
                            extensionIsAvailable: extensionIsAvailable,
                            preserveNativeDesktop: preserveNativeDesktop
                        )
                        if let nativeIndex = actions.firstIndex(of: .publishNative),
                           let staticIndex = actions.firstIndex(of: .syncStaticDesktop) {
                            XCTAssertLessThan(
                                staticIndex,
                                nativeIndex,
                                "NSWorkspace must never evict a provider after native publication"
                            )
                        }
                    }
                }
            }
        }
    }

    func testSystemIntegrationMaintenanceDoesNotReturnVisibleWallpaperToLoadingState() {
        XCTAssertEqual(
            WallpaperStore.lifecycleWhileUpdatingSystemIntegrations(for: "visible-wallpaper"),
            .active(projectID: "visible-wallpaper")
        )
    }

    func testDormantProviderKeepsDesktopEvenWhenNativePublicationIsUnavailable() {
        for syncScreenSaver in [true, false] {
            for extensionIsAvailable in [true, false] {
                let actions = WallpaperStore.systemIntegrationActions(
                    syncSystemWallpaper: true,
                    syncScreenSaver: syncScreenSaver,
                    extensionIsAvailable: extensionIsAvailable,
                    preserveNativeDesktop: true
                )
                XCTAssertEqual(actions, syncScreenSaver && extensionIsAvailable ? [.publishNative] : [])
            }
        }
    }
}
