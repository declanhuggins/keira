import SwiftUI

struct PerformanceSettingsView: View {
    @Bindable var store: WallpaperStore

    var body: some View {
        @Bindable var settings = store.settings

        SettingsPage(title: "Performance") {
            Form {
                Section("Rendering") {
                    SettingsSegments(title: "Scene quality", selection: $settings.quality) {
                        ForEach(PlaybackQuality.allCases, id: \.self) { quality in
                            Text(quality.title).tag(quality)
                        }
                    }
                    .help("Controls how much texture detail moving and distorted layers preserve.")

                    Picker("Render resolution", selection: $settings.renderResolutionScale) {
                        ForEach(RenderResolutionScale.allCases, id: \.self) { scale in
                            Text(scale.title).tag(scale)
                        }
                    }
                    .help("Automatic adjusts resolution to maintain the frame rate.")

                    SettingsSegments(title: "Frame rate", selection: $settings.frameRate) {
                        ForEach(PlaybackFrameRate.allCases, id: \.self) { rate in
                            Text("\(rate.framesPerSecond) FPS").tag(rate)
                        }
                    }
                }

                Section("Scene Detail") {
                    Picker("Anti-aliasing", selection: $settings.sceneQualityOptions.antiAliasing) {
                        ForEach(SceneAntiAliasing.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .help("Smooths 3D mesh edges on supported GPUs. Flat 2D artwork is unaffected.")

                    SettingsSegments(title: "Texture resolution", selection: $settings.sceneQualityOptions.textureQuality) {
                        ForEach(SceneTextureQuality.allCases, id: \.self) { quality in
                            Text(quality.title).tag(quality)
                        }
                    }
                    .help("Limits texture size to 2,048, 4,096, 8,192 or 16,384 pixels on the longest side.")
                    Toggle("Post-processing", isOn: $settings.sceneQualityOptions.postProcessing)
                    Toggle("Shadows", isOn: $settings.sceneQualityOptions.shadows)
                    Toggle("Volumetric lighting", isOn: $settings.sceneQualityOptions.volumetricLighting)
                    Toggle("Reflections", isOn: $settings.sceneQualityOptions.reflections)
                }

                Section("Thermal Management") {
                    Toggle("Reduce rendering when this Mac gets hot", isOn: $settings.reducesRenderingWhenHot)
                    if settings.reducesRenderingWhenHot {
                        switch store.thermalRenderingLevel {
                        case .normal:
                            Text("Scene and web wallpapers use lower frame rates and resolutions under serious or critical thermal pressure.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        case .serious:
                            LabeledContent("Thermal limit", value: "30 FPS · ⅔ resolution")
                        case .critical:
                            LabeledContent("Thermal limit", value: "15 FPS · ½ resolution")
                        }
                    }
                }

                Section("Battery Power") {
                    Toggle("Reduce rendering on battery", isOn: $settings.reducesRenderingOnBattery)
                    if settings.reducesRenderingOnBattery {
                        SettingsSegments(title: "Maximum frame rate", selection: $settings.batteryRenderLimits.frameRate) {
                            ForEach(PlaybackFrameRate.allCases, id: \.self) { rate in
                                Text("\(rate.framesPerSecond) FPS").tag(rate)
                            }
                        }
                        Picker("Maximum render resolution", selection: $settings.batteryRenderLimits.resolutionScale) {
                            ForEach(RenderResolutionScale.allCases.filter { $0 != .automatic }, id: \.self) { scale in
                                Text(scale.title).tag(scale)
                            }
                        }
                        if settings.batteryPowerBehavior == .pause || settings.batteryPowerBehavior == .stopAndRelease {
                            Text("Playback is set to stop or pause on battery power.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                SceneResourceSection(store: store)
            }
            .keiraSettingsFormStyle()
        }
        .onChange(of: settings.frameRate) { store.frameRateSettingDidChange() }
        .onChange(of: settings.quality) { store.qualitySettingDidChange() }
        .onChange(of: settings.renderResolutionScale) { store.renderResolutionSettingDidChange() }
        .onChange(of: settings.sceneQualityOptions) { store.qualitySettingDidChange() }
        .onChange(of: settings.reducesRenderingWhenHot) { store.playbackPolicySettingsDidChange() }
        .onChange(of: settings.reducesRenderingOnBattery) { store.playbackPolicySettingsDidChange() }
        .onChange(of: settings.batteryRenderLimits) { store.playbackPolicySettingsDidChange() }
    }
}

extension SceneAntiAliasing {
    var title: String { self == .off ? "Off" : "MSAA \(sampleCount)×" }
}

extension SceneTextureQuality {
    var title: String { rawValue.capitalized }
}

extension PlaybackQuality {
    var title: String { rawValue.capitalized }
}

extension RenderResolutionScale {
    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .half: "0.5×"
        case .twoThirds: "0.67×"
        case .threeQuarters: "0.75×"
        case .native: "Native (1×)"
        }
    }
}

private struct SceneResourceSection: View {
    let store: WallpaperStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var measurements: [SceneResourceUsage] = []

    var body: some View {
        Section("Live Scene Usage") {
            if measurements.isEmpty {
                Text("Apply a Scene wallpaper to see its renderer usage. Video and web wallpapers share system processes.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(measurements) { usage in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(store.project(withID: usage.id)?.title ?? "Scene wallpaper")
                            .font(.headline)
                            .lineLimit(2)
                        if usage.providerCount > 1 {
                            Text("Combined across \(usage.providerCount) renderers")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let bytes = usage.footprintBytes {
                            LabeledContent("Memory footprint", value: ByteCountFormatter.string(
                                fromByteCount: bytes, countStyle: .memory))
                            if let sample = usage.interval {
                                LabeledContent("CPU", value: "\(number(sample.cpuPercent))%")
                                LabeledContent("Interrupt wakeups", value: "\(number(sample.interruptWakeupsPerSecond))/s")
                                if let energy = sample.energyMillijoules {
                                    LabeledContent("Energy in \(number(sample.seconds)) s", value: "\(number(energy)) mJ")
                                }
                            } else {
                                Text("Measuring…").foregroundStyle(.secondary)
                            }
                        } else {
                            Text("Renderer measurements unavailable").foregroundStyle(.secondary)
                        }
                    }
                    .monospacedDigit()
                }
                Text("100% CPU represents one core. Energy appears when macOS reports a process estimate. Display power and other processes are excluded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else {
                measurements = []
                return
            }
            var meter = SceneResourceMeter()
            while !Task.isCancelled {
                measurements = meter.sample(store.sceneRuntime.resourceSources)
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    private func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }
}
