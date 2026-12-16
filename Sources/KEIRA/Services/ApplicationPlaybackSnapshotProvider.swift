import AppKit
import CoreGraphics

/// Public WindowServer metadata normalized into a value that can be classified
/// and regression-tested without querying the live desktop.
struct ApplicationWindowObservation: Equatable, Sendable {
    var ownerPID: pid_t
    var layer: Int
    var alpha: Double
    var bounds: CGRect
    var isOnScreen: Bool
}

struct ApplicationWindowActivity: Equatable, Sendable {
    var visiblePIDs: Set<pid_t>
    var fullscreenPIDs: Set<pid_t>
    /// Entries are aligned with the `displayBounds` passed to `classify`.
    var fullscreenPIDsByDisplay: [Set<pid_t>]
    /// Fractions are aligned with the `displayBounds` passed to `classify`.
    var coverageFractionsByDisplay: [Double]
    var displayCoverages: [DisplayWindowCoverage]

    init(
        visiblePIDs: Set<pid_t>,
        fullscreenPIDs: Set<pid_t>,
        fullscreenPIDsByDisplay: [Set<pid_t>] = [],
        coverageFractionsByDisplay: [Double] = [],
        displayCoverages: [DisplayWindowCoverage] = []
    ) {
        self.visiblePIDs = visiblePIDs
        self.fullscreenPIDs = fullscreenPIDs
        self.fullscreenPIDsByDisplay = fullscreenPIDsByDisplay
        self.coverageFractionsByDisplay = coverageFractionsByDisplay
        self.displayCoverages = displayCoverages
    }
}

/// Window coverage for one physical or virtual display.
struct DisplayWindowCoverage: Identifiable, Equatable, Sendable {
    var displayID: UInt32
    var displayName: String
    /// Normalized to the closed range 0...1.
    var coveredFraction: Double
    var isFullscreen: Bool = false

    var id: UInt32 { displayID }
    var coveredPercent: Int { Int((coveredFraction * 100).rounded()) }
}

/// Restricts WindowServer results to windows owned by user-facing applications.
/// This lets regular panels and utility windows count while excluding desktop
/// layers, system overlays, and Keira's own renderer surfaces.
enum ApplicationWindowActivityClassifier {
    private static let maximumApplicationWindowLayer = 24
    private static let minimumVisibleDimension: CGFloat = 32

    static func classify(
        observations: [ApplicationWindowObservation],
        displayBounds: [CGRect],
        eligiblePIDs: Set<pid_t>,
        excludedPIDs: Set<pid_t>
    ) -> ApplicationWindowActivity {
        var visiblePIDs: Set<pid_t> = []
        var fullscreenPIDs: Set<pid_t> = []
        var fullscreenPIDsByDisplay = Array(repeating: Set<pid_t>(), count: displayBounds.count)
        var visibleWindowBounds: [CGRect] = []

        for observation in observations {
            guard
                observation.isOnScreen,
                eligiblePIDs.contains(observation.ownerPID),
                !excludedPIDs.contains(observation.ownerPID),
                (0...maximumApplicationWindowLayer).contains(observation.layer),
                observation.alpha > 0,
                observation.bounds.width >= minimumVisibleDimension,
                observation.bounds.height >= minimumVisibleDimension,
                displayBounds.contains(where: {
                    let intersection = $0.intersection(observation.bounds)
                    return !intersection.isNull
                        && intersection.width >= minimumVisibleDimension
                        && intersection.height >= minimumVisibleDimension
                })
            else {
                continue
            }

            visiblePIDs.insert(observation.ownerPID)
            visibleWindowBounds.append(observation.bounds)
            // Fullscreen is a property of a normal application window, not a
            // floating palette that happens to cover a display.
            if observation.layer == 0 {
                for (index, bounds) in displayBounds.enumerated()
                where approximatelyEqual(observation.bounds, bounds, tolerance: 2) {
                    fullscreenPIDs.insert(observation.ownerPID)
                    fullscreenPIDsByDisplay[index].insert(observation.ownerPID)
                }
            }
        }

        return ApplicationWindowActivity(
            visiblePIDs: visiblePIDs,
            fullscreenPIDs: fullscreenPIDs,
            fullscreenPIDsByDisplay: fullscreenPIDsByDisplay,
            coverageFractionsByDisplay: displayBounds.map { displayBounds in
                coverageFraction(of: displayBounds, by: visibleWindowBounds)
            }
        )
    }

