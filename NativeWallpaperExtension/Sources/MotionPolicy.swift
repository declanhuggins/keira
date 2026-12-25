// SPDX-License-Identifier: MIT
import Foundation

struct MotionPreferences: Codable, Sendable {
    var userPaused, alwaysPauseDesktop, alwaysPauseLockScreen, pauseWhenOccluded, desktopOccluded: Bool?
    var pausedDisplays: Set<UInt32>?

    func policy(for display: UInt32, context: WallpaperPlaybackContext, power: PowerReading) -> PlaybackPolicy {
        guard pausedDisplays?.contains(display) != true, userPaused != true,
              !context.isDisplayAsleep, power.thermalState != .critical,
              power.batteryLevel >= 10, power.displayBrightness >= 0.05, !power.isGameModeActive
        else { return .paused }
        if context.isScreenLocked || context.mode == "locked" {
            if alwaysPauseLockScreen == true { return .paused }
        } else if alwaysPauseDesktop == true || context.mode == "idle" || context.activity == "suspended"
                    || (pauseWhenOccluded == true && desktopOccluded == true) {
            return .paused
        }
        if power.thermalState == .serious || (power.isOnBattery && power.batteryLevel < 20) { return .minimal }
        return power.isOnBattery || power.thermalState == .fair ? .reduced : .full
    }
}

enum PlaybackPolicy: Sendable { case full, reduced, minimal, paused }

struct PowerReading: Sendable {
    var thermalState: ProcessInfo.ThermalState = .nominal
    var isOnBattery = false
    var batteryLevel = 100
    var displayBrightness: Float = 1
    var isGameModeActive = false
}
