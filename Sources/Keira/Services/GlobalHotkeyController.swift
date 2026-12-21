import Carbon
import Foundation
import Observation

enum GlobalHotkeyRegistrationState: Equatable {
  case disabled
  case registered
  case duplicate(GlobalHotkeyAction)
  case unavailable(OSStatus)

  var message: String? {
    switch self {
    case .disabled, .registered:
      nil
    case .duplicate(let action):
      "This shortcut is already assigned to \(action.title)."
    case .unavailable:
      "This shortcut is already used by macOS or another app."
    }
  }
}

@MainActor
@Observable
final class GlobalHotkeyController {
  static let shared = GlobalHotkeyController()

  let preferences: GlobalHotkeyPreferences
  private(set) var states: [GlobalHotkeyAction: GlobalHotkeyRegistrationState] = [:]

  @ObservationIgnored private weak var store: WallpaperStore?
  @ObservationIgnored private var eventHandler: EventHandlerRef?
  @ObservationIgnored private var registrations: [GlobalHotkeyAction: EventHotKeyRef] = [:]

  private init(preferences: GlobalHotkeyPreferences = GlobalHotkeyPreferences()) {
    self.preferences = preferences
    preferences.onChange = { [weak self] in
      self?.registerConfiguredHotkeys()
    }
  }

  func configure(store: WallpaperStore) {
    self.store = store
    installEventHandlerIfNeeded()
    registerConfiguredHotkeys()
  }

  func state(for action: GlobalHotkeyAction) -> GlobalHotkeyRegistrationState {
    states[action] ?? .disabled
  }

  private func installEventHandlerIfNeeded() {
    guard eventHandler == nil else { return }
    var eventType = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard),
      eventKind: UInt32(kEventHotKeyPressed)
    )
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, userData -> OSStatus in
        guard let event, let userData else { return OSStatus(eventNotHandledErr) }
        let controller = Unmanaged<GlobalHotkeyController>
          .fromOpaque(userData)
          .takeUnretainedValue()
        return MainActor.assumeIsolated {
          controller.handle(event: event)
        }
      },
      1,
      &eventType,
      Unmanaged.passUnretained(self).toOpaque(),
      &eventHandler
    )
  }

  private func registerConfiguredHotkeys() {
    for reference in registrations.values {
      UnregisterEventHotKey(reference)
    }
    registrations.removeAll()
    states.removeAll()

    var owners: [GlobalHotkeyShortcutIdentity: GlobalHotkeyAction] = [:]
    for action in GlobalHotkeyAction.allCases {
      let shortcut = preferences.shortcut(for: action)
      guard shortcut.isEnabled else {
        states[action] = .disabled
        continue
      }

      let identity = GlobalHotkeyShortcutIdentity(shortcut: shortcut)
      if let owner = owners[identity] {
        states[action] = .duplicate(owner)
        continue
      }
      owners[identity] = action

      var reference: EventHotKeyRef?
      let status = RegisterEventHotKey(
        shortcut.key.keyCode,
        shortcut.modifiers.carbonFlags,
        EventHotKeyID(signature: Self.signature, id: Self.identifier(for: action)),
        GetApplicationEventTarget(),
        0,
        &reference
      )
      if status == noErr, let reference {
        registrations[action] = reference
        states[action] = .registered
      } else {
        states[action] = .unavailable(status)
      }
    }
  }

  private func handle(event: EventRef) -> OSStatus {
    var hotkeyID = EventHotKeyID(signature: 0, id: 0)
    let status = GetEventParameter(
      event,
      EventParamName(kEventParamDirectObject),
      EventParamType(typeEventHotKeyID),
      nil,
      MemoryLayout<EventHotKeyID>.size,
      nil,
      &hotkeyID
    )
    guard status == noErr,
          hotkeyID.signature == Self.signature,
          let action = Self.action(for: hotkeyID.id),
          registrations[action] != nil,
          let store
    else { return OSStatus(eventNotHandledErr) }

    switch action {
    case .togglePlayback:
      store.toggleManualPause()
    case .previousWallpaper:
      guard store.canSelectPreviousVisibleProject else { return noErr }
      store.selectPreviousVisibleProject()
    case .nextWallpaper:
      guard store.canSelectNextVisibleProject else { return noErr }
      store.selectNextVisibleProject()
    }
    return noErr
  }

  private static let signature: OSType = 0x4B454952 // “KEIR”

  private static func identifier(for action: GlobalHotkeyAction) -> UInt32 {
    switch action {
    case .togglePlayback: 1
    case .previousWallpaper: 2
    case .nextWallpaper: 3
    }
  }

  private static func action(for identifier: UInt32) -> GlobalHotkeyAction? {
    switch identifier {
    case 1: .togglePlayback
    case 2: .previousWallpaper
    case 3: .nextWallpaper
    default: nil
    }
  }
}

private struct GlobalHotkeyShortcutIdentity: Hashable {
  let keyCode: UInt32
  let modifierFlags: UInt32

  init(shortcut: GlobalHotkeyShortcut) {
    keyCode = shortcut.key.keyCode
    modifierFlags = shortcut.modifiers.carbonFlags
  }
}
