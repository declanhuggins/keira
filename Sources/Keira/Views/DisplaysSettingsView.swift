import AppKit
import SwiftUI

struct DisplaysSettingsView: View {
    @Bindable var store: WallpaperStore
    @State private var displays = ConnectedDisplayDescriptor.current
    @State private var newProfileName = ""

    var body: some View {
        @Bindable var settings = store.settings

        SettingsPage(title: "Displays") {
            Form {
                Section {
                    Picker("Wallpaper layout", selection: $settings.displayMode) {
                        ForEach(WallpaperDisplayMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                }

                Section("Connected Displays") {
                    ForEach(displays) { display in
                        Menu {
                            Button("Use Default Wallpaper") {
                                store.clearDisplayAssignment(for: display.id)
                            }
                            Button("Use Selected Wallpaper") {
                                store.assignSelectedWallpaper(to: display.id)
                            }
                            .disabled(store.selectedProject?.canApply != true || store.selectedProjectIDs.count > 1)
                            if !store.playlists.isEmpty {
                                Divider()
                                ForEach(store.playlists) { playlist in
                                    Button("Collection: \(playlist.name)") {
                                        store.assignPlaylist(playlist.id, to: display.id)
                                    }
                                    .disabled(playlist.items.isEmpty)
                                }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "display").foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(display.name)
                                    Text(store.displayAssignmentTitle(for: display.id))
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                }
                                .lineLimit(1)
                                Spacer()
                                if display.isPrimary && displays.count > 1 {
                                    Text("Main").foregroundStyle(.secondary)
                                }
                                Text("Assign").foregroundStyle(.tint).fixedSize()
                                Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .menuIndicator(.hidden)
                        .buttonStyle(.plain)
                        .controlHoverHighlight(in: .rect(cornerRadius: 6).inset(by: -4))
                        .accessibilityLabel("Assign wallpaper to \(display.name)")
                        .accessibilityValue(display.isPrimary && displays.count > 1
                            ? "Main, \(store.displayAssignmentTitle(for: display.id))"
                            : store.displayAssignmentTitle(for: display.id))
                        .help(display.detail)
                    }
                    SettingsActionRow("macOS Display Settings", "Open…", "Open macOS Display Settings",
                                      action: store.openDisplaySettings)
                }

                Section("Display Profiles") {
                    HStack {
                        TextField("Profile name", text: $newProfileName, prompt: Text("New profile name"))
                            .labelsHidden()
                            .onSubmit(saveProfile)
                        Button("Save Layout", action: saveProfile)
                            .settingsButton()
                            .disabled(newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                      || store.hasDisplayProfile(named: newProfileName))
                    }
                    if store.hasDisplayProfile(named: newProfileName) {
                        Label("A profile with this name already exists. Choose a different name.",
                              systemImage: "exclamationmark.triangle")
                            .font(.callout)
                    }
                    ForEach(store.displayProfiles) { profile in
                        DisplayProfileRow(store: store, profileID: profile.id)
                    }
                }
            }
            .keiraSettingsFormStyle()
        }
        .onChange(of: settings.displayMode) { store.displayModeSettingDidChange() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            // DesktopWindowController owns playback changes even when Settings is closed.
            displays = ConnectedDisplayDescriptor.current
        }
    }

    private func saveProfile() {
        guard !newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !store.hasDisplayProfile(named: newProfileName) else { return }
        if store.saveDisplayProfile(named: newProfileName) != nil {
            newProfileName = ""
        }
    }
}

private struct DisplayProfileRow: View {
    @Bindable var store: WallpaperStore
    let profileID: UUID
    @State private var draftName = ""
    @State private var confirmsDeletion = false

    private var profile: DisplayProfile? {
        store.settings.displayProfiles.first { $0.id == profileID }
    }

    var body: some View {
        if let profile {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Profile name", text: $draftName, prompt: Text("Profile name"))
                        .labelsHidden()
                        .onSubmit(rename)
                    if store.hasDisplayProfile(named: draftName, excluding: profileID) {
                        Label("This name is already in use.", systemImage: "exclamationmark.triangle")
                            .font(.callout)
                    } else {
                        Text(profile.layoutMode.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if draftName != profile.name {
                    Button("Rename", action: rename)
                        .settingsButton()
                        .disabled(draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  || store.hasDisplayProfile(named: draftName, excluding: profileID))
                }
                Button("Load") { _ = store.loadDisplayProfile(id: profileID) }
                    .settingsButton()
                    .accessibilityLabel("Load display profile \(profile.name)")
                Button("Delete…", role: .destructive) { confirmsDeletion = true }
                    .settingsButton()
                    .accessibilityLabel("Delete display profile \(profile.name)")
                    .alert("Delete “\(profile.name)”?", isPresented: $confirmsDeletion) {
                        Button("Delete Profile", role: .destructive) { store.deleteDisplayProfile(id: profileID) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This permanently removes the saved display profile. Your current layout and wallpapers stay in place.")
                    }
            }
            .onAppear { draftName = profile.name }
            .onChange(of: profile.name) { _, newName in draftName = newName }
        }
    }

    private func rename() {
        guard !store.hasDisplayProfile(named: draftName, excluding: profileID) else { return }
        _ = store.renameDisplayProfile(id: profileID, to: draftName)
        if let profile { draftName = profile.name }
    }
}

extension WallpaperDisplayMode {
    var title: String {
        switch self {
        case .perDisplay: "Different for each display"
        case .allDisplays: "Same on all displays"
        case .spanDisplays: "Span all displays"
        case .primaryDisplay: "Main display only"
        }
    }
}
