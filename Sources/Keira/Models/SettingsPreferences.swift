import Foundation

/// A single vocabulary for every automatic playback condition.
enum AutomaticPlaybackBehavior: String, Codable, CaseIterable, Sendable {
  case keepRunning
  case mute
  case pause
  case stopAndRelease
}

/// Retained as a source-compatible name while existing preferences migrate to
/// the shared automatic-playback action model.
typealias FullscreenPlaybackBehavior = AutomaticPlaybackBehavior

enum ApplicationAppearance: String, Codable, CaseIterable, Sendable {
  case dark
  case light
  case system
}

enum RenderResolutionScale: String, Codable, CaseIterable, Sendable {
  case automatic
  case half
  case twoThirds
  case threeQuarters
  case native

  var factor: Double {
    switch self {
    case .automatic: 1.0
    case .half: 0.5
    case .twoThirds: 2.0 / 3.0
    case .threeQuarters: 0.75
    case .native: 1.0
    }
  }
}

enum WallpaperDisplayMode: String, Codable, CaseIterable, Sendable {
  /// Each display may use its own stable assignment, falling back to the
  /// default wallpaper when no explicit assignment exists.
  case perDisplay
  /// Clone the default wallpaper into an independent renderer on every display.
  case allDisplays
  /// Render one desktop surface across the union of connected displays.
  case spanDisplays
  case primaryDisplay
}
