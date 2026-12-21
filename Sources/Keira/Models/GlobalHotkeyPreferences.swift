import Carbon
import Foundation
import Observation

enum GlobalHotkeyAction: String, CaseIterable, Codable, Identifiable {
  case togglePlayback
  case previousWallpaper
  case nextWallpaper

  var id: String { rawValue }

  var title: String {
    switch self {
    case .togglePlayback: "Pause or Resume"
    case .previousWallpaper: "Previous Wallpaper"
    case .nextWallpaper: "Next Wallpaper"
    }
  }
}

enum GlobalHotkeyKey: String, CaseIterable, Codable, Identifiable {
  case p
  case space
  case leftArrow
  case rightArrow
  case pageUp
  case pageDown
  case openBracket
  case closeBracket

  var id: String { rawValue }

  var title: String {
    switch self {
    case .p: "P"
    case .space: "Space"
    case .leftArrow: "Left Arrow"
    case .rightArrow: "Right Arrow"
    case .pageUp: "Page Up"
    case .pageDown: "Page Down"
    case .openBracket: "["
    case .closeBracket: "]"
    }
  }

  var displaySymbol: String {
    switch self {
    case .leftArrow: "←"
    case .rightArrow: "→"
    case .pageUp: "⇞"
    case .pageDown: "⇟"
    case .space: "Space"
    default: title
    }
  }

  var keyCode: UInt32 {
    switch self {
    case .p: UInt32(kVK_ANSI_P)
    case .space: UInt32(kVK_Space)
    case .leftArrow: UInt32(kVK_LeftArrow)
    case .rightArrow: UInt32(kVK_RightArrow)
    case .pageUp: UInt32(kVK_PageUp)
    case .pageDown: UInt32(kVK_PageDown)
    case .openBracket: UInt32(kVK_ANSI_LeftBracket)
    case .closeBracket: UInt32(kVK_ANSI_RightBracket)
    }
  }
}

enum GlobalHotkeyModifiers: String, CaseIterable, Codable, Identifiable {
  case commandOption
  case commandShift
  case controlOption
  case controlShift

  var id: String { rawValue }

  var title: String {
    switch self {
    case .commandOption: "Command + Option"
    case .commandShift: "Command + Shift"
    case .controlOption: "Control + Option"
    case .controlShift: "Control + Shift"
    }
  }

  var displaySymbol: String {
    switch self {
    case .commandOption: "⌘⌥"
    case .commandShift: "⌘⇧"
    case .controlOption: "⌃⌥"
    case .controlShift: "⌃⇧"
    }
  }

  var carbonFlags: UInt32 {
    switch self {
    case .commandOption: UInt32(cmdKey | optionKey)
    case .commandShift: UInt32(cmdKey | shiftKey)
    case .controlOption: UInt32(controlKey | optionKey)
    case .controlShift: UInt32(controlKey | shiftKey)
    }
  }
}

struct GlobalHotkeyShortcut: Codable, Equatable {
  var isEnabled: Bool
  var key: GlobalHotkeyKey
  var modifiers: GlobalHotkeyModifiers

  var displayName: String {
    "\(modifiers.displaySymbol)\(key.displaySymbol)"
  }
}

@MainActor
@Observable
final class GlobalHotkeyPreferences {
  var togglePlayback: GlobalHotkeyShortcut { didSet { persist() } }
  var previousWallpaper: GlobalHotkeyShortcut { didSet { persist() } }
  var nextWallpaper: GlobalHotkeyShortcut { didSet { persist() } }

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var isLoading = true
  @ObservationIgnored var onChange: (() -> Void)?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    togglePlayback = Self.load(
      action: .togglePlayback,
      defaults: defaults,
      fallback: GlobalHotkeyShortcut(
        isEnabled: true,
        key: .p,
        modifiers: .commandOption
      )
    )
    previousWallpaper = Self.load(
      action: .previousWallpaper,
      defaults: defaults,
      fallback: GlobalHotkeyShortcut(
        isEnabled: true,
        key: .leftArrow,
        modifiers: .commandOption
      )
    )
    nextWallpaper = Self.load(
      action: .nextWallpaper,
      defaults: defaults,
      fallback: GlobalHotkeyShortcut(
        isEnabled: true,
        key: .rightArrow,
        modifiers: .commandOption
      )
    )
    isLoading = false
  }

  func shortcut(for action: GlobalHotkeyAction) -> GlobalHotkeyShortcut {
    switch action {
    case .togglePlayback: togglePlayback
    case .previousWallpaper: previousWallpaper
    case .nextWallpaper: nextWallpaper
    }
  }

  func update(_ shortcut: GlobalHotkeyShortcut, for action: GlobalHotkeyAction) {
    switch action {
    case .togglePlayback: togglePlayback = shortcut
    case .previousWallpaper: previousWallpaper = shortcut
    case .nextWallpaper: nextWallpaper = shortcut
    }
  }

  private func persist() {
    guard !isLoading else { return }
    for action in GlobalHotkeyAction.allCases {
      guard let data = try? JSONEncoder().encode(shortcut(for: action)) else { continue }
      defaults.set(data, forKey: Self.key(for: action))
    }
    onChange?()
  }

  private static func load(
    action: GlobalHotkeyAction,
    defaults: UserDefaults,
    fallback: GlobalHotkeyShortcut
  ) -> GlobalHotkeyShortcut {
    guard let data = defaults.data(forKey: key(for: action)),
          let value = try? JSONDecoder().decode(GlobalHotkeyShortcut.self, from: data)
    else { return fallback }
    return value
  }

  private static func key(for action: GlobalHotkeyAction) -> String {
    "hotkeys.global.\(action.rawValue)"
  }
}

enum LibraryNavigationShortcutPolicy {
  static func handlesPlainArrow(isCompact: Bool) -> Bool {
    isCompact
  }
}
