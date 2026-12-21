import AppKit
import XCTest
@testable import Keira

final class ApplicationAppearanceControllerTests: XCTestCase {
    @MainActor
    func testPreparedAppearanceAppliesAfterApplicationLaunchAndThenUpdatesLive() {
        let application = NSApplication.shared
        let originalAppearance = application.appearance
        defer {
            application.appearance = originalAppearance
            ApplicationAppearanceController.prepareForLaunch(.system)
        }

        ApplicationAppearanceController.prepareForLaunch(.dark)
        ApplicationAppearanceController.applicationDidFinishLaunching(application)
        XCTAssertEqual(application.appearance?.name, .darkAqua)

        ApplicationAppearanceController.apply(.light)
        XCTAssertEqual(application.appearance?.name, .aqua)
    }
}
