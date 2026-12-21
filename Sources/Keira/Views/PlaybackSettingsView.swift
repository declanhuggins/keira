import SwiftUI

struct PlaybackSettingsView: View {
    @Bindable var store: WallpaperStore
    @State private var adjustingCoverage = false

    var body: some View {
        @Bindable var settings = store.settings

        SettingsPage(title: "Playback") {
            Form {
                Section("Other Apps") {
                    AutomaticPlaybackPicker(
                        title: "When windows cover the desktop",
                        selection: $settings.visibleApplicationBehavior
                    )
                    if settings.visibleApplicationBehavior != .keepRunning {
                        VStack(alignment: .leading, spacing: 6) {
                            LabeledContent("Window coverage", value: "\(settings.windowCoverageThresholdPercent)%")
                                .monospacedDigit()
                            Slider(value: Binding(
                                get: { Double(settings.windowCoverageThresholdPercent) },
                                set: { settings.windowCoverageThresholdPercent = Int($0.rounded()) }
                            ), in: 1...100, onEditingChanged: { adjustingCoverage = $0 }) {
                                Text("Window coverage threshold")
                            }
                            .labelsHidden()
                            .help("Apply the action when windows cover this much of any display.")
                            if adjustingCoverage {
                                ForEach(store.displayWindowCoverages) { display in
                                    LabeledContent(display.displayName, value: "\(display.coveredPercent)%")
                                        .font(.caption)
                                }
                            }
                        }
                        .onDisappear { adjustingCoverage = false }
                    }
                    AutomaticPlaybackPicker(
                        title: "When an app is full screen",
                        selection: $settings.fullscreenApplicationBehavior
                    )
                    AutomaticPlaybackPicker(
                        title: "When an app plays audio",
                        selection: $settings.audioPlayingBehavior
                    )
                }

                Section("Power and Sleep") {
                    AutomaticPlaybackPicker(
                        title: "On battery power",
                        selection: $settings.batteryPowerBehavior
                    )
                    AutomaticPlaybackPicker(
                        title: "On low battery",
                        selection: $settings.lowBatteryRule.behavior
                    )
                    if settings.lowBatteryRule.behavior != .keepRunning {
                        SettingsSegments(title: "Low battery level", selection: $settings.lowBatteryRule.threshold) {
                            ForEach(LowBatteryPlaybackRule.Threshold.allCases, id: \.self) { threshold in
                                Text("\(threshold.rawValue)%").tag(threshold)
                            }
                        }
                    }
                    AutomaticPlaybackPicker(
                        title: "In Low Power Mode",
                        selection: $settings.lowPowerModeBehavior
                    )
                    AutomaticPlaybackPicker(
                        title: "When the display sleeps",
                        selection: $settings.displaySleepBehavior
                    )
                }

                Section("Wallpaper") {
                    Picker("Scaling", selection: $settings.scaling) {
                        ForEach(WallpaperScaling.allCases) { scaling in
                            Text(scaling.title).tag(scaling)
                        }
                    }
                    Toggle("Mute wallpaper audio", isOn: store.wallpaperMuteBinding)
                    Toggle("Allow mouse interaction", isOn: $settings.allowsInteraction)
                }

                Section("Web Wallpapers") {
                    Toggle("Allow audio-responsive visuals", isOn: $settings.allowsWebAudioResponse)
                    Toggle("Share media metadata", isOn: $settings.allowsWebMediaIntegration)
                    if settings.allowsWebMediaIntegration {
                        LabeledContent("Media players") {
                            Menu("\(settings.webMediaPlayers.count) selected") {
                                ForEach(WebMediaPlayer.allCases, id: \.self) { player in
                                    Toggle(player.name, isOn: Binding(
                                        get: { settings.webMediaPlayers.contains(player) },
                                        set: { include in
                                            if include { settings.webMediaPlayers.insert(player) }
                                            else { settings.webMediaPlayers.remove(player) }
                                        }
                                    ))
                                }
                            }
                            .fixedSize()
                        }
                        Text("Keira follows active playback. QuickTime and VLC can share filenames. Other audio apps share only the app name and playing state.")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("Browsers can share private windows through Now Playing. Each wallpaper needs separate permission to look up lyrics from browsers and other players.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .keiraSettingsFormStyle()
        }
        .onChange(of: settings.visibleApplicationBehavior) { playbackPolicyChanged() }
        .onChange(of: settings.windowCoverageThresholdPercent) { playbackPolicyChanged() }
        .onChange(of: settings.fullscreenApplicationBehavior) { playbackPolicyChanged() }
        .onChange(of: settings.audioPlayingBehavior) { playbackPolicyChanged() }
        .onChange(of: settings.batteryPowerBehavior) { playbackPolicyChanged() }
        .onChange(of: settings.lowBatteryRule) { playbackPolicyChanged() }
        .onChange(of: settings.lowPowerModeBehavior) { playbackPolicyChanged() }
        .onChange(of: settings.displaySleepBehavior) { playbackPolicyChanged() }
        .onChange(of: settings.scaling) { store.rendererSettingsDidChange() }
        .onChange(of: settings.allowsInteraction) { store.interactionSettingDidChange() }
        .onChange(of: settings.allowsWebAudioResponse) { store.rendererSettingsDidChange() }
        .onChange(of: settings.allowsWebMediaIntegration) { mediaSettingsChanged() }
        .onChange(of: settings.webMediaPlayers) { mediaSettingsChanged() }
        .task(id: adjustingCoverage) {
            guard adjustingCoverage, settings.visibleApplicationBehavior != .keepRunning else { return }
            while !Task.isCancelled {
                store.refreshPlaybackCoverageForSettings()
                try? await Task.sleep(for: .milliseconds(750))
            }
        }
    }

    private func mediaSettingsChanged() {
        let settings = store.settings
        WebMediaIntegrationProvider.reset()
        store.desktopController.setWebMediaIntegration(settings.allowsWebMediaIntegration)
    }

    private func playbackPolicyChanged() {
        store.playbackPolicySettingsDidChange()
    }
}

private struct AutomaticPlaybackPicker: View {
    let title: String
    @Binding var selection: AutomaticPlaybackBehavior

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(AutomaticPlaybackBehavior.allCases, id: \.self) { behavior in
                Text(behavior.title).tag(behavior)
            }
        }
    }
}

extension AutomaticPlaybackBehavior {
    var title: String {
        switch self {
        case .keepRunning: "Keep running"
        case .mute: "Mute"
        case .pause: "Pause"
        case .stopAndRelease: "Stop and free memory"
        }
    }
}
