import CoreImage.CIFilterBuiltins
import SwiftUI

struct WorkshopDownloadActions: View {
    let item: SteamWorkshopItem
    let library: WallpaperStore
    private var credentials: SteamWorkshopCredentials { .shared }

    var body: some View {
        if WorkshopDownload.supports(item) {
            HStack(spacing: 8) {
                Button {
                    library.workshopAcquisition.download(item, library: library)
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                        .lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
                }
                .keiraProminentGlassButtonStyle()
                .controlSize(.large)
                .disabled(credentials.downloadBusy)
                .help("Download a local copy without subscribing")
                WorkshopSubscriptionButton(library: library, publishedFileID: item.id, item: item, secondary: true)
            }
            if library.workshopAcquisition.waitingForSteam == item.id {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Waiting for Steam to download…")
                }.font(.callout).foregroundStyle(.secondary)
            } else if credentials.access == .guest {
                Text("Use one Steam sign-in to subscribe and download.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } else {
            WorkshopSubscriptionButton(library: library, publishedFileID: item.id, item: item)
        }
        WorkshopSubscriptionError(publishedFileID: item.id)
        if !SteamWorkshopItemOpener.hasSteam {
            Button("Import an Existing Wallpaper…") { library.importWallpaperProjects() }.buttonStyle(.link)
        }
    }
}

struct WorkshopSceneAssetsButton: View {
    let store: WallpaperStore
    @State private var showingSetup = false

    var body: some View {
        Button("Install from Steam…") { showingSetup = true }
            .settingsButton()
            .disabled(SteamWorkshopCredentials.shared.downloadBusy)
            .accessibilityLabel("Install shared Wallpaper Engine assets from Steam")
            .sheet(isPresented: $showingSetup) {
                WorkshopDownloadSheet(library: store, installAssets: true)
            }
    }
}

struct WorkshopDownloadSheet: View {
    var transfer: WorkshopAcquisition.Request?
    var library: WallpaperStore?
    var installAssets = false
    var forSubscriptions = false
    @State private var includeAssets = false
    @State private var installingAssets = false
    private var credentials: SteamWorkshopCredentials { .shared }
    @Environment(\.dismiss) private var dismiss
    @State private var phase: WorkshopDownload.Phase?
    @State private var failure: String?
    @State private var job: Task<Void, Never>?
    @State private var stopping = false

    private var needsSetup: Bool { credentials.needsSteamSignIn }
    private var resuming: Bool { (credentials.access == .guest || forSubscriptions) && !needsSetup }
    private var offerAssets: Bool {
        transfer?.item.wallpaperType == "Scene" && library?.sceneRuntimeAvailability.assetsDirectoryURL == nil
    }

    private var heading: String {
        if installAssets { return "Install Shared Scene Assets" }
        if transfer == nil { return resuming ? "Use Saved Steam Account" : "Sign In to Steam" }
        return needsSetup ? "Sign In to Download" : "Download Wallpaper"
    }

