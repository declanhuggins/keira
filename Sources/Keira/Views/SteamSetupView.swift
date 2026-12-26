import AppKit
import SwiftUI

struct SteamSetupView: View {
    private static let forceWindowsCommand = "@sSteamCmdForcePlatformType windows"
    private static let installCommand = "app_install 431960"
    private static let validateCommand = "app_start_validation 431960"
    private static let resetCommand = "@sSteamCmdForcePlatformType macos"

    @State private var status = LocalSteamInstallInspector().inspect()
    @State private var copiedCommand: String?
    @State private var showsCommands = false
    let store: WallpaperStore
    @AppStorage(WorkshopUpdateMonitor.preference) private var automaticChecks = false
    private var updates: WorkshopUpdateMonitor { .shared }

    private var isReady: Bool { status.installedWallpaperCount > 0 }

    var body: some View {
        Form {
            SteamWorkshopDiscoverySettingsView(settings: store.settings)
            if SteamWorkshopCredentials.shared.activeDownload != nil {
                updateChecks
            }
            Section("Shared Scene Assets") {
                LabeledContent("Wallpaper Engine") {
                    if let folder = store.sceneRuntimeAvailability.assetsDirectoryURL {
                        Label("Available", systemImage: "checkmark.circle").help(folder.path)
                    } else {
                        WorkshopSceneAssetsButton(store: store)
                    }
                }
            }
            Section("Steam Library") {
                SettingsActionRow(isReady ? "\(status.installedWallpaperCount) wallpapers" : "No local wallpapers found",
                                  "Refresh", "Refresh Steam Library Status", action: refreshStatus)
                if SteamWorkshopItemOpener.hasSteam {
                    SettingsActionRow("Sync subscriptions in Steam", isReady ? "Repair…" : "Set Up…",
                                      "Show Wallpaper Engine installation steps") {
                        copiedCommand = nil
                        showsCommands = true
                    }
                } else {
                    LabeledContent("Sync subscriptions") {
                        Link("Get Steam", destination: URL(string: "https://store.steampowered.com/about/")!)
                    }
                }
            }

        }
        .keiraSettingsFormStyle()
        .task { refreshStatus() }
        .sheet(isPresented: $showsCommands, onDismiss: refreshStatus) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Install or Repair Wallpaper Engine").font(.headline)
                Text("Run these commands in the Steam console in order. Wait for downloads to finish before running the last command.")
                    .fixedSize(horizontal: false, vertical: true)
                commandRow(number: 1, command: Self.forceWindowsCommand)
                commandRow(number: 2, command: Self.installCommand)
                commandRow(number: 3, command: Self.validateCommand)
                commandRow(number: 4, command: Self.resetCommand)
                HStack {
                    Button("Open Steam Console", action: openSteamConsole).settingsButton()
                    Spacer()
                    Button("Done") { showsCommands = false }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
            .frame(width: 510)
        }
    }

    private var updateChecks: some View {
        Section {
            Toggle("Check when Discover opens", isOn: $automaticChecks)
                .disabled(!store.settings.enablesWorkshopDiscovery)
            LabeledContent("Local copies") {
                if updates.checking {
                    ProgressView().controlSize(.small)
                } else if updates.failed {
                    Text("Couldn’t check Steam").foregroundStyle(.secondary)
                } else if let date = updates.lastCheck {
                    Text("Checked \(date, style: .relative) ago").foregroundStyle(.secondary)
                }
                Button("Check Now") {
                    Task { await updates.check(library: store, automatic: false) }
                }
                .settingsButton()
                .disabled(updates.checking || store.isRefreshing)
            }
            if !updates.pending.isEmpty {
                ForEach(store.projects.filter { updates.pending.contains($0.id) && !store.isHidden($0)
                    && (store.settings.showsMatureContent || $0.contentRating == .everyone) }) { project in
                    if let links = WorkshopLinks(project.id) {
                        Link(destination: links.page) {
                            HStack {
                                Text(verbatim: project.title).foregroundStyle(.primary).lineLimit(2)
                                Spacer()
                                Text("View Update").fixedSize()
                            }
                            .frame(minHeight: 22)
                            .contentShape(Rectangle())
                        }
                    }
                }
            }
        } header: {
            Text("Wallpaper Updates")
        } footer: {
            Text("Keira sends downloaded wallpaper and base IDs to Steam at most daily for automatic checks. Files stay unchanged.")
        }
    }

    private func commandRow(number: Int, command: String) -> some View {
        HStack(spacing: 10) {
            Text("\(number)")
                .font(.caption.monospacedDigit().bold())
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .background(.quaternary, in: Circle())
            Text(command)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copiedCommand = command
            } label: {
                Label(
                    copiedCommand == command ? "Copied" : "Copy",
                    systemImage: copiedCommand == command ? "checkmark" : "doc.on.doc"
                )
            }
            .buttonStyle(.borderless)
            .fixedSize()
            .accessibilityLabel(copiedCommand == command ? "Copied command \(number)" : "Copy command \(number)")
        }
    }

    private func openSteamConsole() {
        guard let url = URL(string: "steam://open/console") else { return }
        NSWorkspace.shared.open(url)
    }

    private func refreshStatus() {
        status = LocalSteamInstallInspector().inspect()
    }
}
