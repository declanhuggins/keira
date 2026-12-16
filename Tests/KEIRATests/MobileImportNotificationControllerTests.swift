import XCTest
@testable import KEIRA

final class MobileImportNotificationControllerTests: XCTestCase {
    @MainActor
    func testUnbundledHostCanStartWithoutNotificationCenter() async throws {
        try XCTSkipIf(Bundle.main.bundleURL.pathExtension == "app")
        let status = await MobileImportNotificationController.shared.authorization()
        XCTAssertEqual(status, .disabled)
    }

    func testTransferMilestonesAreBucketedAndCompletionIsNotDuplicated() {
        var tracker = MobileTransferNotificationTracker()

        XCTAssertTrue(tracker.shouldPublish(itemID: "1234", percent: 0))
        XCTAssertFalse(tracker.shouldPublish(itemID: "1234", percent: 12))
        XCTAssertTrue(tracker.shouldPublish(itemID: "1234", percent: 25))
        XCTAssertFalse(tracker.shouldPublish(itemID: "1234", percent: 49))
        XCTAssertTrue(tracker.shouldPublish(itemID: "1234", percent: 50))
        XCTAssertTrue(tracker.shouldPublish(itemID: "1234", percent: 75))
        XCTAssertTrue(tracker.shouldPublish(itemID: "1234", percent: 100))
        XCTAssertFalse(tracker.shouldPublish(itemID: "1234", percent: 100))
    }

    func testNewRequestResetsTransferMilestones() {
        var tracker = MobileTransferNotificationTracker()
        XCTAssertTrue(tracker.shouldPublish(itemID: "1234", percent: 100))
        XCTAssertFalse(tracker.shouldPublish(itemID: "1234", percent: 100))

        tracker.reset(itemID: "1234")

        XCTAssertTrue(tracker.shouldPublish(itemID: "1234", percent: 0))
        XCTAssertTrue(tracker.shouldPublish(itemID: "1234", percent: 100))
    }
}