    private var actionTitle: String {
        if resuming { return forSubscriptions ? "Use Steam" : "Use Steam and Download" }
        if !needsSetup { return failure != nil ? "Retry" : installAssets ? "Install Assets" : "Download" }
        return "Continue to Steam"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(heading).font(.title3.bold())
            if let transfer { Text(verbatim: transfer.item.title).lineLimit(2).foregroundStyle(.secondary) }
            switch phase {
            case nil:
                if installAssets {
                    Text("Download Wallpaper Engine’s shared materials and shaders from Steam. Keira keeps them in Application Support and leaves your Scene playback settings unchanged.")
                } else if offerAssets {
                    Toggle("Also install shared Scene assets from Steam", isOn: $includeAssets)
                    Text(library?.sceneRuntimeAvailability.setupError == .assetsNotFound
                        ? "Your renderer requires these files. You can also choose an assets folder in Settings."
                        : "Some scenes need extra textures or fonts. You can add them later in Settings → Scene Wallpapers.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if transfer?.subscribed == true && needsSetup {
                    Text("Subscribed. Sign in with Steam Guard to download here without waiting for the Steam app.")
                }
                if resuming, let session = credentials.steamSession {
                    Text(forSubscriptions
                        ? "Use \(session.name) for Workshop subscriptions and downloads?"
                        : "Leave Guest mode and download using the saved Steam account \(session.name)?")
                } else if needsSetup {
                    Text("Scan the QR code with Steam Guard using the account that owns Wallpaper Engine. Keira saves your sign-in in Keychain on this Mac.")
                    if credentials.steamSession?.isLegacy == true {
                        Text("Approving replaces your old helper sign-in and removes its saved session from this Mac.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Text(credentials.hasAPIKey && !forSubscriptions
                        ? "This account downloads wallpapers. Your API key still manages subscriptions."
                        : "One sign-in covers subscriptions and downloads. You can sign out in Steam Workshop settings.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let transfer, needsSetup || resuming {
                    Text(transfer.instant ? "After sign-in, Keira will download and apply this wallpaper." : "After sign-in, Keira will download this wallpaper to your Library.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            case .connecting: progress("Connecting to Steam…")
            case .scan(let url):
                Text("Scan with Steam Guard. Approve only the sign-in you started for Keira on Mac.")
                if let image = Self.qrCode(url) {
                    Image(decorative: image, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 222, height: 222)
                        .padding(24)
                        .background(.white)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Steam Guard sign-in QR code")
                } else {
                    Text("Couldn’t display the Steam Guard code. Cancel and try again.")
                }
            case .downloading(let percent):
                let status = installingAssets ? "Downloading shared assets…" : "Downloading wallpaper…"
                if let percent {
                    ProgressView("\(status) \(percent)%", value: Double(percent), total: 100)
                } else { progress(status) }
            case .verifying: progress(needsSetup ? "Checking Steam access…" : installingAssets ? "Checking shared assets…" : "Checking wallpaper files…")
            }
            HStack {
                Spacer()
                Button(stopping ? "Cancelling…" : "Cancel") {
                    if let job {
                        stopping = true
                        job.cancel()
                    } else { dismiss() }
                }
                .disabled(stopping)
                .keyboardShortcut(.cancelAction)
                if job == nil {
                    Button(actionTitle, action: start)
                        .disabled(credentials.downloadBusy)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 420)
        .interactiveDismissDisabled(job != nil)
        .onAppear {
            let availability = library?.sceneRuntimeAvailability
            includeAssets = offerAssets && availability?.setupError == .assetsNotFound
            // Don't prompt on every download when shared files are optional.
            if transfer != nil, credentials.activeSteamSession != nil,
               !offerAssets || availability?.supportsStandaloneScenes == true {
                start()
            }
        }
        .onDisappear { job?.cancel() }
    }

    private func progress(_ text: String) -> some View {
        HStack { ProgressView().controlSize(.small); Text(text) }
    }

    nonisolated static func qrCode(_ url: String) -> CGImage? {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(url.utf8)
        guard let image = generator.outputImage else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }

    private func start() {
        guard job == nil, credentials.beginDownload() else { return }
        failure = nil
        phase = .connecting
        job = Task {
            defer { credentials.finishDownload(); job = nil; phase = nil; stopping = false; installingAssets = false }
            do {
                let download = WorkshopDownload(paths: .current)
                if resuming { credentials.select(.steam) }
                if needsSetup {
                    let session = try await download.connect { next in
                        await MainActor.run { phase = next }
                    }
                    do {
                        try Task.checkCancellation()
                        try credentials.remember(session)
                        if forSubscriptions && credentials.access != .steam { credentials.select(.steam) }
                    } catch {
                        try? session.remove(in: .current)
                        throw error
                    }
                }
                guard let library else { dismiss(); return }
                guard let session = credentials.activeSteamSession else { throw WorkshopDownloadError.signIn }
                if installAssets || (offerAssets && includeAssets) {
                    installingAssets = true
                    let url = try await download.installSceneAssets(session: session) { next in
                        await MainActor.run { phase = next }
                    }
                    library.settings.sceneAssetsDirectoryPath = url.path
                    library.refreshSceneRuntimeAvailability()
                    installingAssets = false
                    try Task.checkCancellation()
                }
                guard let transfer else { dismiss(); return }
                let item = transfer.item
                let revision = credentials.keyRevision
                phase = .connecting
                let current = try await SteamWorkshopAPIClient().publicLookup(id: item.id)
                guard current.id == item.id, current.isVisible(showsMatureContent: library.settings.showsMatureContent)
                else { throw SteamWorkshopAPIError.itemUnavailable }
                try Task.checkCancellation()
                try await download.download(current, session: session,
                                            showsMatureContent: library.settings.showsMatureContent) { next in
                    await MainActor.run { phase = next }
                }
                await library.workshopAcquisition.refreshAfterInstall(transfer, library: library, revision: revision)
                dismiss()
            } catch {
                if Task.isCancelled { dismiss() }
                else {
                    if error as? WorkshopDownloadError == .signIn, let session = credentials.activeSteamSession {
                        credentials.expire(session)
                    }
                    failure = error.localizedDescription
                }
            }
        }
    }
}
