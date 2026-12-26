import Foundation

/// The authored motion state for a preview or wallpaper surface. System
/// Reduce Motion is resolved separately so users can keep their preferred
/// configuration while macOS temporarily suppresses animation.
enum WallpaperMotionMode: String, Codable, CaseIterable, Sendable {
  case still
  case animated

  var title: String {
    switch self {
    case .still: "Still"
    case .animated: "Animated"
    }
  }
}

/// Hover can inherit the resting state or deliberately invert it. This makes
/// both useful discovery patterns possible: animate only on hover, or reveal a
/// clean still frame while an otherwise animated library is being inspected.
enum WallpaperHoverMotionMode: String, Codable, CaseIterable, Sendable {
  case sameAsNormal
  case still
  case animated

  var title: String {
    switch self {
    case .sameAsNormal: "Same as Normal"
    case .still: "Still"
    case .animated: "Animated"
    }
  }
}

enum MotionPreferenceResolver {
  static func allowsMotion(
    mode: WallpaperMotionMode,
    respectsSystemReduceMotion: Bool,
    systemReduceMotionEnabled: Bool
  ) -> Bool {
    guard !(respectsSystemReduceMotion && systemReduceMotionEnabled) else {
      return false
    }
    return mode == .animated
  }

  static func allowsPreviewMotion(
    normalMode: WallpaperMotionMode,
    hoverMode: WallpaperHoverMotionMode,
    isHovered: Bool,
    respectsSystemReduceMotion: Bool,
    systemReduceMotionEnabled: Bool
  ) -> Bool {
    let resolvedMode: WallpaperMotionMode
    if isHovered {
      switch hoverMode {
      case .sameAsNormal: resolvedMode = normalMode
      case .still: resolvedMode = .still
      case .animated: resolvedMode = .animated
      }
    } else {
      resolvedMode = normalMode
    }

    return allowsMotion(
      mode: resolvedMode,
      respectsSystemReduceMotion: respectsSystemReduceMotion,
      systemReduceMotionEnabled: systemReduceMotionEnabled
    )
  }

  /// Reduced motion is a ceiling on playback, not a replacement for stronger
  /// lifecycle policy. Stop/release and explicit pause decisions therefore
  /// remain intact, while play and mute settle on a visible frozen frame.
  static func desktopPlaybackAction(
    _ action: PlaybackPolicyAction,
    mode: WallpaperMotionMode,
    respectsSystemReduceMotion: Bool,
    systemReduceMotionEnabled: Bool
  ) -> PlaybackPolicyAction {
    guard !allowsMotion(
      mode: mode,
      respectsSystemReduceMotion: respectsSystemReduceMotion,
      systemReduceMotionEnabled: systemReduceMotionEnabled
    ) else {
      return action
    }

    return switch action {
    case .play, .mute: .pause
    case .pause, .stopAndRelease: action
    }
  }
}
