import XCTest
@testable import Keira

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
