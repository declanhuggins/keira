import SwiftUI

struct WallpaperPlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let project: WallpaperProject

    @State private var controlsVisible = true
    @State private var isMuted = false
    @State private var showsDepth = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            surface
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(.snappy) { controlsVisible.toggle() }
                }

            if project.kind == .video {
                MobileLockScreenClockOverlay()
                    .allowsHitTesting(false)
            }

            if controlsVisible {
                controls
                    .transition(.opacity)
            } else {
                persistentCloseControl
                    .transition(.opacity)
            }
        }
        .statusBarHidden(!controlsVisible)
        .persistentSystemOverlays(controlsVisible ? .automatic : .hidden)
        .onAppear { model.lastPreviewedProjectID = project.id }
    }

    @ViewBuilder
    private var surface: some View {
        switch project.kind {
        case .image:
            if showsDepth, let url = project.entryURL ?? project.previewURL {
                DepthEffectView(
                    imageURL: url,
                    showsClock: true,
                    motionEnabled: model.settings.motionEffectsEnabled
                )
            } else {
                ProjectArtwork(project: project).ignoresSafeArea()
            }
        case .video:
            if let url = project.entryURL {
                LoopingVideoView(url: url, isMuted: isMuted)
            } else {
                ProjectArtwork(project: project)
            }
        case .web:
            #if KEIRA_ENABLE_DOWNLOADED_WEB_RUNTIME
                if let url = project.entryURL {
                    SecureLocalWebView(entryURL: url, projectRoot: project.directoryURL)
                } else {
                    ProjectArtwork(project: project)
                }
            #else
                if let url = project.previewURL {
                    if showsDepth {
                        DepthEffectView(
                            imageURL: url,
                            showsClock: true,
                            motionEnabled: model.settings.motionEffectsEnabled
                        )
                    } else {
                        ProjectArtwork(project: project)
                    }
                } else {
                    ContentUnavailableView(
                        "Preview unavailable",
                        systemImage: "globe.badge.chevron.backward",
                        description: Text("The App Store build does not execute downloaded Workshop HTML or JavaScript.")
                    )
                    .foregroundStyle(.white)
                }
            #endif
        case .scene:
            if showsDepth, let url = project.previewURL {
                DepthEffectView(
                    imageURL: url,
                    showsClock: true,
                    motionEnabled: model.settings.motionEffectsEnabled
                )
            } else {
                ProjectArtwork(project: project)
            }
        case .application, .unknown:
            ContentUnavailableView(
                "Playback unavailable",
                systemImage: "nosign.app",
                description: Text("Keira never executes application wallpapers on iPhone.")
            )
            .foregroundStyle(.white)
        }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            topControls

            Spacer()

            if showsBottomControls {
                bottomControls
            }
        }
        .safeAreaPadding(.horizontal, 16)
        .safeAreaPadding(.vertical, 10)
    }

    /// Full-screen playback can hide its secondary controls, but never its
    /// escape route. Depth previews install a full-surface drag gesture, so a
    /// permanently mounted close button is more reliable than expecting a tap
    /// or edge gesture to reveal the toolbar again.
    private var persistentCloseControl: some View {
        VStack {
            HStack {
                playerIconButton(title: "Close preview", systemImage: "xmark") {
                    dismiss()
                }
                Spacer()
            }
            Spacer()
        }
        .safeAreaPadding(.horizontal, 16)
        .safeAreaPadding(.vertical, 10)
    }

    private var topControls: some View {
        Group {
            if #available(iOS 26, *) {
                GlassEffectContainer(spacing: 16) { topControlsContent }
            } else {
                topControlsContent
            }
        }
    }

    private var topControlsContent: some View {
        HStack(spacing: 10) {
            playerIconButton(title: "Close", systemImage: "xmark") {
                dismiss()
            }

            VStack(spacing: 1) {
                Text(project.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(playbackSubtitle)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(.ultraThinMaterial, in: Capsule())
            .accessibilityElement(children: .combine)

            playerIconButton(title: "Save wallpaper", systemImage: "square.and.arrow.down") {
                model.pendingSheetAfterPlayerDismissal = .export(project.id)
                dismiss()
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var bottomControls: some View {
        Group {
            if #available(iOS 26, *) {
                GlassEffectContainer(spacing: 10) { bottomControlsContent }
            } else {
                bottomControlsContent
            }
        }
    }

    private var bottomControlsContent: some View {
        HStack(spacing: 10) {
            if project.kind == .video {
                playerControlButton(
                    title: isMuted ? "Unmute" : "Mute",
                    systemImage: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
                ) {
                    isMuted.toggle()
                }
            } else {
                playerControlButton(
                    title: showsDepth ? "Mobile Depth On" : "Mobile Depth Off",
                    systemImage: showsDepth ? "cube.transparent" : "rectangle"
                ) {
                    withAnimation(.smooth) { showsDepth.toggle() }
                }
            }

            playerControlButton(
                title: model.isFavorite(project) ? "Favorited" : "Favorite",
                systemImage: model.isFavorite(project) ? "heart.fill" : "heart",
                tint: model.isFavorite(project) ? KeiraTheme.hearthCopper.opacity(0.28) : nil
            ) {
                model.toggleFavorite(project)
            }

            if let workshopID = project.workshopID {
                Menu {
                    Link("View or report on Steam", destination: workshopID.workshopURL)
                    Button("Hide Workshop Item", systemImage: "eye.slash", role: .destructive) {
                        model.hideWallpaper(id: project.id)
                    }
                } label: {
                    playerControlLabel(title: "Workshop", systemImage: "ellipsis.circle")
                        .keiraGlass(cornerRadius: 17, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Workshop actions")
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func playerIconButton(
        title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .frame(width: 48, height: 48)
                .keiraGlass(cornerRadius: 17, interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func playerControlButton(
        title: String,
        systemImage: String,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            playerControlLabel(title: title, systemImage: systemImage)
                .keiraGlass(cornerRadius: 17, tint: tint, interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func playerControlLabel(title: String, systemImage: String) -> some View {
        ViewThatFits(in: .horizontal) {
            Label(title, systemImage: systemImage)
            Image(systemName: systemImage)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.white)
        .lineLimit(1)
        .padding(.horizontal, 13)
        .frame(maxWidth: .infinity, minHeight: 48)
    }

    private var playbackSubtitle: String {
        switch project.kind {
        case .image, .scene:
            showsDepth ? "Lock Screen depth preview" : "Lock Screen preview"
        case .web:
            #if KEIRA_ENABLE_DOWNLOADED_WEB_RUNTIME
                project.kind.title
            #else
                showsDepth ? "Lock Screen depth preview" : "Lock Screen preview"
            #endif
        default:
            "Lock Screen preview"
        }
    }

    private var showsBottomControls: Bool {
        switch project.kind {
        case .video, .image, .scene:
            true
        case .web:
            #if KEIRA_ENABLE_DOWNLOADED_WEB_RUNTIME
                false
            #else
                true
            #endif
        case .application, .unknown:
            false
        }
    }
}