    /// Computes the exact union area of axis-aligned window rectangles clipped
    /// to a display. Coordinate compression keeps overlapping windows from
    /// inflating the result while remaining deterministic for tests.
    private static func coverageFraction(
        of displayBounds: CGRect,
        by windowBounds: [CGRect]
    ) -> Double {
        guard displayBounds.width > 0, displayBounds.height > 0 else { return 0 }
        let clipped = windowBounds.compactMap { bounds -> CGRect? in
            let intersection = displayBounds.intersection(bounds)
            guard !intersection.isNull, !intersection.isEmpty else { return nil }
            return intersection
        }
        guard !clipped.isEmpty else { return 0 }

        let xCoordinates = Set(clipped.flatMap { [$0.minX, $0.maxX] }).sorted()
        var coveredArea: CGFloat = 0
        for (minimumX, maximumX) in zip(xCoordinates, xCoordinates.dropFirst()) {
            let width = maximumX - minimumX
            guard width > 0 else { continue }
            let yRanges = clipped.compactMap { rectangle -> ClosedRange<CGFloat>? in
                guard rectangle.minX < maximumX, rectangle.maxX > minimumX else { return nil }
                return rectangle.minY...rectangle.maxY
            }.sorted { lhs, rhs in
                lhs.lowerBound == rhs.lowerBound
                    ? lhs.upperBound < rhs.upperBound
                    : lhs.lowerBound < rhs.lowerBound
            }
            guard var merged = yRanges.first else { continue }
            var coveredHeight: CGFloat = 0
            for range in yRanges.dropFirst() {
                if range.lowerBound <= merged.upperBound {
                    merged = merged.lowerBound...max(merged.upperBound, range.upperBound)
                } else {
                    coveredHeight += merged.upperBound - merged.lowerBound
                    merged = range
                }
            }
            coveredHeight += merged.upperBound - merged.lowerBound
            coveredArea += width * coveredHeight
        }

        return min(max(Double(coveredArea / (displayBounds.width * displayBounds.height)), 0), 1)
    }

    private static func approximatelyEqual(
        _ lhs: CGRect,
        _ rhs: CGRect,
        tolerance: CGFloat
    ) -> Bool {
        abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }
}

/// One public-API application observation used by playback policy.
struct ApplicationPlaybackSnapshot: Equatable, Sendable {
    var ruleState: ApplicationRuleState
    var isAnyOtherApplicationVisible: Bool
    var isFrontmostApplicationFullscreen: Bool
    var displayCoverages: [DisplayWindowCoverage]

    static let empty = ApplicationPlaybackSnapshot(
        ruleState: ApplicationRuleState(),
        isAnyOtherApplicationVisible: false,
        isFrontmostApplicationFullscreen: false,
        displayCoverages: []
    )

    init(
        ruleState: ApplicationRuleState,
        isAnyOtherApplicationVisible: Bool = false,
        isFrontmostApplicationFullscreen: Bool,
        displayCoverages: [DisplayWindowCoverage] = []
    ) {
        self.ruleState = ruleState
        self.isAnyOtherApplicationVisible = isAnyOtherApplicationVisible
        self.isFrontmostApplicationFullscreen = isFrontmostApplicationFullscreen
        self.displayCoverages = displayCoverages
    }
}

