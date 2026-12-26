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
                    Toggle("Sync desktop background", isOn: $settings.syncSystemWallpaper)
                    Toggle("Sync Lock Screen and screen saver", isOn: $settings.syncScreenSaver)
                } footer: {
                    if settings.syncScreenSaver && status != .installStandalone { setup }
                }
                if status == .installStandalone {
                    Section {
                        SettingsActionRow("Keira screen saver", "Install", "Install Screen Saver", action: installSaver)
                    }
                }

                Section("System Settings") {
                    SettingsActionRow("Wallpaper", "Open…", "Open Wallpaper Settings…",
                                      action: store.openWallpaperSettings)
                    SettingsActionRow("Screen Saver", "Open…", "Open Screen Saver Settings…",
                                      action: store.openScreenSaverSettings)
                }

                if settings.syncScreenSaver && (store.nativeLockScreenExtensionAvailable || status != .installStandalone) {
                    Section {
                        SettingsDisclosureRow(title: "Troubleshooting", isExpanded: $showsMaintenance)
                        if showsMaintenance {
                            if store.nativeLockScreenExtensionAvailable {
                                SettingsActionRow("Live wallpaper", "Repair…", "Repair Live Wallpaper…",
                                                  action: store.repairNativeWallpaperSetup)
                            }
                            if status != .installStandalone {
                                let installed = store.screenSaverInstalled
                                SettingsActionRow("Standalone screen saver", installed ? "Repair" : "Install",
                                                  installed ? "Repair Standalone Screen Saver" : "Install Standalone Screen Saver",
                                                  action: installSaver)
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
            statusLabel("Keira screen saver selected")
        case .chooseNative:
            if store.appliedProjectID == nil {
                Text("Apply a wallpaper in Keira first.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Open Wallpaper, select Keira, then turn on Show as Screen Saver.")
            }
        case .chooseStandalone:
            Text("Open Screen Saver and select Keira.")
        case .installStandalone:
            EmptyView()
        }
    }

    private func statusLabel(_ text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
            Text(text)
        }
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
