import SwiftUI

struct SceneRuntimeSettingsView: View {
    @Bindable var store: WallpaperStore

    var body: some View {
        @Bindable var settings = store.settings
        let availability = store.sceneRuntimeAvailability

        Form {
            Section("Scene Playback") {
                Toggle("Enable Scene wallpapers", isOn: $settings.enablesExperimentalSceneRuntime)
                    .disabled(!availability.isReady)
                Toggle("Allow SceneScript", isOn: $settings.allowsSceneScripts)
                    .disabled(!settings.enablesExperimentalSceneRuntime)
                Toggle(isOn: $settings.allowsSceneMediaIntegration) {
                    Text("Share media metadata with Scene wallpapers")
                    Text("Scripts can display the current title, artist, album, playback time and cover colors on your desktop. Playing media may include private browser sessions.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .disabled(!settings.enablesExperimentalSceneRuntime || !settings.allowsSceneScripts)
                Toggle("Allow audio-responsive visuals", isOn: $settings.allowsSceneAudioResponse)
                    .disabled(!settings.enablesExperimentalSceneRuntime)
            }

            Section {
                if availability.runtimeApplicationURL == nil || availability.runtimeRejectionReason != nil {
                    Label("Reinstall Keira to restore the scene renderer.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                if availability.assetsDirectoryURL == nil {
                    LabeledContent("Shared assets") {
                        WorkshopSceneAssetsButton(store: store)
                    }
                    Text("Download shared assets from Steam or choose the assets folder in your Wallpaper Engine installation.")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Assets folder") {
                    if !settings.sceneAssetsDirectoryPath.isEmpty {
                        Text(URL(fileURLWithPath: settings.sceneAssetsDirectoryPath).lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Use Automatic", action: store.clearSceneAssetsSelection)
                            .settingsButton()
                    } else if availability.assetsDirectoryURL != nil {
                        Text("Automatic")
                    }
                    Button("Choose…", action: store.chooseSceneAssetsDirectory)
                        .settingsButton()
                        .accessibilityLabel("Choose Wallpaper Engine assets folder")
                }
                .help(availability.assetsDirectoryURL?.path ?? settings.sceneAssetsDirectoryPath)
            } header: {
                Text("Wallpaper Engine")
            }
        }
        .keiraSettingsFormStyle()
        .onChange(of: settings.enablesExperimentalSceneRuntime) { store.sceneRuntimeEnabledDidChange() }
        .onChange(of: settings.allowsSceneScripts) { store.sceneRendererSettingDidChange() }
        .onChange(of: settings.allowsSceneMediaIntegration) { store.sceneMediaSettingDidChange() }
        .onChange(of: settings.allowsSceneAudioResponse) { store.sceneRendererSettingDidChange() }
    }
}