/// Captures running, focused, and fullscreen application state without
/// Accessibility permission, process injection, or private APIs.
@MainActor
enum ApplicationPlaybackSnapshotProvider {
    static func capture() -> ApplicationPlaybackSnapshot {
        let workspace = NSWorkspace.shared
        let runningApplications = workspace.runningApplications
        let frontmostPID = workspace.frontmostApplication?.processIdentifier
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let excludedPIDs = Set(runningApplications.compactMap { application -> pid_t? in
            guard application.processIdentifier == currentPID
                    || application.bundleIdentifier.map(isKEIRAProcess) == true
            else {
                return nil
            }
            return application.processIdentifier
        }).union([currentPID])
        let eligiblePIDs = Set(runningApplications.compactMap { application -> pid_t? in
            guard
                !application.isTerminated,
                !application.isHidden,
                application.activationPolicy == .regular,
                !excludedPIDs.contains(application.processIdentifier)
            else {
                return nil
            }
            return application.processIdentifier
        })
        let windowActivity = applicationWindowActivity(
            eligiblePIDs: eligiblePIDs,
            excludedPIDs: excludedPIDs,
            frontmostPID: frontmostPID
        )

        let activities = runningApplications.compactMap { application -> ApplicationActivity? in
            guard
                !application.isTerminated,
                !excludedPIDs.contains(application.processIdentifier),
                let bundleIdentifier = application.bundleIdentifier
            else {
                return nil
            }

            return ApplicationActivity(
                bundleIdentifier: bundleIdentifier,
                isRunning: true,
                isFocused: application.processIdentifier == frontmostPID,
                isFullscreen: windowActivity.fullscreenPIDs.contains(application.processIdentifier)
            )
        }

        return ApplicationPlaybackSnapshot(
            ruleState: ApplicationRuleState(applications: activities),
            isAnyOtherApplicationVisible: !windowActivity.visiblePIDs.isEmpty,
            isFrontmostApplicationFullscreen: frontmostPID.map {
                !excludedPIDs.contains($0) && windowActivity.fullscreenPIDs.contains($0)
            } ?? false,
            displayCoverages: windowActivity.displayCoverages
        )
    }

    private static func applicationWindowActivity(
        eligiblePIDs: Set<pid_t>,
        excludedPIDs: Set<pid_t>,
        frontmostPID: pid_t?
    ) -> ApplicationWindowActivity {
        guard
            let windowInfo = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID
            ) as? [[String: Any]]
        else {
            return ApplicationWindowActivity(visiblePIDs: [], fullscreenPIDs: [])
        }

        let displays = NSScreen.screens.compactMap { screen -> (UInt32, String, CGRect)? in
            guard
                let screenNumber = screen.deviceDescription[
                    NSDeviceDescriptionKey("NSScreenNumber")
                ] as? NSNumber
            else {
                return nil
            }
            let displayID = screenNumber.uint32Value
            return (displayID, screen.localizedName, CGDisplayBounds(CGDirectDisplayID(displayID)))
        }

        let observations = windowInfo.compactMap { window -> ApplicationWindowObservation? in
            guard
                let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue,
                let ownerPID = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                let boundsDictionary = window[kCGWindowBounds as String] as? [String: Any],
                let windowBounds = CGRect(
                    dictionaryRepresentation: boundsDictionary as CFDictionary
                )
            else {
                return nil
            }
            return ApplicationWindowObservation(
                ownerPID: ownerPID,
                layer: layer,
                alpha: (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1,
                bounds: windowBounds,
                isOnScreen: (window[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true
            )
        }

        var activity = ApplicationWindowActivityClassifier.classify(
            observations: observations,
            displayBounds: displays.map(\.2),
            eligiblePIDs: eligiblePIDs,
            excludedPIDs: excludedPIDs
        )
        activity.displayCoverages = displays.indices.map { index in
            let display = displays[index]
            return DisplayWindowCoverage(
                displayID: display.0,
                displayName: display.1,
                coveredFraction: activity.coverageFractionsByDisplay[index],
                isFullscreen: frontmostPID.map {
                    activity.fullscreenPIDsByDisplay[index].contains($0)
                } ?? false
            )
        }
        return activity
    }

    private static func isKEIRAProcess(bundleIdentifier: String) -> Bool {
        bundleIdentifier == "com.keiraengine.keira"
            || bundleIdentifier.hasPrefix("com.keiraengine.keira.")
            || bundleIdentifier == "com.keiraengine.keira.scene-renderer"
    }
}
