import SwiftUI

struct PerformanceSettingsView: View {
    @Bindable var store: WallpaperStore
    @State private var showsEffects = false

    var body: some View {
        @Bindable var settings = store.settings

        SettingsPage(title: "Performance") {
            Form {
                Section("Rendering") {
                    SettingsSegments(title: "Frame rate", selection: $settings.frameRate) {
                        ForEach(PlaybackFrameRate.allCases, id: \.self) { rate in
                            Text("\(rate.framesPerSecond) FPS").tag(rate)
                        }
                    }
                    SettingsSegments(title: "Scene quality", selection: $settings.quality) {
                        ForEach(PlaybackQuality.allCases, id: \.self) { quality in
                            Text(quality.title).tag(quality)
                        }
                    }
                    .help("Sets the detail of moving textures.")

                    Picker("Render resolution", selection: $settings.renderResolutionScale) {
                        ForEach(RenderResolutionScale.allCases, id: \.self) { scale in
                            Text(scale.title).tag(scale)
                        }
                    }
                    .help("Automatic adjusts resolution to maintain the frame rate.")
                }

                Section("Battery Power") {
                    Toggle("Lower quality on battery", isOn: $settings.reducesRenderingOnBattery)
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
                            Text("Playback is already set to pause or stop on battery.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Temperature") {
                    Toggle("Lower quality when this Mac gets hot", isOn: $settings.reducesRenderingWhenHot)
                        .help("Reduces frame rate and resolution for scene and web wallpapers.")
                    if settings.reducesRenderingWhenHot {
                        switch store.thermalRenderingLevel {
                        case .normal:
                            EmptyView()
                        case .serious:
                            LabeledContent("Thermal limit", value: "30 FPS · ⅔ resolution")
                        case .critical:
                            LabeledContent("Thermal limit", value: "15 FPS · ½ resolution")
                        }
                    }
                }

                Section {
                    DisclosureRowButton(isExpanded: $showsEffects, trailingChevron: true) {
                        Text("Advanced Scene Effects")
                        Spacer(minLength: 0)
                    }
                    if showsEffects {
                        Picker("Anti-aliasing", selection: $settings.sceneQualityOptions.antiAliasing) {
                            ForEach(SceneAntiAliasing.allCases, id: \.self) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .help("Smooths edges in supported 3D scenes.")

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
                }

                Section {
                    DisclosureGroup("Live Scene Usage") {
                        SceneResourceSection(store: store)
                    }
                }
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
        VStack(alignment: .leading, spacing: 8) {
            if measurements.isEmpty {
                Text("Apply a scene wallpaper to see CPU and memory use.")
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
                Text("100% CPU is one core. Energy estimates exclude the display and other apps.")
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
