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
        let toast = CGSize(width: 200, height: 38)
        XCTAssertEqual(NoticeToast.toolbarOffset(size: toast, room: room), -57)
        let narrow = LibraryShellMetrics.centeredNoticeWidth(windowWidth: 880, titleEnd: 380, showsActions: true)
        XCTAssertEqual(NoticeToast.toolbarOffset(size: toast, room: narrow), 0)
        let actions = LibraryShellMetrics.centeredNoticeWidth(windowWidth: 700, titleEnd: 180, showsActions: true)
        XCTAssertEqual(NoticeToast.toolbarOffset(size: toast, room: actions), 0)
        XCTAssertEqual(NoticeToast.toolbarOffset(size: CGSize(width: 200, height: 62), room: room), 0)
        XCTAssertEqual(NoticeToast.toolbarOffset(size: toast, room: 0), 0)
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
