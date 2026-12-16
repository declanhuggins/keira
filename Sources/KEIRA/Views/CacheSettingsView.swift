import AppKit
import SwiftUI

struct CacheSettingsView: View {
    @Bindable var store: WallpaperStore
    @State private var snapshot: CacheUsageSnapshot?
    @State private var librarySnapshot: WallpaperLibraryUsageSnapshot?
    @State private var isWorking = false
    @State private var message: String?
    @State private var confirmsClear = false

    var body: some View {
        @Bindable var preferences = store.cacheNetworkPreferences

        SettingsPage(title: "Cache & Network") {
            Form {
                Section {
                    Picker("macOS wallpapers", selection: $preferences.appleMediaNetworkMode) {
                        ForEach(AppleMediaNetworkMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                } header: {
                    Text("Network")
                } footer: {
                    Text(preferences.appleMediaNetworkMode.detail)
                }

                Section("Aerials") {
                    Toggle("Remove old downloads automatically", isOn: $preferences.automaticallyPrunesCache)
                    if preferences.automaticallyPrunesCache {
                        Picker("Storage limit", selection: $preferences.managedCacheBudget) {
                            ForEach(ManagedCacheBudget.allCases, id: \.self) { budget in
                                Text(format(budget.byteCount)).tag(budget)
                            }
                        }
                    }
                }

                Section("Storage") {
                    HStack {
                        if let snapshot {
                            let summary = KEIRADiskUsageSummary(cache: snapshot, libraries: librarySnapshot)
                            Text("\(format(summary.totalByteCount)) used")
                        } else {
                            Text("Disk usage")
                        }
                        Spacer()
                        if isWorking { ProgressView().controlSize(.small) }
                        Button("Refresh", action: refresh).settingsButton().disabled(isWorking)
                    }
                    if let snapshot {
                        ForEach(snapshot.categories.filter { $0.byteCount > 0 }) { category in
                            usageRow(category.title, category.directoryURL, category.byteCount)
                        }
                    }
                    if let librarySnapshot {
                        ForEach(librarySnapshot.categories.filter { $0.byteCount > 0 }) { category in
                            usageRow(category.title, category.directoryURL, category.byteCount)
                        }
                    }
                }

                Section {
                    LabeledContent("Cache") {
                        if let snapshot { Text(format(snapshot.totalByteCount)) }
                        Button("Show in Finder") {
                            try? FileManager.default.createDirectory(
                                at: KEIRAFileSystemPaths.current.cachesRoot,
                                withIntermediateDirectories: true
                            )
                            NSWorkspace.shared.open(KEIRAFileSystemPaths.current.cachesRoot)
                        }
                        .settingsButton()
                        Button("Clear…", role: .destructive) { confirmsClear = true }
                            .settingsButton()
                            .accessibilityLabel("Clear Cache…")
                            .disabled(isWorking || snapshot?.totalFileCount == 0)
                    }
                    if let message {
                        Text(message).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Clearing the cache keeps your wallpaper library and Steam downloads.")
                }
            }
            .keiraSettingsFormStyle()
        }
        .task { refresh() }
        .confirmationDialog(
            "Clear Keira’s cache?",
            isPresented: $confirmsClear,
            titleVisibility: .visible
        ) {
            Button("Clear Cache", role: .destructive, action: clear)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Downloaded media can be fetched again. Files currently used by the screen saver are preserved.")
        }
    }

    private func refresh() {
        guard !isWorking else { return }
        isWorking = true
        message = nil
        Task {
            do {
                let customRoots = store.settings.customLibraryRoots
                let result = try await Task.detached {
                    (
                        try CacheManagementService().usageSnapshot(),
                        try WallpaperLibraryUsageService().usageSnapshot(customRoots: customRoots)
                    )
                }.value
                snapshot = result.0
                librarySnapshot = result.1
            } catch {
                message = error.localizedDescription
            }
            isWorking = false
        }
    }

    private func clear() {
        guard !isWorking else { return }
        isWorking = true
        message = nil
        Task {
            do {
                let customRoots = store.settings.customLibraryRoots
                let result = try await Task.detached {
                    (
                        try CacheManagementService().clear(),
                        try WallpaperLibraryUsageService().usageSnapshot(customRoots: customRoots)
                    )
                }.value
                snapshot = result.0
                librarySnapshot = result.1
                message = "Cache cleared."
            } catch {
                message = error.localizedDescription
            }
            isWorking = false
        }
    }

    private func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func usageRow(_ title: String, _ directory: URL, _ bytes: Int64) -> some View {
        LabeledContent(title) {
            Text(format(bytes))
            Button { NSWorkspace.shared.open(directory) } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .controlHoverHighlight(in: .rect(cornerRadius: 5).inset(by: -4))
            .disabled(!FileManager.default.fileExists(atPath: directory.path))
            .help(directory.path)
            .accessibilityLabel("Show \(title) in Finder")
        }
    }
}

struct KEIRADiskUsageSummary: Equatable {
    let totalByteCount: Int64
    let totalFileCount: Int

    init(cache: CacheUsageSnapshot?, libraries: WallpaperLibraryUsageSnapshot?) {
        let (byteCount, byteOverflow) = (cache?.totalByteCount ?? 0)
            .addingReportingOverflow(libraries?.totalByteCount ?? 0)
        totalByteCount = byteOverflow ? .max : byteCount

        let (fileCount, fileOverflow) = (cache?.totalFileCount ?? 0)
            .addingReportingOverflow(libraries?.totalFileCount ?? 0)
        totalFileCount = fileOverflow ? .max : fileCount
    }
}

private extension AppleMediaNetworkMode {
    var title: String {
        switch self {
        case .offline: "Offline"
        case .streamOnly: "Stream only"
        case .streamAndDownload: "Stream and download"
        }
    }

    var detail: String {
        switch self {
        case .offline:
            "Only wallpapers saved on this Mac can play."
        case .streamOnly:
            "Stream Aerials on the desktop. The Lock Screen and screen saver use local files only."
        case .streamAndDownload:
            "Stream Aerials and save them as needed for the Lock Screen and screen saver."
        }
    }
}
