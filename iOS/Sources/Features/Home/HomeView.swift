import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var discoverStore = DiscoverStore()
    @ScaledMetric(relativeTo: .body) private var compactTileLength = KEIRATheme.compactTileLength

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: KEIRATheme.sectionSpacing) {
                header
                if let recentPreview = model.lastPreviewedProject {
                    continuePreview(recentPreview)
                } else {
                    welcome
                }
                if !model.filteredProjects.isEmpty {
                    recentSection
                }
                if !featuredItems.isEmpty {
                    featuredSection
                }
                hostSection
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, KEIRATheme.pageInset)
            .padding(.bottom, 140)
        }
        .background(AuroraBackdrop())
        .toolbar(.hidden, for: .navigationBar)
        .task { await discoverStore.loadIfNeeded() }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center) {
                wordmark
                Spacer(minLength: 12)
                Button("Discover Wallpapers", systemImage: "sparkle.magnifyingglass") {
                    model.selectedTab = .discover
                }
                .labelStyle(.iconOnly)
                .font(.title2.weight(.semibold))
                .frame(width: 48, height: 48)
                .keiraGlass(
                    cornerRadius: 17,
                    tint: KEIRATheme.motionViolet.opacity(0.28),
                    interactive: true
                )
            }
            VStack(alignment: .leading, spacing: 12) {
                wordmark
                Button("Discover Wallpapers", systemImage: "sparkle.magnifyingglass") {
                    model.selectedTab = .discover
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.top, 10)
    }

    private var wordmark: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Keira")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .tracking(-1.1)
            Text("Your wallpapers, everywhere.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func continuePreview(_ project: WallpaperProject) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            KEIRASectionHeader(
                title: "Continue preview",
                subtitle: "Last opened in Keira"
            )
            Button {
                model.play(project)
            } label: {
                KEIRAMediaTile(
                    title: project.title,
                    prominence: .hero
                ) {
                    ProjectArtwork(project: project)
                }
            }
            .buttonStyle(KEIRATileButtonStyle())
            .accessibilityHint("Reopens the full-screen wallpaper preview")
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image(systemName: "sparkles.rectangle.stack.fill")
                .font(.system(size: 46))
                .foregroundStyle(KEIRATheme.auroraCyan, KEIRATheme.motionViolet)
            Text("Your next world is one tap away")
                .font(.largeTitle.bold())
            Text("Browse Wallpaper Engine community artwork, then let your paired desktop render a full-quality iPhone wallpaper with the complete Keira engine.")
                .foregroundStyle(.secondary)
                .font(.body)
            Button {
                model.selectedTab = .discover
            } label: {
                Label("Explore Discover", systemImage: "arrow.forward")
            }
            .buttonStyle(GlassPrimaryButtonStyle())
            Text("Desktop rendering runs independently and never changes the wallpaper playing on your Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(22)
        .keiraContentSurface(
            cornerRadius: KEIRATheme.panelCornerRadius,
            tint: KEIRATheme.motionViolet.opacity(0.08)
        )
    }

    private var featuredSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            KEIRASectionHeader(
                title: "Trending now",
                subtitle: "From the Wallpaper Engine Workshop",
                actionTitle: "See All",
                action: { model.selectedTab = .discover }
            )
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(featuredItems.prefix(8)) { metadata in
                        ZStack(alignment: .topLeading) {
                            NavigationLink {
                                DiscoverDetailView(metadata: metadata)
                            } label: {
                                KEIRAMediaTile(
                                    title: metadata.title
                                ) {
                                    WorkshopArtwork(metadata: metadata)
                                }
                                .frame(width: compactTileLength)
                            }
                            .buttonStyle(KEIRATileButtonStyle())
                            WorkshopGetButton(metadata: metadata, presentation: .card)
                                .padding(8)
                        }
                        .frame(width: compactTileLength)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            KEIRASectionHeader(
                title: "Recent wallpapers",
                subtitle: "Ready on this iPhone",
                actionTitle: "See All",
                action: { model.selectedTab = .library }
            )
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(model.filteredProjects.prefix(8)) { project in
                        Button {
                            model.play(project)
                        } label: {
                            KEIRAMediaTile(
                                title: project.title,
                                trailingBadge: model.isFavorite(project)
                                    ? .init(
                                        title: "Favorite",
                                        systemImage: "heart.fill",
                                        tint: KEIRATheme.hearthCopper
                                    )
                                    : nil
                            ) {
                                ProjectArtwork(project: project)
                            }
                            .frame(width: compactTileLength)
                        }
                        .buttonStyle(KEIRATileButtonStyle())
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private var hostSection: some View {
        HStack(spacing: 14) {
            Image(systemName: "macbook.and.iphone")
                .font(.title2)
                .foregroundStyle(KEIRATheme.auroraCyan)
                .frame(width: 46, height: 46)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(model.pairedHost?.displayName ?? "Desktop Sync")
                    .font(.headline)
                Text(model.pairedHost == nil
                    ? "Pair to browse and import desktop-rendered wallpapers"
                    : "\(model.remoteWallpapers.count) wallpapers available to import")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(model.pairedHost == nil ? "Pair" : "Refresh") {
                if model.pairedHost == nil {
                    model.presentedSheet = .pairHost
                } else {
                    Task { await model.refreshHost() }
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(16)
        .keiraContentSurface()
    }

    private var featuredItems: [SteamWorkshopMetadata] {
        discoverStore.items.filter { metadata in
            !model.hiddenIDs.contains(metadata.id.rawValue)
                && (model.settings.allowsMatureContent || metadata.contentRating == .everyone)
        }
    }
}
