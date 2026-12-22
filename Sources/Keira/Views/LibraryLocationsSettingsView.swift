import AppKit
import SwiftUI

struct LibraryLocationsSettingsView: View {
    @Bindable var store: WallpaperStore

    var body: some View {
        Form {
            Section {
                SettingsActionRow("Additional folders", "Add…", "Add Library Folder…", action: store.addLibraryFolder)
                ForEach(store.settings.customLibraryRoots, id: \.path) { root in
                    LibraryLocationRow(
                        root: root,
                        reveal: { NSWorkspace.shared.activateFileViewerSelecting([root]) },
                        remove: { store.removeLibraryFolder(root) }
                    )
                }
            } footer: {
                Text("Steam folders are detected automatically. Removing a folder keeps its files.")
            }

            Section("Wallpapers") {
                SettingsActionRow("Import wallpapers", "Choose…", "Import Wallpapers…", action: store.importWallpaperProjects)
                SettingsActionRow("Scan for changes", store.isRefreshing ? "Scanning…" : "Rescan", "Rescan Library") {
                    store.refresh(showNotice: true)
                }
                .disabled(store.isRefreshing)
            }
        }
        .keiraSettingsFormStyle()
    }
}

private struct LibraryLocationRow: View {
    let root: URL
    let reveal: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "externaldrive.fill")
                .foregroundStyle(.secondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(root.lastPathComponent)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Text(root.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 12)

            Button("Show in Finder", action: reveal).settingsButton()

            Button(role: .destructive, action: remove) {
                Label("Remove", systemImage: "minus.circle")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .controlHoverHighlight(in: .rect(cornerRadius: 5).inset(by: -4))
            .help("Remove this library location")
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Show in Finder", action: reveal)
            Divider()
            Button("Remove Location", role: .destructive, action: remove)
        }
    }
}
