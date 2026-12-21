import AppIntents
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var apiKey = ""
    @State private var apiKeyMessage: String?
    @State private var showsWallpaperShortcutSetup = false

    var body: some View {
        @Bindable var model = model

        Form {
            Section("Desktop Import") {
                if let host = model.pairedHost {
                    LabeledContent("Paired", value: host.displayName)
                    LabeledContent("Address", value: host.baseURL.absoluteString)
                    Button {
                        Task { await model.refreshHost() }
                    } label: {
                        HStack {
                            if model.isRefreshingHost { ProgressView().controlSize(.small) }
                            Label(
                                model.isRefreshingHost ? "Connecting…" : "Refresh Desktop",
                                systemImage: "arrow.clockwise"
                            )
                        }
                    }
                    .disabled(model.isRefreshingHost)
                    if let status = model.hostStatusMessage {
                        Label(
                            status,
                            systemImage: status.hasPrefix("Couldn’t")
                                ? "exclamationmark.triangle.fill"
                                : model.isRefreshingHost ? "network" : "checkmark.circle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(status.hasPrefix("Couldn’t") ? KeiraTheme.hearthCopper : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    } else if let refreshed = model.lastHostRefreshAt {
                        Text("Last connected \(refreshed.formatted(.relative(presentation: .named)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button("Forget Host", systemImage: "trash", role: .destructive) {
                        model.forgetHost()
                    }
                } else {
                    Button("Pair a Mac or PC", systemImage: "macbook.and.iphone") {
                        model.presentedSheet = .pairHost
                    }
                }
                if model.pairedHost != nil {
                    Toggle("Check desktop automatically", isOn: $model.settings.automaticallyCheckHost)
                }
                Text("Pairing is optional for browsing Discover and using wallpapers already on this iPhone. A paired desktop adds full-quality imports rendered in the background without interrupting its active wallpaper.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                SecureField(
                    model.hasSteamAPIKey ? "API key saved" : "32-character Web API key",
                    text: $apiKey
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Button(model.hasSteamAPIKey ? "Replace API Key" : "Save API Key") {
                    saveAPIKey()
                }
                .disabled(apiKey.isEmpty)
                if model.hasSteamAPIKey {
                    Button("Remove API Key", role: .destructive) { model.removeSteamAPIKey() }
                }
                if let apiKeyMessage {
                    Text(apiKeyMessage).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Advanced Desktop Import")
            } footer: {
                Text("Optional and used only when requesting a complete project from a paired desktop. Stored in this device’s non-synchronizing Keychain and sent only to api.steampowered.com. Steam’s user-subscription endpoint is undocumented and may change.")
            }

            Section("Library & Playback") {
                Toggle("Show mature content", isOn: $model.settings.allowsMatureContent)
                Toggle("Depth and motion effects", isOn: $model.settings.motionEffectsEnabled)
                Toggle("Haptics", isOn: $model.settings.hapticsEnabled)
                LabeledContent("On iPhone", value: "Image · Video")
                LabeledContent("Scene & Web", value: "Artwork & depth preview")
                if !model.hiddenIDs.isEmpty {
                    LabeledContent("Hidden Workshop items", value: "\(model.hiddenIDs.count)")
                    Button("Restore Hidden Items", systemImage: "eye") {
                        model.restoreHiddenWallpapers()
                    }
                }
            }

            #if KEIRA_ENABLE_PRIVATE_WALLPAPER_HANDOFF
                Section("Internal Wallpaper Handoff") {
                    Toggle("Private Settings handoff", isOn: $model.settings.experimentalPrivateHandoff)
                    Text("Debug builds only. When enabled, Keira may use Apple’s undocumented Wallpaper Settings URL after exporting. It never writes SpringBoard or PosterBoard databases directly.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            #endif

            Section("Shortcuts Automation") {
                Button("Set Up Wallpaper Shortcut", systemImage: "shortcuts") {
                    showsWallpaperShortcutSetup = true
                }
                Text("Use Get Latest Keira Export for a crop from Wallpaper Studio. For scheduled changes, use Get Keira Wallpaper and choose a library item.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("About") {
                LabeledContent("Designed for", value: "iOS 27")
                LabeledContent("Keira", value: "Engine for Interactive Rendering & Animation")
                Link("Keira website", destination: URL(string: "https://keiraengine.com")!)
                NavigationLink("Privacy Details") {
                    PrivacyPolicyView()
                }
                Link("Privacy Policy Online", destination: URL(string: "https://app.keiraengine.com/privacy")!)
                Text("Independent software. Not affiliated with Wallpaper Engine, Valve, Steam, or Apple.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Settings")
        .scrollContentBackground(.hidden)
        .background(AuroraBackdrop(intensity: 0.28))
        .sheet(isPresented: $showsWallpaperShortcutSetup) {
            WallpaperShortcutSetupView()
        }
    }

    private func saveAPIKey() {
        do {
            try model.saveSteamAPIKey(apiKey)
            apiKey = ""
            apiKeyMessage = "Saved securely in this iPhone’s Keychain."
            Haptics.success(enabled: model.settings.hapticsEnabled)
        } catch {
            apiKeyMessage = error.localizedDescription
        }
    }
}
