import AppKit
import XCTest
@testable import Keira

final class SettingsCategoryTests: XCTestCase {
  func testInheritedSettingsAppearAfterExplicitChoices() {
    XCTAssertEqual(ApplicationAppearance.allCases.last, .system)
    XCTAssertEqual(WallpaperHoverMotionMode.allCases.last, .sameAsNormal)
  }

  func testEveryPageAppearsOnceWithFrequentControlsFirst() {
    var expected = Set(SettingsCategory.allCases)
    if #unavailable(macOS 26) { expected.remove(.translation) }
    let pages = SettingsCategory.matches("")
    XCTAssertEqual(Set(pages), expected)
    XCTAssertEqual(pages.count, expected.count)
    XCTAssertEqual(Array(pages.prefix(4)), [.general, .playback, .performance, .motion])
    XCTAssertEqual(SettingsCategory.matches("behavior").first, .playback)
    XCTAssertEqual(SettingsCategory.matches("sunset location"), [.automation])
    XCTAssertEqual(SettingsCategory.matches("screensaver repair"), [.systemIntegration])
  }

  func testSettingsSearchFindsActionsOutsideTheMainRows() {
    XCTAssertEqual(SettingsCategory.matches("renderer log"), [.about])
    XCTAssertEqual(SettingsCategory.matches("steam repair"), [.steam])
    XCTAssertEqual(SettingsCategory.matches("bundle identifier"), [.applicationRules])
    XCTAssertEqual(SettingsCategory.matches("window coverage"), [.playback])
    for term in ["wallpaper access", "synced lyrics", "album artwork", "media players", "weather"] {
      XCTAssertEqual(SettingsCategory.matches(term), [.wallpaperAccess])
    }
    XCTAssertEqual(SettingsCategory.matches("hover"), [.motion])
    XCTAssertEqual(SettingsCategory.matches("global shortcuts"), [.hotkeys])
  }

  func testBackAndForwardTrackPaneChangesAndDiscardTheOldBranch() {
    var history = SettingsHistory()
    XCTAssertFalse(history.canGoBack)
    XCTAssertFalse(history.canGoForward)
    XCTAssertEqual(history.navigate(.back, from: .motion), .motion)
    XCTAssertEqual(history.navigate(.select(.performance), from: .motion), .performance)
    XCTAssertEqual(history.navigate(.select(.automation), from: .performance), .automation)
    XCTAssertEqual(history.navigate(.back, from: .automation), .performance)
    XCTAssertEqual(history.navigate(.select(.performance), from: .performance), .performance)
    XCTAssertTrue(history.canGoForward)
    XCTAssertEqual(history.navigate(.forward, from: .performance), .automation)
    XCTAssertEqual(history.navigate(.back, from: .automation), .performance)
    XCTAssertEqual(history.navigate(.select(.about), from: .performance), .about)
    XCTAssertFalse(history.canGoForward)
    XCTAssertEqual(history.navigate(.forward, from: .about), .about)
    XCTAssertEqual(history.navigate(.back, from: .about), .performance)
    XCTAssertEqual(history.navigate(.back, from: .performance), .motion)
    XCTAssertFalse(history.canGoBack)
  }

  @MainActor
  func testEveryCategoryHasADistinctAvailableSidebarSymbol() {
    let symbols = SettingsCategory.allCases.map(\.systemImage)
    XCTAssertEqual(Set(symbols).count, symbols.count)
    for symbol in symbols {
      XCTAssertNotNil(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), symbol)
    }
  }
}
