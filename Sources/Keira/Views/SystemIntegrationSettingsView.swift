import AppKit
import SwiftUI

enum SaverSetupStatus: Equatable {
    case off, live, selected, standalone, chooseNative, chooseStandalone, installStandalone

    init(enabled: Bool, nativeAvailable: Bool, nativeReady: Bool, nativeSelected: Bool,
         saverInstalled: Bool, saverSelected: Bool) {
        if !enabled {
            self = .off
        } else if nativeAvailable && nativeReady {
            self = .live
        } else if nativeAvailable && nativeSelected {
            self = .selected
        } else if saverInstalled && saverSelected {
            self = .standalone
        } else if nativeAvailable {
            self = .chooseNative
        } else {
            self = saverInstalled ? .chooseStandalone : .installStandalone
        }
    }
}

struct SystemIntegrationSettingsView: View {
    @Bindable var store: WallpaperStore
    @State private var status = SaverSetupStatus.off
    @State private var showsMaintenance = false

    var body: some View {
        @Bindable var settings = store.settings

        SettingsPage(title: "Lock Screen & Saver") {
            Form {
                Section {
                    Toggle("Desktop", isOn: $settings.syncSystemWallpaper)
                    Toggle("Lock Screen and Screen Saver", isOn: $settings.syncScreenSaver)
                    if settings.syncScreenSaver {
                        setup
                    }
                } header: {
                    Text("Wallpaper Sync")
                }

                if settings.syncScreenSaver {
                    Section {
                        DisclosureGroup("Setup and Repair", isExpanded: $showsMaintenance) {
                            if store.nativeLockScreenExtensionAvailable {
                                Divider()
                                SettingsActionRow("Live Wallpaper", "Repair…", "Repair Live Wallpaper…",
                                          action: store.repairNativeWallpaperSetup)
                            }
                            if status != .installStandalone {
                                Divider()
                                let installed = store.screenSaverInstalled
                                SettingsActionRow("Standalone Screen Saver", installed ? "Repair" : "Install",
                                          installed ? "Repair Standalone Screen Saver" : "Install Standalone Screen Saver",
                                          action: installSaver)
                            }
                            if status != .chooseStandalone {
                                Divider()
                                SettingsActionRow("Screen Saver Settings", "Open…", "Open Screen Saver Settings…",
                                          action: store.openScreenSaverSettings)
                            }
                        }
                    }
                }
            }
            .keiraSettingsFormStyle()
        }
        .onAppear { refreshStatus() }
        .onChange(of: settings.syncSystemWallpaper) { store.systemIntegrationSettingsDidChange() }
        .onChange(of: settings.syncScreenSaver) {
            showsMaintenance = false
            store.systemIntegrationSettingsDidChange()
            refreshStatus()
        }
        .onChange(of: store.applyLifecycle) { refreshStatus() }
        .onChange(of: store.nativeWallpaperActivationPendingProjectID) { refreshStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.nativeWallpaperActivationMayHaveChanged()
            refreshStatus()
        }
    }

    @ViewBuilder
    private var setup: some View {
        switch status {
        case .off:
            EmptyView()
        case .live:
            statusLabel("Live wallpaper active")
        case .selected:
            statusLabel("Keira selected in System Settings")
        case .standalone:
            statusLabel("Standalone screen saver configured")
        case .chooseNative:
            if store.appliedProjectID == nil {
                Text("Apply a wallpaper in Keira first.")
                    .foregroundStyle(.secondary)
            } else {
                SettingsActionRow("Select Keira for both Wallpaper and Screen Saver.",
                          "Open…", "Open Wallpaper Settings…", action: store.openWallpaperSettings)
            }
        case .chooseStandalone:
            SettingsActionRow("Select Keira in Screen Saver Settings.", "Open…",
                      "Open Screen Saver Settings…", action: store.openScreenSaverSettings)
        case .installStandalone:
            SettingsActionRow("Screen Saver", "Install", "Install Screen Saver", action: installSaver)
        }
    }

    private func statusLabel(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle")
            .foregroundStyle(.secondary)
            .font(.callout)
    }

    private func installSaver() {
        store.installScreenSaver()
        refreshStatus()
    }

    private func refreshStatus() {
        guard store.settings.syncScreenSaver else {
            status = .off
            return
        }
        status = SaverSetupStatus(
            enabled: true, nativeAvailable: store.nativeLockScreenExtensionAvailable,
            nativeReady: store.nativeLockScreenSetupComplete,
            nativeSelected: NativeWallpaperExtensionPublisher.hasPersistedIdleSelection,
            saverInstalled: store.screenSaverInstalled, saverSelected: store.screenSaverSelected
        )
    }
}
