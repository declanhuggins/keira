import AppIntents
import SwiftUI
import UIKit

enum WallpaperExportFormat: String, CaseIterable, Identifiable, Sendable {
    case still
    case depthHEIC
    case livePhoto
    case motionVideo

    var id: String { rawValue }

    var title: String {
        switch self {
        case .still: "Still"
        case .depthHEIC: "Depth"
        case .livePhoto: "Live Photo"
        case .motionVideo: "Video"
        }
    }

    var subtitle: String {
        switch self {
        case .still: "A full-resolution image for either screen"
        case .depthHEIC: "An experimental HEIC with a subject depth map"
        case .livePhoto: "A three-second paired photo for the Lock Screen"
        case .motionVideo: "The original loop, saved to Photos"
        }
    }

    var systemImage: String {
        switch self {
        case .still: "photo"
        case .depthHEIC: "person.crop.rectangle.stack"
        case .livePhoto: "livephoto"
        case .motionVideo: "film.stack"
        }
    }
}

private struct WallpaperExportReceipt: Sendable {
    let format: WallpaperExportFormat
    let shareURLs: [URL]
}

private enum WallpaperExportSheet: String, Identifiable {
    case share
    case systemWallpaperGuide
    case shortcutSetup

    var id: String { rawValue }
}

private enum DesktopCropSourceState: Equatable {
    case idle
    case loading
    case available
    case unavailable(String)
}

