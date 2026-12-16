import XCTest
@testable import KEIRA

final class ModernLibraryPresentationPhaseTests: XCTestCase {
  func testOnlyStableCompactPhaseMountsTheCompactHierarchy() {
    XCTAssertFalse(ModernLibraryPresentationPhase.full.rendersCompactContent)
    XCTAssertFalse(ModernLibraryPresentationPhase.collapsing.rendersCompactContent)
    XCTAssertTrue(ModernLibraryPresentationPhase.compact.rendersCompactContent)
    XCTAssertFalse(ModernLibraryPresentationPhase.expanding.rendersCompactContent)
  }

  func testOnlyIntermediatePhasesAreTransitions() {
    XCTAssertFalse(ModernLibraryPresentationPhase.full.isTransitioning)
    XCTAssertTrue(ModernLibraryPresentationPhase.collapsing.isTransitioning)
    XCTAssertFalse(ModernLibraryPresentationPhase.compact.isTransitioning)
    XCTAssertTrue(ModernLibraryPresentationPhase.expanding.isTransitioning)
  }

  func testCompactTitlebarControlsStayMountedThroughBothTransitions() {
    XCTAssertFalse(ModernLibraryPresentationPhase.full.showsCompactTitlebarControls)
    XCTAssertTrue(ModernLibraryPresentationPhase.collapsing.showsCompactTitlebarControls)
    XCTAssertTrue(ModernLibraryPresentationPhase.compact.showsCompactTitlebarControls)
    XCTAssertTrue(ModernLibraryPresentationPhase.expanding.showsCompactTitlebarControls)
  }

  func testStablePhaseMatchesThePersistedMode() {
    XCTAssertEqual(ModernLibraryPresentationPhase.stable(isCompact: false), .full)
    XCTAssertEqual(ModernLibraryPresentationPhase.stable(isCompact: true), .compact)
  }
}
