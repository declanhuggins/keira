import Foundation
import Observation

@MainActor
@Observable
final class UserSettings {
  var visibleApplicationBehavior: AutomaticPlaybackBehavior { didSet { persist() } }
  var windowCoverageThresholdPercent: Int {
    didSet {
      let clamped = min(max(windowCoverageThresholdPercent, 1), 100)
      if windowCoverageThresholdPercent != clamped {
        windowCoverageThresholdPercent = clamped
      }
      persist()
    }
  }
  var fullscreenApplicationBehavior: AutomaticPlaybackBehavior { didSet { persist() } }
  var audioPlayingBehavior: AutomaticPlaybackBehavior { didSet { persist() } }
  var batteryPowerBehavior: AutomaticPlaybackBehavior { didSet { persist() } }
  var lowBatteryRule: LowBatteryPlaybackRule { didSet { persist() } }
  var lowPowerModeBehavior: AutomaticPlaybackBehavior { didSet { persist() } }
  var displaySleepBehavior: AutomaticPlaybackBehavior { didSet { persist() } }
  var reducesRenderingOnBattery: Bool { didSet { persist() } }
  var reducesRenderingWhenHot: Bool { didSet { persist() } }
  var batteryRenderLimits: BatteryRenderLimits { didSet { persist() } }
  var frameRate: PlaybackFrameRate { didSet { persist() } }
  var quality: PlaybackQuality { didSet { persist() } }
  var sceneQualityOptions: SceneQualityOptions { didSet { persist() } }
  var renderResolutionScale: RenderResolutionScale { didSet { persist() } }
  var scaling: WallpaperScaling { didSet { persist() } }
  var muteAudio: Bool { didSet { persist() } }
  var allowsInteraction: Bool { didSet { persist() } }
  var allowsWebAudioResponse: Bool { didSet { persist() } }
  var allowsWebMediaIntegration: Bool { didSet { persist() } }
  var webMediaPlayers: Set<WebMediaPlayer> { didSet { persist() } }
  var automaticallyRefresh: Bool { didSet { persist() } }
  var appliesWallpaperOnSelection: Bool { didSet { persist() } }
  var includesMacOSWallpapers: Bool { didSet { persist() } }
  var showsMatureContent: Bool { didSet { persist() } }
  // Keep the stored preference compatible with previous releases.
  var hidesMatureContent: Bool {
    get { !showsMatureContent }
    set { showsMatureContent = !newValue }
  }
  var librarySortField: LibrarySortField { didSet { persist() } }
  var librarySortDirection: LibrarySortDirection { didSet { persist() } }
  var hidesDockIcon: Bool { didSet { persist() } }
  var appearance: ApplicationAppearance { didSet { persist() } }
  var respectsSystemReduceMotion: Bool { didSet { persist() } }
  var libraryPreviewMotion: WallpaperMotionMode { didSet { persist() } }
  var libraryPreviewHoverMotion: WallpaperHoverMotionMode { didSet { persist() } }
  var inspectorPreviewMotion: WallpaperMotionMode { didSet { persist() } }
  var inspectorPreviewHoverMotion: WallpaperHoverMotionMode { didSet { persist() } }
  var desktopWallpaperMotion: WallpaperMotionMode { didSet { persist() } }
  var lockScreenWallpaperMotion: WallpaperMotionMode { didSet { persist() } }
  var displayMode: WallpaperDisplayMode { didSet { persist() } }
  var displayAssignments: [String: DisplayContentAssignment] { didSet { persist() } }
  var displayProfiles: [DisplayProfile] { didSet { persist() } }
  var syncSystemWallpaper: Bool { didSet { persist() } }
  var syncScreenSaver: Bool { didSet { persist() } }
  #if DEBUG
  var allowsMobileCompanionHosting: Bool { didSet { persist() } }
  #endif
  var automaticallySyncCompanion: Bool { didSet { persist() } }
  var companionBaseURLString: String { didSet { persist() } }
  var sceneRuntimeApplicationPath: String { didSet { persist() } }
  var sceneAssetsDirectoryPath: String { didSet { persist() } }
  var enablesExperimentalSceneRuntime: Bool { didSet { persist() } }
  var allowsSceneScripts: Bool { didSet { persist() } }
  var allowsSceneMediaIntegration: Bool { didSet { persist() } }
  var allowsSceneAudioResponse: Bool { didSet { persist() } }
  var enablesWorkshopDiscovery: Bool { didSet { persist() } }
  private(set) var customLibraryRoots: [URL]
  var lastAppliedProjectID: String? { didSet { persist() } }
  var lastAppliedDirectoryPath: String? { didSet { persist() } }

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var isLoading = true

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let playbackDefaults = PlaybackPreferences()
    visibleApplicationBehavior =
      Self.value(
        AutomaticPlaybackBehavior.self,
        key: Keys.visibleApplicationBehavior,
        defaults: defaults
      ) ?? playbackDefaults.visibleApplicationBehavior
    windowCoverageThresholdPercent =
      defaults.object(forKey: Keys.windowCoverageThresholdPercent)
      .map { _ in min(max(defaults.integer(forKey: Keys.windowCoverageThresholdPercent), 1), 100) }
      ?? 60
    fullscreenApplicationBehavior =
      Self.value(
        AutomaticPlaybackBehavior.self,
        key: Keys.fullscreenApplicationBehavior,
        defaults: defaults
      ) ?? Self.value(
        AutomaticPlaybackBehavior.self,
        key: Keys.legacyFullscreenBehavior,
        defaults: defaults
      ) ?? .pause
    audioPlayingBehavior =
      Self.value(
        AutomaticPlaybackBehavior.self,
        key: Keys.audioPlayingBehavior,
        defaults: defaults
      ) ?? .keepRunning
    batteryPowerBehavior =
      Self.value(
        AutomaticPlaybackBehavior.self,
        key: Keys.batteryPowerBehavior,
        defaults: defaults
      )
      ?? (defaults.object(forKey: Keys.legacyPauseOnBattery) as? Bool).map { $0 ? .pause : .keepRunning }
      ?? playbackDefaults.batteryPowerBehavior
    lowBatteryRule =
      Self.decode(
        LowBatteryPlaybackRule.self,
        data: defaults.data(forKey: Keys.lowBatteryRule)
      ) ?? LowBatteryPlaybackRule()
    reducesRenderingOnBattery = defaults.bool(forKey: Keys.reducesRenderingOnBattery)
    reducesRenderingWhenHot = defaults.object(forKey: Keys.reducesRenderingWhenHot) as? Bool ?? true
    batteryRenderLimits =
      defaults.data(forKey: Keys.batteryRenderLimits)
      .flatMap { try? JSONDecoder().decode(BatteryRenderLimits.self, from: $0) }
      ?? BatteryRenderLimits()
    lowPowerModeBehavior =
      Self.value(
        AutomaticPlaybackBehavior.self,
        key: Keys.lowPowerModeBehavior,
        defaults: defaults
      )
      ?? ((defaults.object(forKey: Keys.legacyPauseInLowPowerMode) as? Bool ?? true)
        ? .pause : .keepRunning)
    displaySleepBehavior =
      Self.value(
        AutomaticPlaybackBehavior.self,
        key: Keys.displaySleepBehavior,
        defaults: defaults
      ) ?? .stopAndRelease
    frameRate =
      Self.value(PlaybackFrameRate.self, key: Keys.frameRate, defaults: defaults) ?? .fps30
    quality = Self.value(PlaybackQuality.self, key: Keys.quality, defaults: defaults) ?? .high
    sceneQualityOptions =
      Self.decode(
        SceneQualityOptions.self,
        data: defaults.data(forKey: Keys.sceneQualityOptions)
      ) ?? SceneQualityOptions()
    renderResolutionScale =
      Self.value(
        RenderResolutionScale.self,
        key: Keys.renderResolutionScale,
        defaults: defaults
      ) ?? .automatic
    scaling = Self.value(WallpaperScaling.self, key: Keys.scaling, defaults: defaults) ?? .fill
    muteAudio = defaults.object(forKey: Keys.muteAudio) as? Bool ?? true
    allowsInteraction = defaults.object(forKey: Keys.allowsInteraction) as? Bool ?? true
    allowsWebAudioResponse = defaults.object(forKey: Keys.allowsWebAudioResponse) as? Bool ?? true
    webMediaPlayers = WebMediaPlayer.allowed(in: defaults)
    allowsWebMediaIntegration =
      defaults.object(forKey: Keys.allowsWebMediaIntegration) as? Bool ?? false
    automaticallyRefresh = defaults.object(forKey: Keys.automaticallyRefresh) as? Bool ?? true
    appliesWallpaperOnSelection =
      defaults.object(
        forKey: Keys.appliesWallpaperOnSelection
      ) as? Bool ?? false
    includesMacOSWallpapers =
      defaults.object(forKey: Keys.includesMacOSWallpapers) as? Bool ?? true
    showsMatureContent =
      defaults.object(forKey: Keys.showsMatureContent) as? Bool ?? false
    librarySortField =
      Self.value(
        LibrarySortField.self,
        key: Keys.librarySortField,
        defaults: defaults
      ) ?? LibraryQuery.libraryDefault.sortField
    librarySortDirection =
      Self.value(
        LibrarySortDirection.self,
        key: Keys.librarySortDirection,
        defaults: defaults
      ) ?? LibraryQuery.libraryDefault.sortDirection
    hidesDockIcon =
      defaults.object(forKey: Keys.hidesDockIcon) as? Bool
      ?? (defaults.object(forKey: Keys.legacyShowsDockIcon) as? Bool).map { !$0 }
      ?? true
    appearance =
      Self.value(
        ApplicationAppearance.self,
        key: Keys.appearance,
        defaults: defaults
      ) ?? .system
    respectsSystemReduceMotion =
      defaults.object(forKey: Keys.respectsSystemReduceMotion) as? Bool ?? true
    libraryPreviewMotion =
      Self.value(
        WallpaperMotionMode.self,
        key: Keys.libraryPreviewMotion,
        defaults: defaults
      ) ?? .animated
    libraryPreviewHoverMotion =
      Self.value(
        WallpaperHoverMotionMode.self,
        key: Keys.libraryPreviewHoverMotion,
        defaults: defaults
      ) ?? .sameAsNormal
    inspectorPreviewMotion =
      Self.value(
        WallpaperMotionMode.self,
        key: Keys.inspectorPreviewMotion,
        defaults: defaults
      ) ?? .animated
    inspectorPreviewHoverMotion =
      Self.value(
        WallpaperHoverMotionMode.self,
        key: Keys.inspectorPreviewHoverMotion,
        defaults: defaults
      ) ?? .sameAsNormal
    desktopWallpaperMotion =
      Self.value(
        WallpaperMotionMode.self,
        key: Keys.desktopWallpaperMotion,
        defaults: defaults
      ) ?? .animated
    lockScreenWallpaperMotion =
      Self.value(
        WallpaperMotionMode.self,
        key: Keys.lockScreenWallpaperMotion,
        defaults: defaults
      ) ?? .animated
    let loadedDisplayMode =
      Self.value(
        WallpaperDisplayMode.self,
        key: Keys.displayMode,
        defaults: defaults
      ) ?? .allDisplays
    let loadedDisplayAssignments = Self.decodeDisplayAssignments(
      defaults.data(forKey: Keys.displayAssignments)
    )
    displayMode =
      !defaults.bool(forKey: Keys.didMigrateDisplayLayoutModes)
        && loadedDisplayMode == .allDisplays
        && !loadedDisplayAssignments.isEmpty
      ? .perDisplay
      : loadedDisplayMode
    displayAssignments = loadedDisplayAssignments
    defaults.set(true, forKey: Keys.didMigrateDisplayLayoutModes)
    displayProfiles = Self.decodeDisplayProfiles(defaults.data(forKey: Keys.displayProfiles))
    syncSystemWallpaper = defaults.object(forKey: Keys.syncSystemWallpaper) as? Bool ?? true
    syncScreenSaver = defaults.object(forKey: Keys.syncScreenSaver) as? Bool ?? true
    #if DEBUG
    allowsMobileCompanionHosting =
      defaults.object(forKey: Keys.allowsMobileCompanionHosting) as? Bool ?? true
    #endif
    // The Windows companion is intentionally out of product scope for now.
    // Ignore legacy opt-ins so hidden UI can never leave an unsupported
    // network sync running in the background.
    automaticallySyncCompanion = false
    companionBaseURLString = defaults.string(forKey: Keys.companionBaseURL) ?? ""
    sceneRuntimeApplicationPath = defaults.string(forKey: Keys.sceneRuntimeApplicationPath) ?? ""
    sceneAssetsDirectoryPath = defaults.string(forKey: Keys.sceneAssetsDirectoryPath) ?? ""
    enablesExperimentalSceneRuntime =
      defaults.object(
        forKey: Keys.enablesExperimentalSceneRuntime
      ) as? Bool ?? true
    allowsSceneScripts = defaults.object(forKey: Keys.allowsSceneScripts) as? Bool ?? true
    allowsSceneMediaIntegration = defaults.object(forKey: Keys.allowsSceneMediaIntegration) as? Bool ?? false
    allowsSceneAudioResponse = defaults.object(forKey: Keys.allowsSceneAudioResponse) as? Bool ?? true
    enablesWorkshopDiscovery =
      defaults.object(forKey: Keys.enablesWorkshopDiscovery) as? Bool ?? true
    customLibraryRoots = (defaults.stringArray(forKey: Keys.customLibraryRoots) ?? [])
      .map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
    lastAppliedProjectID = defaults.string(forKey: Keys.lastAppliedProjectID)
    lastAppliedDirectoryPath = defaults.string(forKey: Keys.lastAppliedDirectoryPath)
    isLoading = false
  }

  var playbackPreferences: PlaybackPreferences {
    PlaybackPreferences(
      visibleApplicationBehavior: visibleApplicationBehavior,
      windowCoverageThresholdPercent: windowCoverageThresholdPercent,
      fullscreenApplicationBehavior: fullscreenApplicationBehavior,
      audioPlayingBehavior: audioPlayingBehavior,
      batteryPowerBehavior: batteryPowerBehavior,
      lowPowerModeBehavior: lowPowerModeBehavior,
      displaySleepBehavior: displaySleepBehavior,
      frameRate: frameRate,
      quality: quality,
      batteryRenderLimits: reducesRenderingOnBattery ? batteryRenderLimits : nil,
      thermalRenderLimits: reducesRenderingWhenHot ? ThermalRenderBudget.seriousLimits : nil,
      lowBatteryRule: lowBatteryRule.behavior == .keepRunning ? nil : lowBatteryRule
    )
  }

  // Source compatibility for integrations that still expose the original
  // fullscreen dropdown and battery toggles.
  var fullscreenBehavior: FullscreenPlaybackBehavior {
    get { fullscreenApplicationBehavior }
    set { fullscreenApplicationBehavior = newValue }
  }

  var pauseOnBattery: Bool {
    get { batteryPowerBehavior == .pause }
    set { batteryPowerBehavior = newValue ? .pause : .keepRunning }
  }

  var pauseInLowPowerMode: Bool {
    get { lowPowerModeBehavior == .pause }
    set { lowPowerModeBehavior = newValue ? .pause : .keepRunning }
  }

  func addLibraryRoot(_ url: URL) {
    let canonicalURL = url.standardizedFileURL.resolvingSymlinksInPath()
    guard !customLibraryRoots.contains(where: { $0.path == canonicalURL.path }) else { return }
    customLibraryRoots.append(canonicalURL)
    customLibraryRoots.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    persist()
  }

  func removeLibraryRoot(_ url: URL) {
    customLibraryRoots.removeAll { $0.standardizedFileURL.path == url.standardizedFileURL.path }
    persist()
  }

  func applyMenuBarLaunchDefaultIfNeeded() {
    guard !defaults.bool(forKey: Keys.didApplyMenuBarLaunchDefault) else { return }
    defaults.set(true, forKey: Keys.didApplyMenuBarLaunchDefault)
    hidesDockIcon = true
  }

  private func persist() {
    guard !isLoading else { return }
    defaults.set(visibleApplicationBehavior.rawValue, forKey: Keys.visibleApplicationBehavior)
    defaults.set(windowCoverageThresholdPercent, forKey: Keys.windowCoverageThresholdPercent)
    defaults.set(fullscreenApplicationBehavior.rawValue, forKey: Keys.fullscreenApplicationBehavior)
    defaults.set(audioPlayingBehavior.rawValue, forKey: Keys.audioPlayingBehavior)
    defaults.set(batteryPowerBehavior.rawValue, forKey: Keys.batteryPowerBehavior)
    if let data = try? JSONEncoder().encode(lowBatteryRule) {
      defaults.set(data, forKey: Keys.lowBatteryRule)
    }
    defaults.set(lowPowerModeBehavior.rawValue, forKey: Keys.lowPowerModeBehavior)
    defaults.set(displaySleepBehavior.rawValue, forKey: Keys.displaySleepBehavior)
    defaults.set(reducesRenderingOnBattery, forKey: Keys.reducesRenderingOnBattery)
    defaults.set(reducesRenderingWhenHot, forKey: Keys.reducesRenderingWhenHot)
    if let data = try? JSONEncoder().encode(batteryRenderLimits) {
      defaults.set(data, forKey: Keys.batteryRenderLimits)
    }
    // Keep the original values synchronized for downgrade compatibility.
    defaults.set(fullscreenApplicationBehavior.rawValue, forKey: Keys.legacyFullscreenBehavior)
    defaults.set(batteryPowerBehavior == .pause, forKey: Keys.legacyPauseOnBattery)
    defaults.set(lowPowerModeBehavior == .pause, forKey: Keys.legacyPauseInLowPowerMode)
    defaults.set(frameRate.rawValue, forKey: Keys.frameRate)
    defaults.set(quality.rawValue, forKey: Keys.quality)
    if let data = try? JSONEncoder().encode(sceneQualityOptions) {
      defaults.set(data, forKey: Keys.sceneQualityOptions)
    }
    defaults.set(renderResolutionScale.rawValue, forKey: Keys.renderResolutionScale)
    defaults.set(scaling.rawValue, forKey: Keys.scaling)
    defaults.set(muteAudio, forKey: Keys.muteAudio)
    defaults.set(allowsInteraction, forKey: Keys.allowsInteraction)
    defaults.set(allowsWebAudioResponse, forKey: Keys.allowsWebAudioResponse)
    defaults.set(allowsWebMediaIntegration, forKey: Keys.allowsWebMediaIntegration)
    defaults.set(webMediaPlayers.map(\.rawValue).sorted(), forKey: WebMediaPlayer.preference)
    defaults.set(automaticallyRefresh, forKey: Keys.automaticallyRefresh)
    defaults.set(appliesWallpaperOnSelection, forKey: Keys.appliesWallpaperOnSelection)
    defaults.set(includesMacOSWallpapers, forKey: Keys.includesMacOSWallpapers)
    defaults.set(showsMatureContent, forKey: Keys.showsMatureContent)
    defaults.set(librarySortField.rawValue, forKey: Keys.librarySortField)
    defaults.set(librarySortDirection.rawValue, forKey: Keys.librarySortDirection)
    defaults.set(hidesDockIcon, forKey: Keys.hidesDockIcon)
    // Keep the positive legacy value synchronized for downgrade compatibility.
    defaults.set(!hidesDockIcon, forKey: Keys.legacyShowsDockIcon)
    defaults.set(appearance.rawValue, forKey: Keys.appearance)
    defaults.set(respectsSystemReduceMotion, forKey: Keys.respectsSystemReduceMotion)
    defaults.set(libraryPreviewMotion.rawValue, forKey: Keys.libraryPreviewMotion)
    defaults.set(libraryPreviewHoverMotion.rawValue, forKey: Keys.libraryPreviewHoverMotion)
    defaults.set(inspectorPreviewMotion.rawValue, forKey: Keys.inspectorPreviewMotion)
    defaults.set(inspectorPreviewHoverMotion.rawValue, forKey: Keys.inspectorPreviewHoverMotion)
    defaults.set(desktopWallpaperMotion.rawValue, forKey: Keys.desktopWallpaperMotion)
    defaults.set(lockScreenWallpaperMotion.rawValue, forKey: Keys.lockScreenWallpaperMotion)
    defaults.set(displayMode.rawValue, forKey: Keys.displayMode)
    if let data = try? JSONEncoder().encode(displayAssignments) {
      defaults.set(data, forKey: Keys.displayAssignments)
    }
    if let data = try? JSONEncoder().encode(displayProfiles) {
      defaults.set(data, forKey: Keys.displayProfiles)
    }
    defaults.set(syncSystemWallpaper, forKey: Keys.syncSystemWallpaper)
    defaults.set(syncScreenSaver, forKey: Keys.syncScreenSaver)
    #if DEBUG
    defaults.set(allowsMobileCompanionHosting, forKey: Keys.allowsMobileCompanionHosting)
    #endif
    defaults.set(automaticallySyncCompanion, forKey: Keys.automaticallySyncCompanion)
    defaults.set(companionBaseURLString, forKey: Keys.companionBaseURL)
    defaults.set(sceneRuntimeApplicationPath, forKey: Keys.sceneRuntimeApplicationPath)
    defaults.set(sceneAssetsDirectoryPath, forKey: Keys.sceneAssetsDirectoryPath)
    defaults.set(enablesExperimentalSceneRuntime, forKey: Keys.enablesExperimentalSceneRuntime)
    defaults.set(allowsSceneScripts, forKey: Keys.allowsSceneScripts)
    defaults.set(allowsSceneMediaIntegration, forKey: Keys.allowsSceneMediaIntegration)
    defaults.set(allowsSceneAudioResponse, forKey: Keys.allowsSceneAudioResponse)
    defaults.set(enablesWorkshopDiscovery, forKey: Keys.enablesWorkshopDiscovery)
    defaults.set(customLibraryRoots.map(\.path), forKey: Keys.customLibraryRoots)
    defaults.set(lastAppliedProjectID, forKey: Keys.lastAppliedProjectID)
    defaults.set(lastAppliedDirectoryPath, forKey: Keys.lastAppliedDirectoryPath)
  }

  private static func value<T: RawRepresentable>(
    _ type: T.Type,
    key: String,
    defaults: UserDefaults
  ) -> T? where T.RawValue == String {
    guard let rawValue = defaults.string(forKey: key) else { return nil }
    return T(rawValue: rawValue)
  }

  private static func decodeDisplayAssignments(_ data: Data?) -> [String: DisplayContentAssignment]
  {
    guard let data else { return [:] }
    return (try? JSONDecoder().decode([String: DisplayContentAssignment].self, from: data)) ?? [:]
  }

  private static func decode<T: Decodable>(_ type: T.Type, data: Data?) -> T? {
    guard let data else { return nil }
    return try? JSONDecoder().decode(type, from: data)
  }

  private static func decodeDisplayProfiles(_ data: Data?) -> [DisplayProfile] {
    guard let data else { return [] }
    return (try? JSONDecoder().decode([DisplayProfile].self, from: data)) ?? []
  }

  private static func value<T: RawRepresentable>(
    _ type: T.Type,
    key: String,
    defaults: UserDefaults
  ) -> T? where T.RawValue == Int {
    guard defaults.object(forKey: key) != nil else { return nil }
    return T(rawValue: defaults.integer(forKey: key))
  }

  private enum Keys {
    static let visibleApplicationBehavior = "playback.visibleApplicationBehavior"
    static let windowCoverageThresholdPercent = "playback.windowCoverageThresholdPercent"
    static let fullscreenApplicationBehavior = "playback.fullscreenApplicationBehavior"
    static let audioPlayingBehavior = "playback.audioPlayingBehavior"
    static let batteryPowerBehavior = "playback.batteryPowerBehavior"
    static let lowBatteryRule = "playback.lowBatteryRule"
    static let reducesRenderingOnBattery = "playback.reducesRenderingOnBattery"
    static let reducesRenderingWhenHot = "playback.reducesRenderingWhenHot"
    static let batteryRenderLimits = "playback.batteryRenderLimits"
    static let lowPowerModeBehavior = "playback.lowPowerModeBehavior"
    static let displaySleepBehavior = "playback.displaySleepBehavior"
    static let legacyFullscreenBehavior = "playback.fullscreenBehavior"
    static let legacyPauseOnBattery = "playback.pauseOnBattery"
    static let legacyPauseInLowPowerMode = "playback.pauseInLowPowerMode"
    static let frameRate = "playback.frameRate"
    static let quality = "playback.quality"
    static let sceneQualityOptions = "scene.qualityOptions.v1"
    static let renderResolutionScale = "playback.renderResolutionScale"
    static let scaling = "playback.scaling"
    static let muteAudio = "playback.muteAudio"
    static let allowsInteraction = "playback.allowsInteraction"
    static let allowsWebAudioResponse = "web.allowsAudioResponse"
    static let allowsWebMediaIntegration = "web.allowsMediaIntegration"
    static let automaticallyRefresh = "library.automaticallyRefresh"
    static let appliesWallpaperOnSelection = "library.appliesWallpaperOnSelection"
    static let includesMacOSWallpapers = "library.includesMacOSWallpapers"
    static let showsMatureContent = "library.showsMatureContent"
    static let librarySortField = "library.sortField"
    static let librarySortDirection = "library.sortDirection"
    static let hidesDockIcon = "application.hidesDockIcon"
    static let legacyShowsDockIcon = "application.showsDockIcon"
    static let didApplyMenuBarLaunchDefault = "application.didApplyMenuBarLaunchDefault"
    static let appearance = "application.appearance"
    static let respectsSystemReduceMotion = "motion.respectsSystemReduceMotion"
    static let libraryPreviewMotion = "motion.libraryPreview.normal"
    static let libraryPreviewHoverMotion = "motion.libraryPreview.hover"
    static let inspectorPreviewMotion = "motion.inspectorPreview.normal"
    static let inspectorPreviewHoverMotion = "motion.inspectorPreview.hover"
    static let desktopWallpaperMotion = "motion.desktopWallpaper"
    static let lockScreenWallpaperMotion = "motion.lockScreenWallpaper"
    static let displayMode = "playback.displayMode"
    static let displayAssignments = "playback.displayAssignments.v1"
    static let displayProfiles = "playback.displayProfiles.v1"
    static let didMigrateDisplayLayoutModes = "playback.didMigrateDisplayLayoutModes.v2"
    static let syncSystemWallpaper = "integration.syncSystemWallpaper"
    static let syncScreenSaver = "integration.syncScreenSaver"
    #if DEBUG
    static let allowsMobileCompanionHosting = "companion.allowsMobileHosting"
    #endif
    static let automaticallySyncCompanion = "companion.automaticallySync"
    static let companionBaseURL = "companion.baseURL"
    static let sceneRuntimeApplicationPath = "scene.runtimeApplicationPath"
    static let sceneAssetsDirectoryPath = "scene.assetsDirectoryPath"
    static let enablesExperimentalSceneRuntime = "scene.enablesExperimentalRuntime"
    static let allowsSceneScripts = "scene.allowsScripts"
    static let allowsSceneMediaIntegration = "scene.allowsMediaIntegration"
    static let allowsSceneAudioResponse = "scene.allowsAudioResponse"
    static let enablesWorkshopDiscovery = "steam.workshopDiscoveryEnabled"
    static let customLibraryRoots = "library.customRoots"
    static let lastAppliedProjectID = "playback.lastAppliedProjectID"
    static let lastAppliedDirectoryPath = "playback.lastAppliedDirectoryPath"
  }
}
