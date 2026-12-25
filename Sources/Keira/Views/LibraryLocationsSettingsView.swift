import AppKit
import SwiftUI

struct LibraryLocationsSettingsView: View {
    @Bindable var store: WallpaperStore

    @State private var ffmpeg = FFmpegSelection.saved()
    @State private var checkingTool = false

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
            }

            Section("Wallpapers") {
                SettingsActionRow("Import wallpapers", "Choose…", "Import Wallpapers…", action: store.importWallpaperProjects)
                SettingsActionRow("Scan for changes", "Rescan", "Rescan Library",
                                  progress: store.isRefreshing ? "Scanning…" : nil) {
                    store.refresh(showNotice: true)
                }
            }

            Section {
                SettingsActionRow("Video conversion", "Choose FFmpeg…", "Choose FFmpeg…",
                                  progress: checkingTool ? "Checking…" : nil, action: chooseFFmpeg)
                if let ffmpeg {
                    HStack {
                        Text(ffmpeg.path)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(ffmpeg.path)
                        Spacer(minLength: 8)
                        Button("Use Automatic Detection") {
                            FFmpegSelection.clear()
                            self.ffmpeg = nil
                        }
                        .settingsButton()
                        .disabled(checkingTool)
                    }
                }
            } footer: {
                Text("When macOS can’t play a WebM, MKV or WMV file, Keira can convert a copy. Keira detects Homebrew’s FFmpeg automatically or uses the standalone executable you choose.")
            }
        }
        .keiraSettingsFormStyle()
    }

    private func chooseFFmpeg() {
        let panel = NSOpenPanel()
        panel.title = "Choose FFmpeg"
        panel.message = "Select a standalone executable named ffmpeg with libx264 and AAC support."
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        checkingTool = true
        Task { @MainActor in
            defer { checkingTool = false }
            do {
                let candidate = try await Task.detached(priority: .userInitiated) {
                    try FFmpegSelection(validating: url)
                }.value
                let alert = NSAlert()
                alert.messageText = "Trust this copy of FFmpeg?"
                alert.informativeText = "Keira will run this program automatically to convert videos, including Workshop wallpapers. Only approve software from a source you trust. If the file changes, you’ll need to choose it again.\n\n" + candidate.path
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Trust FFmpeg")
                guard alert.runModal() == .alertSecondButtonReturn else { return }
                try candidate.save()
                ffmpeg = candidate
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t select FFmpeg"
                alert.informativeText = "Choose an executable Mac binary named ffmpeg, not a folder, script or link."
                alert.runModal()
            }
        }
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
