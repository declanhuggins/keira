import SwiftUI

struct AppRootView: View {
    @Environment(AppModel.self) private var model
    @State private var intentRouter = AppIntentRouter.shared
    @State private var discoverStore = DiscoverStore()

    var body: some View {
        @Bindable var model = model

        tabs
            .environment(discoverStore)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                DesktopImportActivityBar()
            }
        .sheet(item: $model.presentedSheet) { sheet in
            switch sheet {
            case .acquire:
                NavigationStack { AcquireWallpaperView(isSheet: true) }
            case .pairHost:
                NavigationStack { PairHostView() }
            case .export(let projectID):
                if let project = model.project(id: projectID) {
                    NavigationStack { WallpaperExportView(project: project) }
                }
            }
        }
        .fullScreenCover(item: $model.presentedPlayer, onDismiss: {
            if let pendingSheet = model.pendingSheetAfterPlayerDismissal {
                model.pendingSheetAfterPlayerDismissal = nil
                model.presentedSheet = pendingSheet
            }
        }) { presentation in
            if let project = model.project(id: presentation.projectID) {
                WallpaperPlayerView(project: project)
            }
        }
        .noticeOverlay($model.notice)
        .task { await model.start() }
        .onOpenURL { model.openURL($0) }
        .onChange(of: intentRouter.pendingWorkshopInput, initial: true) { _, input in
            guard let input else { return }
            model.openWorkshopInput(input)
            intentRouter.pendingWorkshopInput = nil
        }
        .onChange(of: intentRouter.pendingExportProjectID, initial: true) { _, projectID in
            guard let projectID, model.project(id: projectID) != nil else { return }
            model.presentedPlayer = nil
            model.presentedSheet = .export(projectID)
            intentRouter.pendingExportProjectID = nil
        }
        .onChange(of: model.selectedTab) { _, _ in
            Haptics.selection(enabled: model.settings.hapticsEnabled)
        }
    }

    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 27, *) {
            modernTabs
        } else {
            compatibleTabs
        }
    }

    @available(iOS 27, *)
    private var modernTabs: some View {
        @Bindable var model = model

        return TabView(selection: $model.selectedTab) {
            Tab("Home", systemImage: "sparkles", value: .home) {
                appStack { HomeView() }
            }
            Tab("Discover", systemImage: "sparkle.magnifyingglass", value: .discover) {
                appStack { DiscoverView() }
            }
            Tab("Library", systemImage: "rectangle.grid.2x2.fill", value: .library) {
                appStack { LibraryView() }
            }
            Tab("Settings", systemImage: "gearshape.fill", value: .settings) {
                appStack { SettingsView() }
            }
        }
    }

    private var compatibleTabs: some View {
        @Bindable var model = model

        return TabView(selection: $model.selectedTab) {
            Tab("Home", systemImage: "sparkles", value: .home) {
                appStack { HomeView() }
            }
            Tab("Discover", systemImage: "sparkle.magnifyingglass", value: .discover) {
                appStack { DiscoverView() }
            }
            Tab("Library", systemImage: "rectangle.grid.2x2.fill", value: .library) {
                appStack { LibraryView() }
            }
            Tab("Settings", systemImage: "gearshape.fill", value: .settings) {
                appStack { SettingsView() }
            }
        }
    }

    private func appStack<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            content()
                .navigationDestination(for: AppRoute.self) { route in
                    switch route {
                    case .project(let id):
                        if let project = model.project(id: id) {
                            WallpaperDetailView(project: project)
                        }
                    case .player(let id):
                        if let project = model.project(id: id) {
                            WallpaperDetailView(project: project)
                                .task { model.play(project) }
                        }
                    case .hostPairing:
                        PairHostView()
                    case .export(let id):
                        if let project = model.project(id: id) {
                            WallpaperExportView(project: project)
                        }
                    }
                }
        }
    }
}

private struct DesktopImportActivityBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let progress = activeImport {
            HStack(spacing: 11) {
                progressIndicator(progress)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(for: progress))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(status(for: progress))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if progress.totalBytes > 0, progress.phase == .downloading {
                    Text(fraction(progress).formatted(.percent.precision(.fractionLength(0))))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial)
            .overlay(alignment: .bottom) {
                if progress.phase == .downloading, progress.totalBytes > 0 {
                    ProgressView(value: fraction(progress))
                        .progressViewStyle(.linear)
                        .tint(KEIRATheme.auroraCyan)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var activeImport: CompanionSyncProgress? {
        let active = model.syncProgressByItem.values.filter {
            $0.phase != .failed && $0.phase != .complete
        }
        if let current = active.sorted(by: { lhs, rhs in
            model.syncPhaseRank(lhs.phase) > model.syncPhaseRank(rhs.phase)
        }).first {
            return current
        }
        return model.syncProgressByItem.values.sorted { lhs, rhs in
            model.syncPhaseRank(lhs.phase) > model.syncPhaseRank(rhs.phase)
        }.first
    }

    @ViewBuilder
    private func progressIndicator(_ progress: CompanionSyncProgress) -> some View {
        if progress.phase == .failed {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(KEIRATheme.hearthCopper)
        } else if progress.phase == .complete {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(KEIRATheme.auroraCyan)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func wallpaperTitle(_ progress: CompanionSyncProgress) -> String {
        model.remoteWallpapers.first(where: { $0.id == progress.itemID })?.title
            ?? "wallpaper \(progress.itemID)"
    }

    private func title(for progress: CompanionSyncProgress) -> String {
        switch progress.phase {
        case .failed: "Import failed"
        case .complete: "Ready on iPhone"
        default: "Importing \(wallpaperTitle(progress))"
        }
    }

    private func status(for progress: CompanionSyncProgress) -> String {
        switch progress.phase {
        case .requestingDesktop: "Rendering on your desktop…"
        case .waitingForSteam: "Waiting for Steam on your desktop…"
        case .fetchingManifest: "Preparing secure transfer…"
        case .downloading: "Receiving full-quality rendition…"
        case .verifying: "Verifying files…"
        case .installing: "Installing…"
        case .complete: "Import complete"
        case .failed: "Tap Get to retry"
        }
    }

    private func fraction(_ progress: CompanionSyncProgress) -> Double {
        guard progress.totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(progress.completedBytes) / Double(progress.totalBytes)))
    }
}
