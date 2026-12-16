import SwiftUI

struct GeneralSettingsView: View {
  @Bindable var store: WallpaperStore

  var body: some View {
    @Bindable var settings = store.settings

    SettingsPage(title: "General") {
      Form {
        Section {
          Toggle(
            "Launch Keira at login",
            isOn: Binding(
              get: { store.launchesAtLogin },
              set: { store.setLaunchesAtLogin($0) }
            ))
          Toggle("Hide Keira in the Dock", isOn: $settings.hidesDockIcon)
          SettingsSegments(title: "Appearance", selection: $settings.appearance) {
            ForEach(ApplicationAppearance.allCases, id: \.self) { appearance in
              Text(appearance.title).tag(appearance)
            }
          }
        }

        Section("Library") {
          Toggle(
            "Refresh library automatically",
            isOn: $settings.automaticallyRefresh
          )
          Toggle(
            "Apply wallpapers with one click",
            isOn: $settings.appliesWallpaperOnSelection
          )
          .help(
            "Single-click applies immediately when enabled. Double-click always applies a wallpaper."
          )
          Toggle(
            "Show macOS wallpapers",
            isOn: $settings.includesMacOSWallpapers
          )
          .help(
            "Includes Apple images and Aerials. Some require an internet connection."
          )
          Toggle(
            "Hide mature content",
            isOn: $settings.hidesMatureContent
          )
          .help(
            "Hides Questionable and Mature wallpapers. Discover shows only items rated Everyone."
          )
        }
      }
      .keiraSettingsFormStyle()
    }
    .onChange(of: settings.hidesDockIcon) { store.applicationPresentationDidChange() }
    .onChange(of: settings.appearance) { store.appearanceSettingDidChange() }
    .onChange(of: settings.includesMacOSWallpapers) { store.refresh(showNotice: true) }
    .onChange(of: settings.showsMatureContent) { store.contentSafetySettingsDidChange() }
  }
}

extension ApplicationAppearance {
  var title: String {
    switch self {
    case .system: "System"
    case .dark: "Dark"
    case .light: "Light"
    }
  }
}
