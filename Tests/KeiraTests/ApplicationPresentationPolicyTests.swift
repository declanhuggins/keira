import XCTest
@testable import Keira

final class ApplicationPresentationPolicyTests: XCTestCase {
    func testOptingOutOfDockHidingKeepsDockIconVisibleWhileIdle() {
        XCTAssertEqual(
            ApplicationPresentationPolicy.activationMode(
                hidesDockIcon: false,
                presentedWorkspaceCount: 0,
                isPreparingToPresentWorkspace: false
            ),
            .regular
        )
    }

    func testOpenWorkspaceTemporarilyShowsDockIcon() {
        XCTAssertEqual(
            ApplicationPresentationPolicy.activationMode(
                hidesDockIcon: true,
                presentedWorkspaceCount: 1,
                isPreparingToPresentWorkspace: false
            ),
            .regular
        )
    }

    func testPresentationTransitionShowsDockIconBeforeWindowAttachment() {
        XCTAssertEqual(
            ApplicationPresentationPolicy.activationMode(
                hidesDockIcon: true,
                presentedWorkspaceCount: 0,
                isPreparingToPresentWorkspace: true
            ),
            .regular
        )
    }

    func testIdleAppReturnsToAccessoryModeWhenDockHidingIsEnabled() {
        XCTAssertEqual(
            ApplicationPresentationPolicy.activationMode(
                hidesDockIcon: true,
                presentedWorkspaceCount: 0,
                isPreparingToPresentWorkspace: false
            ),
            .accessory
        )
    }

    func testImplicitStartupWorkspaceIsSuppressedInMenuBarMode() {
        XCTAssertFalse(
            ApplicationPresentationPolicy.shouldPresentNewWorkspace(
                hidesDockIcon: true,
                isPreparingToPresentWorkspace: false
            )
        )
    }

    func testExplicitWorkspaceRequestIsPresentedInMenuBarMode() {
        XCTAssertTrue(
            ApplicationPresentationPolicy.shouldPresentNewWorkspace(
                hidesDockIcon: true,
                isPreparingToPresentWorkspace: true
            )
        )
    }

    func testWindowMenuCanOpenLibraryFromSettingsWhenDockHidingIsEnabled() {
        XCTAssertTrue(
            ApplicationPresentationPolicy.shouldPresentNewWorkspace(
                hidesDockIcon: true,
                isPreparingToPresentWorkspace: false,
                hasOpenWorkspace: true
            )
        )
    }

    func testRegularModeStillPresentsItsInitialWorkspace() {
        XCTAssertTrue(
            ApplicationPresentationPolicy.shouldPresentNewWorkspace(
                hidesDockIcon: false,
                isPreparingToPresentWorkspace: false
            )
        )
    }

    func testManualApplicationLaunchPresentsLibrary() {
        XCTAssertTrue(
            ApplicationPresentationPolicy.shouldPresentInitialWorkspace(
                launchedAsLoginItem: false,
                launchArguments: ["/Applications/Keira.app/Contents/MacOS/Keira"]
            )
        )
    }

    func testLoginLaunchStaysHidden() {
        XCTAssertFalse(
            ApplicationPresentationPolicy.shouldPresentInitialWorkspace(
                launchedAsLoginItem: true,
                launchArguments: ["/Applications/Keira.app/Contents/MacOS/Keira"]
            )
        )
    }

    func testUpdaterCanRelaunchHidden() {
        XCTAssertFalse(
            ApplicationPresentationPolicy.shouldPresentInitialWorkspace(
                launchedAsLoginItem: false,
                launchArguments: [
                    "/Applications/Keira.app/Contents/MacOS/Keira",
                    "--launch-hidden",
                ]
            )
        )
    }

    func testWorkspaceFocusIsReaffirmedWhenMenuDismissalDeactivatesApplication() {
        XCTAssertTrue(
            ApplicationPresentationPolicy.shouldReaffirmWorkspaceFocus(
                isApplicationActive: false,
                isWindowKey: true
            )
        )
    }

    func testWorkspaceFocusIsReaffirmedWhenPresentedWindowIsNotKey() {
        XCTAssertTrue(
            ApplicationPresentationPolicy.shouldReaffirmWorkspaceFocus(
                isApplicationActive: true,
                isWindowKey: false
            )
        )
    }

    func testWorkspaceFocusIsNotReaffirmedAfterPresentationHasSettled() {
        XCTAssertFalse(
            ApplicationPresentationPolicy.shouldReaffirmWorkspaceFocus(
                isApplicationActive: true,
                isWindowKey: true
            )
        )
    }
}
