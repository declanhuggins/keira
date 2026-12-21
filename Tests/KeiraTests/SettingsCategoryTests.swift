import AppKit
import XCTest
@testable import Keira

final class SettingsCategoryTests: XCTestCase {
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

  @MainActor
  func testEveryCategoryHasADistinctAvailableSidebarSymbol() {
    let symbols = SettingsCategory.allCases.map(\.systemImage)
    XCTAssertEqual(Set(symbols).count, symbols.count)
    for symbol in symbols {
      XCTAssertNotNil(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), symbol)
    }
  }
}
