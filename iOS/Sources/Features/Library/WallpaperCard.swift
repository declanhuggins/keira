import SwiftUI

struct WallpaperCard: View {
    @Environment(AppModel.self) private var model
    @State private var confirmsDeletion = false
    let project: WallpaperProject

    var body: some View {
        NavigationLink(value: AppRoute.project(project.id)) {
            KeiraMediaTile(
                title: project.title,
                trailingBadge: trailingBadge
            ) {
                ProjectArtwork(project: project)
            }
        }
        .buttonStyle(KeiraTileButtonStyle())
        .contextMenu {
            Button(model.isFavorite(project) ? "Remove Favorite" : "Favorite", systemImage: "heart") {
                model.toggleFavorite(project)
            }
            if project.mobilePlaybackSupport != .blocked {
                Button("Open", systemImage: "play.fill") { model.play(project) }
            }
            Button("Export", systemImage: "square.and.arrow.up") {
                model.presentedSheet = .export(project.id)
            }
            Button("Delete from This iPhone", systemImage: "trash", role: .destructive) {
                confirmsDeletion = true
            }
            if let workshopID = project.workshopID {
                Link("View or report on Steam", destination: workshopID.workshopURL)
                Button("Hide Workshop Item", systemImage: "eye.slash", role: .destructive) {
                    model.hideWallpaper(id: project.id)
                }
            }
        }
        .confirmationDialog(
            "Delete \(project.title) from this iPhone?",
            isPresented: $confirmsDeletion,
            titleVisibility: .visible
        ) {
            Button("Delete Wallpaper", role: .destructive) {
                Task { await model.deleteFromThisIPhone(project) }
            }
        } message: {
            Text("This removes Keira’s local copy. You can import it again later if it remains available on the paired desktop.")
        }
    }

    private var trailingBadge: KeiraMediaBadgeDescriptor? {
        if model.isFavorite(project) {
            return .init(
                title: "Favorite",
                systemImage: "heart.fill",
                tint: KeiraTheme.hearthCopper
            )
        }
        if project.mobilePlaybackSupport == .previewOnly {
            return .init(
                title: "Preview",
                systemImage: "eye.fill",
                tint: KeiraTheme.pathGold
            )
        }
        return nil
    }
}

struct RemoteWallpaperCard: View {
    @Environment(AppModel.self) private var model
    let remote: RemoteWallpaper

    var body: some View {
        ZStack(alignment: .topLeading) {
            KeiraMediaTile(
                title: remote.title,
                trailingBadge: remote.isDownloaded
                    ? .init(title: "Ready", systemImage: "checkmark.circle.fill", tint: KeiraTheme.auroraCyan)
                    : nil
            ) {
                RemoteArtwork(remote: remote)
            }

            Button(action: beginDownload) {
                Image(systemName: remote.isDownloaded ? "checkmark" : "arrow.down")
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(KeiraCardActionButtonStyle(
                tint: remote.isDownloaded ? KeiraTheme.auroraCyan : KeiraTheme.motionViolet
            ))
            .disabled(remote.isDownloaded || model.isDownloadingFromDesktop(remote.id))
            .opacity(model.isDownloadingFromDesktop(remote.id) ? 0.62 : 1)
            .accessibilityLabel(buttonTitle)
            .accessibilityHint(
                remote.isDownloaded
                    ? "Already in the Keira library"
                    : "Downloads this wallpaper from the paired desktop"
            )
            .padding(8)
        }
        .contextMenu {
            if let identifier = try? WorkshopIdentifier(parsing: remote.id) {
                Link("View or report on Steam", destination: identifier.workshopURL)
            }
            Button("Hide Workshop Item", systemImage: "eye.slash", role: .destructive) {
                model.hideWallpaper(id: remote.id)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func beginDownload() {
        guard let identifier = WorkshopIdentifier(rawValue: remote.id) else {
            model.notice = AppNotice(
                kind: .error,
                title: "Download unavailable",
                message: "The desktop returned an invalid Workshop identifier. Refresh the desktop library and try again."
            )
            return
        }
        model.prepareDesktopDownloadUI(itemID: remote.id)
        Task { await download(identifier) }
    }

    private func download(_ identifier: WorkshopIdentifier) async {
        do {
            try await model.download(identifier)
            Haptics.success(enabled: model.settings.hapticsEnabled)
        } catch {
            model.notice = AppNotice(
                kind: .error,
                title: "Download failed",
                message: error.localizedDescription
            )
        }
    }

    private var buttonTitle: String {
        if remote.isDownloaded { return "Downloaded" }
        guard let progress = model.syncProgressByItem[remote.id] else { return "Download" }
        switch progress.phase {
        case .requestingDesktop: return "Requesting…"
        case .waitingForSteam: return "Waiting for Steam…"
        case .fetchingManifest: return "Connecting…"
        case .downloading: return "Downloading…"
        case .verifying: return "Verifying…"
        case .installing: return "Installing…"
        case .complete: return "Finishing…"
        case .failed: return "Retry Download"
        }
    }
}
