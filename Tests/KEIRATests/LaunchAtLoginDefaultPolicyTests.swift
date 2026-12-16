import XCTest
@testable import KEIRA

final class LaunchAtLoginDefaultPolicyTests: XCTestCase {
    func testNewInstallEnablesLaunchAtLogin() {
        XCTAssertTrue(
            LaunchAtLoginDefaultPolicy.shouldEnable(
                hasAppliedDefault: false,
                isEnabled: false
            )
        )
    }

    func testExistingRegistrationOnlyNeedsDefaultRecorded() {
        XCTAssertFalse(
            LaunchAtLoginDefaultPolicy.shouldEnable(
                hasAppliedDefault: false,
                isEnabled: true
            )
        )
    }

    func testExplicitChoiceIsNotOverriddenLater() {
        XCTAssertFalse(
            LaunchAtLoginDefaultPolicy.shouldEnable(
                hasAppliedDefault: true,
                isEnabled: false
            )
        )
    }
}