struct WallpaperExportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @AppStorage(WallpaperShortcutConfiguration.configuredDefaultsKey)
    private var isWallpaperShortcutConfigured = false
    let project: WallpaperProject

    @State private var selectedFormat: WallpaperExportFormat
    @State private var crop = WallpaperCrop.default
    @State private var receipt: WallpaperExportReceipt?
    @State private var isExporting = false
    @State private var errorMessage: String?
    @State private var shareURLs: [URL] = []
    @State private var presentedSheet: WallpaperExportSheet?
    @State private var photoAuthorization = WallpaperPhotoLibrary.authorization
    @State private var isRequestingPhotoAccess = false
    @State private var desktopCropSourceData: Data?
    @State private var desktopCropSourceState = DesktopCropSourceState.idle

    init(project: WallpaperProject) {
        self.project = project
        _selectedFormat = State(initialValue: project.kind == .video ? .livePhoto : .still)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                exportPreview
                if supportsCrop {
                    desktopCropSourceCard
                    cropControls
                }
                formatPicker
                compatibilityNote

                if let receipt {
                    completedCard(receipt)
                } else {
                    exportButton
                }

                systemWallpaperGuide
            }
            .padding(18)
            .padding(.bottom, 32)
        }
        .background(AuroraBackdrop(intensity: 0.42))
        .navigationTitle("Export Wallpaper")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { dismiss() }
            }
        }
        .alert("Export failed", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "Unknown error")
        }
        .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case .share:
                ActivityShareSheet(items: shareURLs)
                    .presentationDetents([.medium, .large])
            case .systemWallpaperGuide:
                SystemWallpaperHandoffView(
                    format: receipt?.format ?? selectedFormat,
                    resourceURLs: receipt?.shareURLs ?? shareURLs
                )
            case .shortcutSetup:
                WallpaperShortcutSetupView()
            }
        }
        .onChange(of: selectedFormat) { _, _ in
            receipt = nil
            Haptics.selection(enabled: model.settings.hapticsEnabled)
        }
        .onChange(of: crop) { _, _ in
            receipt = nil
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { photoAuthorization = WallpaperPhotoLibrary.authorization }
        }
        .task(id: desktopCropSourceTaskID) {
            await loadDesktopCropSource()
        }
    }

    private var exportPreview: some View {
        GeometryReader { proxy in
            Group {
                if supportsCrop {
                    WallpaperCropPreview(
                        project: project,
                        sourceData: desktopCropSourceData,
                        crop: $crop
                    )
                } else {
                    ProjectArtwork(project: project)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 30))
            .overlay(alignment: .topLeading) {
                Label(supportsCrop ? crop.mode.title : "Original", systemImage: "crop")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(14)
            }
            .overlay(alignment: .bottom) {
                Text(previewInstruction)
                    .font(.caption.weight(.medium))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.66), in: Capsule())
                    .padding(14)
            }
        }
        .aspectRatio(9.0 / 19.5, contentMode: .fit)
    }

    @ViewBuilder
    private var desktopCropSourceCard: some View {
        if isDesktopImportedProject {
            HStack(alignment: .top, spacing: 12) {
                switch desktopCropSourceState {
                case .idle, .loading:
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Rendering the full desktop scene…")
                            .font(.subheadline.weight(.semibold))
                        Text("Keira is recovering pixels outside the imported phone frame.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                case .available:
                    Image(systemName: "display.and.arrow.down")
                        .foregroundStyle(KEIRATheme.auroraCyan)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Full desktop scene")
                            .font(.subheadline.weight(.semibold))
                        Text("This live crop uses a fresh full-resolution frame from your Mac, including areas outside the original phone export.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                case .unavailable(let message):
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(KEIRATheme.pathGold)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Using the limited phone frame")
                            .font(.subheadline.weight(.semibold))
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Retry") { Task { await loadDesktopCropSource(force: true) } }
                            .font(.caption.weight(.semibold))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .keiraGlass(cornerRadius: 18)
        }
    }

    private var isDesktopImportedProject: Bool {
        project.workshopID != nil && FileManager.default.fileExists(
            atPath: project.directoryURL.appendingPathComponent(".keira-ios-sync.json").path
        )
    }

    private var desktopCropSourceTaskID: String {
        "\(project.id):\(model.pairedHost?.baseURL.absoluteString ?? "unpaired")"
    }

    @MainActor
    private func loadDesktopCropSource(force: Bool = false) async {
        guard isDesktopImportedProject else { return }
        if !force, desktopCropSourceState == .available { return }
        guard model.pairedHost != nil else {
            desktopCropSourceState = .unavailable(
                "Reconnect to the Keira desktop that supplied this wallpaper to recover the full scene."
            )
            return
        }
        desktopCropSourceState = .loading
        do {
            let data = try await model.desktopCropPreview(for: project)
            guard await SafeImageLoader.image(data: data, maximumPixelSize: 256) != nil else {
                throw CompanionClientError.invalidResponse
            }
            desktopCropSourceData = data
            crop = .default
            desktopCropSourceState = .available
        } catch {
            desktopCropSourceData = nil
            desktopCropSourceState = .unavailable(
                "The Mac could not provide the full scene: \(error.localizedDescription)"
            )
        }
    }

    private var cropControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("CROP")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                Spacer()
                if crop != .default {
                    Button("Reset", systemImage: "arrow.counterclockwise") {
                        crop = .default
                        Haptics.selection(enabled: model.settings.hapticsEnabled)
                    }
                    .font(.caption.weight(.semibold))
                }
            }

            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(WallpaperCropMode.allCases) { mode in
                        Button(mode.title) {
                            crop.mode = mode
                            Haptics.selection(enabled: model.settings.hapticsEnabled)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .tint(crop.mode == mode ? KEIRATheme.motionViolet : .secondary)
                        .accessibilityAddTraits(crop.mode == mode ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden)

            if crop.mode == .free {
                HStack {
                    Label("Drag to position", systemImage: "hand.draw")
                    Spacer()
                    Label("\(Int((crop.zoom * 100).rounded()))%", systemImage: "magnifyingglass")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Slider(value: $crop.zoom, in: 1 ... 4)
                    .accessibilityLabel("Crop zoom")
            } else {
                Text(cropModeDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .keiraGlass(cornerRadius: 22)
    }

    private var supportsCrop: Bool { selectedFormat != .motionVideo }

    private var previewInstruction: String {
        if !supportsCrop { return "The original video is exported without cropping" }
        if crop.mode == .free { return "Drag and pinch to frame the export" }
        return "Live export preview"
    }

    private var cropModeDescription: String {
        switch crop.mode {
        case .fill: "Fills the phone canvas and crops overflow from the center."
        case .fit: "Shows the whole wallpaper with black space when needed."
        case .stretch: "Stretches the wallpaper to the phone canvas."
        case .center: "Fits the wallpaper to the canvas width and centers it."
        case .free: ""
        }
    }

    private var formatPicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("FORMAT")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)

            ForEach(availableFormats) { format in
                Button {
                    selectedFormat = format
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: format.systemImage)
                            .font(.title3)
                            .frame(width: 36, height: 36)
                            .foregroundStyle(format == selectedFormat ? KEIRATheme.auroraCyan : .secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(format.title).font(.headline)
                            Text(format.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer()
                        Image(systemName: format == selectedFormat ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(format == selectedFormat ? KEIRATheme.motionViolet : .secondary)
                    }
                    .padding(15)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keiraGlass(
                    cornerRadius: 21,
                    tint: format == selectedFormat ? KEIRATheme.motionViolet.opacity(0.15) : nil,
                    interactive: true
                )
            }
        }
    }

    private var compatibilityNote: some View {
        Label {
            Text(compatibilityMessage)
        } icon: {
            Image(systemName: selectedFormat == .depthHEIC ? "wand.and.stars" : "iphone.gen3")
        }
        .font(.subheadline)
        .padding(16)
        .keiraGlass(cornerRadius: 20, tint: KEIRATheme.pathGold.opacity(0.12))
    }

    private var exportButton: some View {
        VStack(spacing: 10) {
            setWithShortcutsButton(primary: true)
            Text("Uses Apple Shortcuts and does not require Photos access.")
                .font(.caption)
                .foregroundStyle(.secondary)

            photosAccessCard

            Button {
                Task { await exportToPhotos() }
            } label: {
                HStack {
                    if isExporting {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "square.and.arrow.down.fill")
                    }
                    Text(isExporting ? "Preparing…" : saveButtonTitle)
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
            .disabled(isExporting)

            Button {
                Task { await prepareForSharing() }
            } label: {
                Label("Share or Save to Files", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isExporting)
            if selectedFormat == .livePhoto {
                Text("Files receives the paired JPEG and MOV resources. Save to Photos to register them as one Live Photo.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var photosAccessCard: some View {
        HStack(alignment: .top, spacing: 13) {
            Image(systemName: photoAuthorization == .allowed
                ? "checkmark.circle.fill"
                : photoAuthorization == .blocked ? "exclamationmark.triangle.fill" : "photo.badge.plus")
                .font(.title3)
                .foregroundStyle(photoAuthorization == .allowed
                    ? KEIRATheme.auroraCyan
                    : photoAuthorization == .blocked ? KEIRATheme.hearthCopper : KEIRATheme.pathGold)
            VStack(alignment: .leading, spacing: 6) {
                Text(photoAccessTitle).font(.headline)
                Text(photoAccessMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if photoAuthorization == .needsPermission {
                    Button {
                        Task { await requestPhotoAccess() }
                    } label: {
                        if isRequestingPhotoAccess {
                            HStack { ProgressView(); Text("Requesting…") }
                        } else {
                            Label("Allow Photos Access", systemImage: "photo.badge.plus")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isRequestingPhotoAccess)
                } else if photoAuthorization == .blocked {
                    Button("Open Keira Settings", systemImage: "gear") {
                        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                        UIApplication.shared.open(url)
                    }
                    .buttonStyle(.bordered)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .keiraContentSurface(tint: photoAuthorization == .blocked
            ? KEIRATheme.hearthCopper.opacity(0.08)
            : KEIRATheme.auroraCyan.opacity(0.06))
    }

    private var photoAccessTitle: String {
        switch photoAuthorization {
        case .needsPermission: "Photos access needed"
        case .allowed: "Ready to save to Photos"
        case .blocked: "Photos access is off"
        }
    }

    private var photoAccessMessage: String {
        switch photoAuthorization {
        case .needsPermission: "Keira only needs permission to add finished wallpapers to your library. It does not read your photos."
        case .allowed: "Keira can add the finished wallpaper directly to your camera roll."
        case .blocked: "Open Settings, choose Photos, then allow Keira to add photos. Return here and try again."
        }
    }

    private var saveButtonTitle: String {
        photoAuthorization == .needsPermission ? "Allow & Save to Photos" : "Save to Photos"
    }

    @MainActor
    private func requestPhotoAccess() async {
        guard !isRequestingPhotoAccess else { return }
        isRequestingPhotoAccess = true
        defer { isRequestingPhotoAccess = false }
        do {
            photoAuthorization = try await WallpaperPhotoLibrary.requestAccess()
        } catch {
            photoAuthorization = WallpaperPhotoLibrary.authorization
            errorMessage = error.localizedDescription
        }
    }

    private func completedCard(_ receipt: WallpaperExportReceipt) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Saved to Photos", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(KEIRATheme.auroraCyan)
            Text("Choose this \(receipt.format.title.lowercased()) in Apple’s wallpaper editor, or use Keira’s Shortcuts action to pass a rendered image to Apple’s wallpaper action.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            completedActions(receipt)
        }
        .padding(17)
        .keiraGlass(cornerRadius: 24, tint: KEIRATheme.auroraCyan.opacity(0.12))
    }

    private func completedActions(_ receipt: WallpaperExportReceipt) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                shareExportButton(receipt)
                setWithShortcutsButton(primary: false)
                setupStepsButton
                privateWallpaperSettingsButton
            }
            VStack(spacing: 10) {
                shareExportButton(receipt)
                setWithShortcutsButton(primary: false)
                setupStepsButton
                privateWallpaperSettingsButton
            }
        }
    }

    private func shareExportButton(_ receipt: WallpaperExportReceipt) -> some View {
        Button {
            shareURLs = receipt.shareURLs
            presentedSheet = .share
        } label: {
            Label("Share Export", systemImage: "square.and.arrow.up")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(GlassPrimaryButtonStyle())
        .disabled(receipt.shareURLs.isEmpty)
    }

    @ViewBuilder
    private func setWithShortcutsButton(primary: Bool) -> some View {
        Button {
            Task { await prepareForShortcut() }
        } label: {
            Label("Set with Shortcuts", systemImage: "shortcuts")
                .frame(maxWidth: .infinity)
        }
        .modifier(ShortcutButtonStyle(primary: primary))
        .disabled(isExporting || !hasShortcutArtwork)
    }

    private var hasShortcutArtwork: Bool {
        desktopCropSourceData != nil || project.preferredStillURL != nil
    }

    private var setupStepsButton: some View {
        Button {
            presentedSheet = .systemWallpaperGuide
        } label: {
            Label("Setup Steps", systemImage: "list.number")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder
    private var privateWallpaperSettingsButton: some View {
        #if KEIRA_ENABLE_PRIVATE_WALLPAPER_HANDOFF
            Button("Open Wallpaper Settings", systemImage: "gearshape.fill") {
                Task {
                    _ = await PrivateWallpaperHandoff.openWallpaperSettings(
                        enabled: model.settings.experimentalPrivateHandoff
                    )
                }
            }
            .buttonStyle(.bordered)
            .disabled(!model.settings.experimentalPrivateHandoff)
        #endif
    }

    private var systemWallpaperGuide: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("System wallpaper setup", systemImage: "lock.display")
                .font(.headline)
            Text("Keira prepares the wallpaper and saves it to Photos. iOS requires you to confirm the crop, clock treatment, Lock Screen, and Home Screen in Apple’s editor.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Show Setup Steps", systemImage: "list.number") {
                presentedSheet = .systemWallpaperGuide
            }
            .buttonStyle(.bordered)
        }
        .padding(17)
        .keiraGlass(cornerRadius: 24)
    }

    private var availableFormats: [WallpaperExportFormat] {
        switch project.kind {
        case .video:
            return [.livePhoto, .motionVideo] + (project.previewURL == nil ? [] : [.still, .depthHEIC])
        case .image, .scene, .web:
            return project.preferredStillURL == nil ? [] : [.depthHEIC, .still]
        case .application, .unknown:
            return project.preferredStillURL == nil ? [] : [.still]
        }
    }

    private var compatibilityMessage: String {
        switch selectedFormat {
        case .depthHEIC:
            "Keira segments the foreground and embeds an auxiliary disparity map. The iOS wallpaper editor may use its own subject analysis and makes the final Depth Effect decision."
        case .livePhoto:
            "Keira bakes this crop into a paired still and three-second motion clip. Lock Screen motion still depends on the device and system settings."
        case .motionVideo:
            "iOS does not accept a plain video as a system wallpaper. Keep it in Photos or convert it to a Live Photo here."
        case .still:
            "Keira bakes this crop into the still. Apple's editor can refine it and chooses any supported system effects."
        }
    }

    @MainActor
    private func exportToPhotos() async {
        guard !isExporting else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            photoAuthorization = try await WallpaperPhotoLibrary.requestAccess()
            let prepared = try await WallpaperExportCoordinator.prepare(
                project: project,
                format: selectedFormat,
                crop: crop,
                cropSourceData: desktopCropSourceData
            )
            _ = try await WallpaperExportCoordinator.saveToPhotos(prepared)
            receipt = WallpaperExportReceipt(
                format: prepared.format,
                shareURLs: prepared.shareURLs
            )
            // Move directly into the honest system handoff after Photos has
            // accepted the asset. Apple does not expose an API that can
            // preselect this asset inside its wallpaper editor.
            presentedSheet = .systemWallpaperGuide
            Haptics.success(enabled: model.settings.hapticsEnabled)
        } catch {
            photoAuthorization = WallpaperPhotoLibrary.authorization
            errorMessage = error.localizedDescription
            Haptics.error(enabled: model.settings.hapticsEnabled)
        }
    }

    @MainActor
    private func prepareForSharing() async {
        guard !isExporting else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            let prepared = try await WallpaperExportCoordinator.prepare(
                project: project,
                format: selectedFormat,
                crop: crop,
                cropSourceData: desktopCropSourceData
            )
            shareURLs = prepared.shareURLs
            presentedSheet = .share
        } catch {
            errorMessage = error.localizedDescription
            Haptics.error(enabled: model.settings.hapticsEnabled)
        }
    }

    @MainActor
    private func prepareForShortcut() async {
        guard !isExporting else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            let data = try await WallpaperExportCoordinator.renderedShortcutJPEG(
                project: project,
                crop: crop,
                cropSourceData: desktopCropSourceData
            )
            try await WallpaperShortcutHandoff.shared.store(data)
            if isWallpaperShortcutConfigured {
                openURL(WallpaperShortcutConfiguration.runURL)
            } else {
                presentedSheet = .shortcutSetup
            }
            Haptics.success(enabled: model.settings.hapticsEnabled)
        } catch {
            errorMessage = error.localizedDescription
            Haptics.error(enabled: model.settings.hapticsEnabled)
        }
    }
}

private struct ShortcutButtonStyle: ViewModifier {
    let primary: Bool

    func body(content: Content) -> some View {
        if primary {
            content.buttonStyle(GlassPrimaryButtonStyle())
        } else {
            content.buttonStyle(.bordered)
        }
    }
}
