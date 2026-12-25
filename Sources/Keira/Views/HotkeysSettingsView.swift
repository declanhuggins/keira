import SwiftUI

struct HotkeysSettingsView: View {
  @Bindable private var controller = GlobalHotkeyController.shared

  var body: some View {
    SettingsPage(title: "Keyboard Shortcuts") {
      Form {
        Section {
          ForEach(GlobalHotkeyAction.allCases) { action in
            GlobalHotkeyRow(action: action, controller: controller)
          }
        } header: {
          Text("Global Shortcuts")
        } footer: {
          Text("These shortcuts work while Keira is in the background.")
        }

        Section("Library and Discover") {
          LabeledContent("Find", value: "⌘F")
          LabeledContent("Refresh", value: "⌘R")
          LabeledContent("Previous Wallpaper", value: "⌥⌘←")
          LabeledContent("Next Wallpaper", value: "⌥⌘→")
          LabeledContent("Show or Hide Sidebar", value: "⌃⌘S")
          LabeledContent("Show or Hide Inspector", value: "⌥⌘I")
          LabeledContent("Switch Browser Size", value: "⇧⌘B")
        }
        Section("Library") {
          LabeledContent("New Collection", value: "⇧⌘N")
          LabeledContent("Select All Wallpapers", value: "⌘A")
          LabeledContent("Deselect All Wallpapers", value: "⌘D")
          LabeledContent("Apply as Wallpaper", value: "⌘Return")
          LabeledContent("Preview in New Window", value: "⇧⌘P")
        }
        Section("Discover") {
          LabeledContent("Back", value: "⌘[")
          LabeledContent("Forward", value: "⌘]")
        }
      }
      .keiraSettingsFormStyle()
    }
  }
}

private struct GlobalHotkeyRow: View {
  @State private var editing = false
  let action: GlobalHotkeyAction
  @Bindable var controller: GlobalHotkeyController

  private var shortcut: Binding<GlobalHotkeyShortcut> {
    Binding(
      get: { controller.preferences.shortcut(for: action) },
      set: { controller.preferences.update($0, for: action) }
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(action.title)
        Spacer(minLength: 8)
        Button(shortcut.wrappedValue.displayName) { editing = true }
          .settingsButton()
          .accessibilityLabel("Edit \(action.title) shortcut")
          .accessibilityValue("\(shortcut.wrappedValue.modifiers.title) \(shortcut.wrappedValue.key.title)")
          .popover(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 12) {
              Text(action.title).font(.headline)
              Picker("Modifiers", selection: shortcut.modifiers) {
                ForEach(GlobalHotkeyModifiers.allCases) { modifiers in
                  Text(modifiers.displaySymbol)
                    .accessibilityLabel(modifiers.title)
                    .tag(modifiers)
                }
              }
              .pickerStyle(.segmented)
              Picker("Key", selection: shortcut.key) {
                ForEach(GlobalHotkeyKey.allCases) { key in
                  Text(key.title).tag(key)
                }
              }
              .pickerStyle(.menu)
            }
            .padding()
            .frame(width: 300)
          }

        Toggle(action.title, isOn: shortcut.isEnabled)
          .labelsHidden()
      }

      if let message = controller.state(for: action).message {
        Label(message, systemImage: "exclamationmark.triangle.fill")
          .font(.caption)
          .foregroundStyle(.orange)
      }
    }
  }
}
