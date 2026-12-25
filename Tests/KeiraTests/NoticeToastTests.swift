import SwiftUI
import XCTest
@testable import Keira

@MainActor
final class NoticeToastTests: XCTestCase {
    private func size(_ message: String, style: UserNotice.Style, width: CGFloat) -> CGSize {
        let toast = NoticeToast(notice: UserNotice(message: message, style: style), dismiss: {})
        return NSHostingView(rootView: toast.frame(width: width)).fittingSize
    }

    func testNoticeCentersInToolbarOnlyWhenItClearsBothEnds() {
        let room = LibraryShellMetrics.centeredNoticeWidth(windowWidth: 1240, titleEnd: 380, showsActions: true)
        func height(_ message: String, room: CGFloat, withoutTitle: CGFloat = 0) -> CGFloat {
            let notice = UserNotice(message: message, style: .success)
            let overlay = NoticeOverlay(notice: notice, dismiss: {}, toolbarRoom: room, roomWithoutTitle: withoutTitle)
            return NSHostingView(rootView: overlay.frame(width: 926)).fittingSize.height
        }

        let message = "Keira Screen Saver is already up to date."
        let single = height(message, room: room)
        XCTAssertEqual(single, 45, accuracy: 0.5)
        let wrapped = height(message, room: 240)
        XCTAssertEqual(height(message, room: 138, withoutTitle: 314), single)
        XCTAssertEqual(height(message, room: 138, withoutTitle: 240), wrapped)
        XCTAssertGreaterThan(wrapped, single)
        XCTAssertLessThan(wrapped, LibraryShellMetrics.unifiedToolbarHeight)
        let narrow = LibraryShellMetrics.centeredNoticeWidth(windowWidth: 880, titleEnd: 380, showsActions: true)
        let actions = LibraryShellMetrics.centeredNoticeWidth(windowWidth: 700, titleEnd: 180, showsActions: true)
        // The three-action toolbar has room for a two-line notice at 700 points.
        XCTAssertEqual(height(message, room: actions), wrapped, accuracy: 0.5)
        let crowded = LibraryShellMetrics.centeredNoticeWidth(windowWidth: 628, titleEnd: 180, showsActions: true)
        for gap in [narrow, crowded, 0] {
            XCTAssertEqual(height(message, room: gap), 64 + 38, accuracy: 0.5)
        }
        XCTAssertGreaterThan(height(String(repeating: message, count: 3), room: 240), 64)
    }

    func testConfirmationWrapsInCompactMode() {
        let message = "Added three wallpapers to the Evening Landscapes playlist."
        let short = size("Copied.", style: .success, width: 280)
        XCTAssertLessThan(short.height, 50)
        XCTAssertGreaterThan(size(message, style: .success, width: 280).height, short.height)
    }

    func testLongErrorsStayBoundedAndShortWarningsStayCompact() {
        let short = size("Try again.", style: .warning, width: 280)
        let long = size(String(repeating: "Could not read this file. ", count: 100),
                        style: .error, width: 280)
        XCTAssertLessThan(short.height, 100)
        XCTAssertGreaterThan(long.height, short.height)
        XCTAssertLessThanOrEqual(long.height, 200)
    }
}
