import SwiftUI

struct MotionSettingsView: View {
  @Bindable var store: WallpaperStore
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotionEnabled

  var body: some View {
    @Bindable var settings = store.settings

    SettingsPage(title: "Motion") {
      Form {
        Section {
          Toggle(
            "Follow macOS Reduce Motion",
            isOn: $settings.respectsSystemReduceMotion
          )
        } footer: {
          if settings.respectsSystemReduceMotion && systemReduceMotionEnabled {
            Text("Reduce Motion is on. Previews and wallpapers stay still.")
          }
        }

        Section("Wallpaper") {
          motionToggle("Animate desktop", mode: $settings.desktopWallpaperMotion)
          motionToggle("Animate Lock Screen and Screen Saver", mode: $settings.lockScreenWallpaperMotion)
        }

        PreviewMotionSettingsSection(
          title: "Library Previews",
          normalMode: $settings.libraryPreviewMotion,
          hoverMode: $settings.libraryPreviewHoverMotion
        )

        PreviewMotionSettingsSection(
          title: "Wallpaper Details",
          normalMode: $settings.inspectorPreviewMotion,
          hoverMode: $settings.inspectorPreviewHoverMotion
        )
      }
      .keiraSettingsFormStyle()
    }
    .onChange(of: settings.respectsSystemReduceMotion) {
      store.motionSettingsDidChange()
    }
    .onChange(of: settings.desktopWallpaperMotion) {
      store.motionSettingsDidChange()
    }
    .onChange(of: settings.lockScreenWallpaperMotion) {
      store.motionSettingsDidChange()
    }
  }
}

private func motionToggle(_ title: LocalizedStringKey, mode: Binding<WallpaperMotionMode>) -> some View {
  Toggle(title, isOn: Binding(
    get: { mode.wrappedValue == .animated },
    set: { mode.wrappedValue = $0 ? .animated : .still }
  ))
}

private struct PreviewMotionSettingsSection: View {
  let title: String
  @Binding var normalMode: WallpaperMotionMode
  @Binding var hoverMode: WallpaperHoverMotionMode

  var body: some View {
    Section(title) {
      motionToggle("Animate previews", mode: $normalMode)
      SettingsSegments(title: "On hover", selection: $hoverMode) {
        ForEach(WallpaperHoverMotionMode.allCases, id: \.self) { mode in
          Text(mode == .sameAsNormal ? "No Change" : mode.title).tag(mode)
        }
      }
    }
  }
}
