import Foundation
import XCTest

@testable import Keira

final class UserSettingsTests: XCTestCase {
  #if !DEBUG
  @MainActor
  func testReleaseLeavesDebugPairingPreferenceUntouched() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let key = "companion.allowsMobileHosting"
    for value in [nil, true, false] as [Bool?] {
      defaults.set(value, forKey: key)
      let settings = UserSettings(defaults: defaults)
      settings.reducesRenderingOnBattery.toggle()
      XCTAssertEqual(defaults.object(forKey: key) as? Bool, value)
    }
  }
  #endif

  @MainActor
  func testNewPlaybackAppearanceMotionAndDisplayDefaultsAreConsistent() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = UserSettings(defaults: defaults)

    XCTAssertEqual(settings.visibleApplicationBehavior, .pause)
    XCTAssertEqual(settings.windowCoverageThresholdPercent, 60)
    XCTAssertEqual(settings.fullscreenApplicationBehavior, .pause)
    XCTAssertEqual(settings.audioPlayingBehavior, .keepRunning)
    XCTAssertEqual(settings.batteryPowerBehavior, .keepRunning)
    XCTAssertEqual(settings.lowBatteryRule, LowBatteryPlaybackRule())
    XCTAssertNil(settings.playbackPreferences.lowBatteryRule)
    XCTAssertFalse(settings.reducesRenderingOnBattery)
    XCTAssertNil(settings.playbackPreferences.batteryRenderLimits)
    XCTAssertEqual(settings.lowPowerModeBehavior, .pause)
    XCTAssertEqual(settings.displaySleepBehavior, .stopAndRelease)
    XCTAssertEqual(settings.appearance, .system)
    XCTAssertTrue(settings.respectsSystemReduceMotion)
    XCTAssertEqual(settings.libraryPreviewMotion, .animated)
    XCTAssertEqual(settings.libraryPreviewHoverMotion, .sameAsNormal)
    XCTAssertEqual(settings.inspectorPreviewMotion, .animated)
    XCTAssertEqual(settings.inspectorPreviewHoverMotion, .sameAsNormal)
    XCTAssertEqual(settings.desktopWallpaperMotion, .animated)
    XCTAssertEqual(settings.lockScreenWallpaperMotion, .animated)
    XCTAssertEqual(settings.renderResolutionScale, .automatic)
    XCTAssertEqual(settings.displayMode, .allDisplays)
    XCTAssertTrue(settings.displayAssignments.isEmpty)
    XCTAssertTrue(settings.displayProfiles.isEmpty)
    XCTAssertEqual(settings.librarySortField, .dateSubscribed)
    XCTAssertEqual(settings.librarySortDirection, .descending)
    XCTAssertTrue(settings.hidesDockIcon)
    XCTAssertTrue(settings.includesMacOSWallpapers)
    XCTAssertFalse(settings.showsMatureContent)
    XCTAssertTrue(settings.hidesMatureContent)
    XCTAssertTrue(settings.enablesWorkshopDiscovery)
    XCTAssertTrue(settings.allowsInteraction)
    XCTAssertTrue(settings.allowsWebAudioResponse)
    XCTAssertTrue(settings.muteAudio)
    XCTAssertFalse(settings.allowsWebMediaIntegration)
    #if DEBUG
    XCTAssertTrue(settings.allowsMobileCompanionHosting)
    #endif
    XCTAssertNil(settings.lastAppliedProjectID)
    XCTAssertEqual(
      RenderResolutionScale.allCases.map(\.factor),
      [1.0, 0.5, 2.0 / 3.0, 0.75, 1.0]
    )
  }

  @MainActor
  func testFirstLaunchPlaysOnBatteryAndPausesOnlyCoveredDisplays() throws {
    let suiteName = "Keira.PlaybackDefaults.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let settings = UserSettings(defaults: defaults)
    let state = PlaybackPolicyState(
      displayWindowCoverages: [
        DisplayWindowCoverage(displayID: 1, displayName: "Main", coveredFraction: 0.60),
        DisplayWindowCoverage(displayID: 2, displayName: "Other", coveredFraction: 0.59),
      ],
      isOnBatteryPower: true
    )
    for preferences in [settings.playbackPreferences, PlaybackPreferences()] {
      let decision = PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences)
      XCTAssertEqual(decision.action(forDisplayID: 1), .pause)
      XCTAssertEqual(decision.action(forDisplayID: 2), .play)
    }
  }

  @MainActor
  func testNamedDisplayProfilesPersistLayoutDefaultAndStableAssignments() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let playlistID = UUID()
    let profileID = UUID()

    var settings: UserSettings? = UserSettings(defaults: defaults)
    settings?.displayProfiles = [
      DisplayProfile(
        id: profileID,
        name: "Studio",
        layoutMode: .spanDisplays,
        defaultContent: .playlist(playlistID: playlistID),
        assignments: ["DISPLAY-A": .wallpaper(projectID: "wallpaper-1")]
      )
    ]
    settings = nil

    let profile = try XCTUnwrap(UserSettings(defaults: defaults).displayProfiles.first)
    XCTAssertEqual(profile.id, profileID)
    XCTAssertEqual(profile.name, "Studio")
    XCTAssertEqual(profile.layoutMode, .spanDisplays)
    XCTAssertEqual(profile.defaultContent, .playlist(playlistID: playlistID))
    XCTAssertEqual(profile.assignments["DISPLAY-A"], .wallpaper(projectID: "wallpaper-1"))
  }

  @MainActor
  func testDisplayAssignmentsPersistWithStableIdentifiersAndBothContentKinds() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let playlistID = UUID()

    var settings: UserSettings? = UserSettings(defaults: defaults)
    settings?.displayAssignments = [
      "DISPLAY-A": .wallpaper(projectID: "wallpaper-1"),
      "DISPLAY-B": .playlist(playlistID: playlistID),
    ]
    settings = nil

    let reloaded = UserSettings(defaults: defaults)
    XCTAssertEqual(
      reloaded.displayAssignments["DISPLAY-A"],
      .wallpaper(projectID: "wallpaper-1")
    )
    XCTAssertEqual(
      reloaded.displayAssignments["DISPLAY-B"],
      .playlist(playlistID: playlistID)
    )
  }

  @MainActor
  func testLegacyAllDisplaysAssignmentsMigrateToExplicitPerDisplayMode() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set("allDisplays", forKey: "playback.displayMode")
    defaults.set(
      try JSONEncoder().encode(["DISPLAY-A": DisplayContentAssignment.wallpaper(projectID: "one")]),
      forKey: "playback.displayAssignments.v1"
    )

    XCTAssertEqual(UserSettings(defaults: defaults).displayMode, .perDisplay)
    XCTAssertTrue(defaults.bool(forKey: "playback.didMigrateDisplayLayoutModes.v2"))
  }

  @MainActor
  func testDockHidingPreferencePersistsAndMigratesLegacyPositiveValue() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(false, forKey: "application.showsDockIcon")

    var settings: UserSettings? = UserSettings(defaults: defaults)
    XCTAssertTrue(try XCTUnwrap(settings).hidesDockIcon)

    settings?.hidesDockIcon = false
    settings = nil

    let reloaded = UserSettings(defaults: defaults)
    XCTAssertFalse(reloaded.hidesDockIcon)
    XCTAssertEqual(defaults.object(forKey: "application.showsDockIcon") as? Bool, true)
  }

  @MainActor
  func testMenuBarLaunchDefaultMigratesOnceWithoutOverridingLaterChoice() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(false, forKey: "application.hidesDockIcon")

    let settings = UserSettings(defaults: defaults)
    settings.applyMenuBarLaunchDefaultIfNeeded()
    XCTAssertTrue(settings.hidesDockIcon)

    settings.hidesDockIcon = false
    settings.applyMenuBarLaunchDefaultIfNeeded()
    XCTAssertFalse(settings.hidesDockIcon)
  }

  @MainActor
  func testNewSettingsPersistAcrossInstances() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var settings: UserSettings? = UserSettings(defaults: defaults)
    settings?.visibleApplicationBehavior = .mute
    settings?.windowCoverageThresholdPercent = 73
    settings?.fullscreenApplicationBehavior = .stopAndRelease
    settings?.audioPlayingBehavior = .pause
    settings?.batteryPowerBehavior = .pause
    settings?.frameRate = .fps120
    settings?.reducesRenderingOnBattery = true
    settings?.batteryRenderLimits = BatteryRenderLimits(frameRate: .fps30, resolutionScale: .threeQuarters)
    settings?.lowPowerModeBehavior = .mute
    settings?.displaySleepBehavior = .pause
    settings?.appearance = .dark
    settings?.respectsSystemReduceMotion = false
    settings?.libraryPreviewMotion = .still
    settings?.libraryPreviewHoverMotion = .animated
    settings?.inspectorPreviewMotion = .still
    settings?.inspectorPreviewHoverMotion = .still
    settings?.desktopWallpaperMotion = .still
    settings?.lockScreenWallpaperMotion = .still
    settings?.renderResolutionScale = .half
    settings?.displayMode = .primaryDisplay
    settings?.librarySortField = .title
    settings?.librarySortDirection = .ascending
    settings?.enablesWorkshopDiscovery = false
    settings?.allowsInteraction = false
    settings?.allowsWebAudioResponse = false
    #if DEBUG
    settings?.allowsMobileCompanionHosting = false
    #endif
    settings?.includesMacOSWallpapers = false
    settings?.hidesMatureContent = false
    settings?.lastAppliedProjectID = "macos-aerial:example"
    settings = nil

    let reloaded = UserSettings(defaults: defaults)
    XCTAssertEqual(reloaded.visibleApplicationBehavior, .mute)
    XCTAssertEqual(reloaded.windowCoverageThresholdPercent, 73)
    XCTAssertEqual(reloaded.fullscreenApplicationBehavior, .stopAndRelease)
    XCTAssertEqual(reloaded.audioPlayingBehavior, .pause)
    XCTAssertEqual(reloaded.batteryPowerBehavior, .pause)
    XCTAssertEqual(reloaded.playbackPreferences.frameRate, .fps120)
    XCTAssertTrue(reloaded.reducesRenderingOnBattery)
    XCTAssertEqual(
      reloaded.playbackPreferences.batteryRenderLimits,
      BatteryRenderLimits(frameRate: .fps30, resolutionScale: .threeQuarters)
    )
    XCTAssertEqual(reloaded.lowPowerModeBehavior, .mute)
    XCTAssertEqual(reloaded.displaySleepBehavior, .pause)
    XCTAssertEqual(reloaded.appearance, .dark)
    XCTAssertFalse(reloaded.respectsSystemReduceMotion)
    XCTAssertEqual(reloaded.libraryPreviewMotion, .still)
    XCTAssertEqual(reloaded.libraryPreviewHoverMotion, .animated)
    XCTAssertEqual(reloaded.inspectorPreviewMotion, .still)
    XCTAssertEqual(reloaded.inspectorPreviewHoverMotion, .still)
    XCTAssertEqual(reloaded.desktopWallpaperMotion, .still)
    XCTAssertEqual(reloaded.lockScreenWallpaperMotion, .still)
    XCTAssertEqual(reloaded.renderResolutionScale, .half)
    XCTAssertEqual(reloaded.displayMode, .primaryDisplay)
    XCTAssertEqual(reloaded.librarySortField, .title)
    XCTAssertEqual(reloaded.librarySortDirection, .ascending)
    XCTAssertFalse(reloaded.enablesWorkshopDiscovery)
    XCTAssertFalse(reloaded.allowsInteraction)
    XCTAssertFalse(reloaded.allowsWebAudioResponse)
    #if DEBUG
    XCTAssertFalse(reloaded.allowsMobileCompanionHosting)
    #endif
    XCTAssertFalse(reloaded.includesMacOSWallpapers)
    XCTAssertTrue(reloaded.showsMatureContent)
    XCTAssertFalse(reloaded.hidesMatureContent)
    XCTAssertEqual(reloaded.lastAppliedProjectID, "macos-aerial:example")
  }

  @MainActor
  func testInvalidLibrarySortPreferencesFallBackToNewestSubscriptionFirst() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set("not-a-sort-field", forKey: "library.sortField")
    defaults.set("sideways", forKey: "library.sortDirection")

    let settings = UserSettings(defaults: defaults)

    XCTAssertEqual(settings.librarySortField, .dateSubscribed)
    XCTAssertEqual(settings.librarySortDirection, .descending)
  }

  @MainActor
  func testWindowCoverageThresholdClampsPersistedAndAssignedValues() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(150, forKey: "playback.windowCoverageThresholdPercent")

    var settings: UserSettings? = UserSettings(defaults: defaults)
    XCTAssertEqual(settings?.windowCoverageThresholdPercent, 100)

    settings?.windowCoverageThresholdPercent = 0
    XCTAssertEqual(settings?.windowCoverageThresholdPercent, 1)
    settings = nil

    XCTAssertEqual(UserSettings(defaults: defaults).windowCoverageThresholdPercent, 1)
  }

  @MainActor
  func testLegacyPlaybackPreferencesMigrateIntoActionMenus() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set("stopAndRelease", forKey: "playback.fullscreenBehavior")
    defaults.set(true, forKey: "playback.pauseOnBattery")
    defaults.set(true, forKey: "playback.pauseInLowPowerMode")

    let settings = UserSettings(defaults: defaults)

    XCTAssertEqual(settings.fullscreenApplicationBehavior, .stopAndRelease)
    XCTAssertEqual(settings.batteryPowerBehavior, .pause)
    XCTAssertEqual(settings.lowPowerModeBehavior, .pause)
  }

  @MainActor
  func testLowBatteryRulePersistsSeparatelyFromUnpluggedBehavior() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = UserSettings(defaults: defaults)
    settings.batteryPowerBehavior = .keepRunning
    settings.lowBatteryRule = .init(behavior: .stopAndRelease, threshold: .percent30)

    let reloaded = UserSettings(defaults: defaults)
    XCTAssertEqual(reloaded.batteryPowerBehavior, .keepRunning)
    XCTAssertEqual(reloaded.playbackPreferences.lowBatteryRule, settings.lowBatteryRule)
    reloaded.lowBatteryRule.behavior = .keepRunning
    XCTAssertNil(UserSettings(defaults: defaults).playbackPreferences.lowBatteryRule)
  }

  @MainActor
  func testIntegrationPreferencesDefaultToEnabled() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = UserSettings(defaults: defaults)

    XCTAssertTrue(settings.syncSystemWallpaper)
    XCTAssertTrue(settings.syncScreenSaver)
  }

  @MainActor
  func testIntegrationPreferencesPersistAcrossInstances() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var settings: UserSettings? = UserSettings(defaults: defaults)
    settings?.syncSystemWallpaper = false
    settings?.syncScreenSaver = false
    settings = nil

    let reloaded = UserSettings(defaults: defaults)
    XCTAssertFalse(reloaded.syncSystemWallpaper)
    XCTAssertFalse(reloaded.syncScreenSaver)
  }

  @MainActor
  func testApplyOnSelectionDefaultsOffAndPersists() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var settings: UserSettings? = UserSettings(defaults: defaults)
    XCTAssertFalse(try XCTUnwrap(settings).appliesWallpaperOnSelection)

    settings?.appliesWallpaperOnSelection = true
    settings = nil

    let reloaded = UserSettings(defaults: defaults)
    XCTAssertTrue(reloaded.appliesWallpaperOnSelection)
  }

  @MainActor
  func testUnsupportedWindowsCompanionStaysDisabledForLegacyOptIn() throws {
    let suiteName = "Keira.UserSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(true, forKey: "companion.automaticallySync")
    defaults.set("http://legacy-windows-companion.local", forKey: "companion.baseURL")

    let settings = UserSettings(defaults: defaults)

    XCTAssertFalse(settings.automaticallySyncCompanion)
  }
}
