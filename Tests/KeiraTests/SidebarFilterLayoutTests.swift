import AppKit
import SwiftUI
import XCTest
@testable import Keira

@MainActor
final class SidebarFilterLayoutTests: XCTestCase {
    func testSelectingAndClearingFiltersKeepsRowsInPlace() {
        for width: CGFloat in [180, 216, 260] {
            let header = NSHostingView(rootView: filters(count: 0, width: width))
            let initialHeight = header.fittingSize.height
            XCTAssertGreaterThan(initialHeight, 0)
            for count in [1, 12, 0] {
                header.rootView = filters(count: count, width: width)
                header.layoutSubtreeIfNeeded()
                XCTAssertEqual(header.fittingSize.height, initialHeight, accuracy: 0.01,
                               "Filter count \(count), width \(width)")
            }
        }
    }

    private func filters(count: Int, width: CGFloat) -> some View {
        VStack(spacing: 12) {
            SidebarFiltersHeader(activeCount: count, clearHelp: "Clear", clearAccessibilityLabel: "Clear") {}
            SidebarFilterGroup(title: "Type", systemImage: "photo", activeCount: count,
                               isExpanded: .constant(true)) {
                SidebarTriStateFilterRow(title: "Video", state: count == 0 ? .any : .included) { _ in }
            }
        }
        .frame(width: width)
    }
}
