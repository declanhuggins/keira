import XCTest
@testable import Keira

@MainActor
final class GlobalHotkeyPreferencesTests: XCTestCase {
  func testDefaultsMapPlaybackActionsToDistinctGlobalShortcuts() {
    let defaults = makeDefaults()
    let preferences = GlobalHotkeyPreferences(defaults: defaults)

    XCTAssertEqual(
      preferences.shortcut(for: .togglePlayback),
      GlobalHotkeyShortcut(isEnabled: true, key: .p, modifiers: .commandOption)
    )
    XCTAssertEqual(
      preferences.shortcut(for: .previousWallpaper),
      GlobalHotkeyShortcut(isEnabled: true, key: .leftArrow, modifiers: .commandOption)
    )
    XCTAssertEqual(
      preferences.shortcut(for: .nextWallpaper),
      GlobalHotkeyShortcut(isEnabled: true, key: .rightArrow, modifiers: .commandOption)
    )
  }

  func testUpdatedShortcutPersists() {
    let defaults = makeDefaults()
    let preferences = GlobalHotkeyPreferences(defaults: defaults)
    let custom = GlobalHotkeyShortcut(
      isEnabled: false,
      key: .pageDown,
      modifiers: .controlShift
    )

    preferences.update(custom, for: .nextWallpaper)

    let reloaded = GlobalHotkeyPreferences(defaults: defaults)
    XCTAssertEqual(reloaded.shortcut(for: .nextWallpaper), custom)
  }

  func testShortcutDisplayUsesMacModifierAndKeySymbols() {
    let shortcut = GlobalHotkeyShortcut(
      isEnabled: true,
      key: .leftArrow,
      modifiers: .commandOption
    )

    XCTAssertEqual(shortcut.displayName, "⌘⌥←")
  }

  func testCompactLibraryUsesPlainArrowsOnlyInCompactMode() {
    XCTAssertTrue(LibraryNavigationShortcutPolicy.handlesPlainArrow(isCompact: true))
    XCTAssertFalse(LibraryNavigationShortcutPolicy.handlesPlainArrow(isCompact: false))
  }

  private func makeDefaults() -> UserDefaults {
    let suite = "Keira.GlobalHotkeyPreferencesTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    addTeardownBlock {
      UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }
    return defaults
  }
}
