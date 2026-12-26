import XCTest

@testable import Keira

final class MotionPreferencesTests: XCTestCase {
  func testSystemReduceMotionSuppressesEveryExplicitAnimationWhenRespected() {
    XCTAssertFalse(
      MotionPreferenceResolver.allowsPreviewMotion(
        normalMode: .animated,
        hoverMode: .animated,
        isHovered: true,
        respectsSystemReduceMotion: true,
        systemReduceMotionEnabled: true
      )
    )
    XCTAssertFalse(
      MotionPreferenceResolver.allowsMotion(
        mode: .animated,
        respectsSystemReduceMotion: true,
        systemReduceMotionEnabled: true
      )
    )
  }

  func testSystemReduceMotionCanBeOverridden() {
    XCTAssertTrue(
      MotionPreferenceResolver.allowsPreviewMotion(
        normalMode: .animated,
        hoverMode: .animated,
        isHovered: true,
        respectsSystemReduceMotion: false,
        systemReduceMotionEnabled: true
      )
    )
    XCTAssertTrue(
      MotionPreferenceResolver.allowsMotion(
        mode: .animated,
        respectsSystemReduceMotion: false,
        systemReduceMotionEnabled: true
      )
    )
  }

  func testPreviewCanAnimateOnlyWhileHovered() {
    XCTAssertFalse(
      MotionPreferenceResolver.allowsPreviewMotion(
        normalMode: .still,
        hoverMode: .animated,
        isHovered: false,
        respectsSystemReduceMotion: false,
        systemReduceMotionEnabled: false
      )
    )
    XCTAssertTrue(
      MotionPreferenceResolver.allowsPreviewMotion(
        normalMode: .still,
        hoverMode: .animated,
        isHovered: true,
        respectsSystemReduceMotion: false,
        systemReduceMotionEnabled: false
      )
    )
  }

  func testPreviewCanRevealAStillOnlyWhileHovered() {
    XCTAssertTrue(
      MotionPreferenceResolver.allowsPreviewMotion(
        normalMode: .animated,
        hoverMode: .still,
        isHovered: false,
        respectsSystemReduceMotion: false,
        systemReduceMotionEnabled: false
      )
    )
    XCTAssertFalse(
      MotionPreferenceResolver.allowsPreviewMotion(
        normalMode: .animated,
        hoverMode: .still,
        isHovered: true,
        respectsSystemReduceMotion: false,
        systemReduceMotionEnabled: false
      )
    )
  }

  func testSameAsNormalPreservesTheRestingChoice() {
    for mode in WallpaperMotionMode.allCases {
      let resting = MotionPreferenceResolver.allowsPreviewMotion(
        normalMode: mode,
        hoverMode: .sameAsNormal,
        isHovered: false,
        respectsSystemReduceMotion: false,
        systemReduceMotionEnabled: false
      )
      let hovered = MotionPreferenceResolver.allowsPreviewMotion(
        normalMode: mode,
        hoverMode: .sameAsNormal,
        isHovered: true,
        respectsSystemReduceMotion: false,
        systemReduceMotionEnabled: false
      )
      XCTAssertEqual(resting, hovered)
    }
  }

  func testStillDesktopMapsPlaybackToPauseButPreservesStrongerPolicies() {
    XCTAssertEqual(resolvedDesktopAction(.play), .pause)
    XCTAssertEqual(resolvedDesktopAction(.mute), .pause)
    XCTAssertEqual(resolvedDesktopAction(.pause), .pause)
    XCTAssertEqual(resolvedDesktopAction(.stopAndRelease), .stopAndRelease)
  }

  private func resolvedDesktopAction(_ action: PlaybackPolicyAction) -> PlaybackPolicyAction {
    MotionPreferenceResolver.desktopPlaybackAction(
      action,
      mode: .still,
      respectsSystemReduceMotion: false,
      systemReduceMotionEnabled: false
    )
  }
}
