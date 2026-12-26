import Foundation

/// Both creation and update requests carry presentation state. Keep their
/// decoding identical so a process starting on the Lock Screen does not need
/// a later notification or update to discover that it is already locked.
struct WallpaperPresentationRequest: Sendable {
    let mode: String?
    let activity: String?

    init(_ value: Any?) {
        mode = value.flatMap { Self.property("presentationMode", in: $0) }
            .flatMap(Self.enumName)
        activity = value.flatMap { Self.property("activityState", in: $0) }
            .flatMap(Self.enumName)
    }

    private static func property(_ name: String, in value: Any, depth: Int = 0) -> Any? {
        guard depth < 8 else { return nil }
        let mirror = Mirror(reflecting: value)
        // Prefer the request's own field over any similarly named nested value.
        if let child = mirror.children.first(where: { $0.label == name }) {
            return unwrap(child.value)
        }
        for child in mirror.children {
            if let found = property(name, in: child.value, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    private static func unwrap(_ value: Any, depth: Int = 0) -> Any? {
        guard depth < 8 else { return nil }
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional else { return value }
        return mirror.children.first.flatMap { unwrap($0.value, depth: depth + 1) }
    }

    private static func enumName(_ value: Any) -> String? {
        if let string = value as? String { return string }
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .enum else { return nil }
        // Associated cases describe their case as a child label; payload-free
        // cases have no children and describe themselves by their case name.
        return mirror.children.first?.label ?? String(describing: value)
    }
}

/// State shared by acquire/update, workspace notifications, and policy readers.
/// The containing owner supplies synchronization; this value type is also used
/// by hermetic startup tests without XPC or a real login session.
struct WallpaperPlaybackContext: Sendable {
    var mode = "active"
    var activity = "active"
    var isScreenLocked = false
    var isDisplayAsleep = false

    mutating func apply(
        _ request: WallpaperPresentationRequest,
        previousMode: String,
        isPreview: Bool
    ) {
        guard !isPreview else { return }
        if let requestedMode = request.mode {
            mode = requestedMode
            if requestedMode == "locked" {
                isScreenLocked = true
            } else if previousMode == "locked" {
                // Only an explicit transition from this connection's locked
                // mode confirms unlock. Another desktop surface cannot do so.
                isScreenLocked = false
            }
        }
        if let requestedActivity = request.activity {
            activity = requestedActivity
            if requestedActivity == "active" { isDisplayAsleep = false }
        }
    }
}
