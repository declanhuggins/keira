import AppKit

@MainActor
enum ApplicationAppearanceController {
    private static var pendingAppearance: ApplicationAppearance = .system

    /// Records the launch appearance without touching `NSApp`. SwiftUI creates
    /// the `App` value before AppKit has installed its application singleton,
    /// so dereferencing the implicitly-unwrapped `NSApp` there traps.
    static func prepareForLaunch(_ appearance: ApplicationAppearance) {
        pendingAppearance = appearance
    }

    static func applicationDidFinishLaunching(_ application: NSApplication) {
        apply(pendingAppearance, to: application)
    }

    static func apply(_ appearance: ApplicationAppearance) {
        pendingAppearance = appearance
        guard let application = NSApp else { return }
        apply(appearance, to: application)
    }

    private static func apply(_ appearance: ApplicationAppearance, to application: NSApplication) {
        application.appearance = switch appearance {
        case .system:
            nil
        case .dark:
            NSAppearance(named: .darkAqua)
        case .light:
            NSAppearance(named: .aqua)
        }
    }
}
