import SwiftUI

struct DiscoverView: View {
    @Environment(AppModel.self) private var model
    @Environment(DiscoverStore.self) private var store
    @State private var searchInput = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var presentedFilterSheet: WallpaperFilterSheetDestination?
    @ScaledMetric(relativeTo: .body) private var minimumTileLength: CGFloat = 150

    private var columns: [GridItem] {
        [GridItem(
            .adaptive(minimum: minimumTileLength, maximum: 1_024),
            spacing: KEIRATheme.gridSpacing
        )]
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                introduction
                refinementBar
                results
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, KEIRATheme.pageInset)
            .padding(.bottom, 140)
        }
        .background(AuroraBackdrop(intensity: 0.5))
        .navigationTitle("Discover")
        .searchable(text: $searchInput, prompt: "Search Wallpaper Engine")
        .onSubmit(of: .search) {
            searchTask?.cancel()
            Task { await store.updateSearch(searchInput) }
        }
        .onChange(of: searchInput) { _, value in
            searchTask?.cancel()
            searchTask = Task {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                await store.updateSearch(value)
            }
        }
        .task {
            if searchInput.isEmpty { searchInput = store.searchText }
            await store.loadIfNeeded()
        }
        .onChange(of: model.settings.allowsMatureContent) { _, allowsMatureContent in
            guard !allowsMatureContent else { return }
            var safeFilters = store.filters
            safeFilters.includedRatings.subtract([.questionable, .mature])
            safeFilters.excludedRatings.subtract([.questionable, .mature])
            Task { await store.updateFilters(safeFilters) }
        }
        .refreshable { await store.reload() }
        .sheet(item: $presentedFilterSheet) { _ in
            WallpaperFiltersSheet(
                scope: .discover,
                filters: store.filters,
                allowsMatureContent: model.settings.allowsMatureContent
            ) { filters in
                Task { await store.updateFilters(filters) }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Workshop ID", systemImage: "number") {
                    model.presentedSheet = .acquire
                }
            }
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(KEIRATheme.auroraCyan, KEIRATheme.motionViolet)
                Text("Wallpaper Engine community")
                    .font(.title2.bold())
            }
            Text("Browse public Workshop artwork without an account or paired computer. Tap Get to install a still preview instantly; Desktop Sync is an optional path for complete projects.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 8)
    }

    private var refinementBar: some View {
        ViewThatFits(in: .horizontal) {
            KEIRAGlassControlGroup {
                HStack(spacing: 10) {
                    sortMenu
                    filterButton
                }
            }
            KEIRAGlassControlGroup {
                VStack(spacing: 10) {
                    sortMenu
                    filterButton
                }
            }
        }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(SteamWorkshopBrowseSort.allCases, id: \.self) { sort in
                Button {
                    Task { await store.selectSort(sort) }
                    Haptics.selection(enabled: model.settings.hapticsEnabled)
                } label: {
                    if store.selectedSort == sort {
                        Label(sort.title, systemImage: "checkmark")
                    } else {
                        Label(sort.title, systemImage: sort.systemImage)
                    }
                }
            }
        } label: {
            KEIRAFilterControlLabel(
                eyebrow: "Sort",
                title: store.selectedSort.title,
                systemImage: store.selectedSort.systemImage
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sort Workshop wallpapers")
        .accessibilityValue(store.selectedSort.title)
    }

    private var filterButton: some View {
        Button {
            presentedFilterSheet = .filters
        } label: {
            KEIRAFilterControlLabel(
                eyebrow: "Refine",
                title: store.filters.activeCount == 0
                    ? "All filters"
                    : "\(store.filters.activeCount) active",
                systemImage: "line.3.horizontal.decrease"
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Filter Workshop wallpapers")
        .accessibilityValue(store.filters.activeCount == 0 ? "No active filters" : "\(store.filters.activeCount) active")
    }

    @ViewBuilder
    private var results: some View {
        if store.isLoading {
            LazyVGrid(columns: columns, spacing: KEIRATheme.gridSpacing) {
                ForEach(0 ..< 6, id: \.self) { _ in
                    ZStack(alignment: .topLeading) {
                        ArtworkPlaceholder(kind: .unknown)
                            .aspectRatio(1, contentMode: .fit)
                            .clipShape(RoundedRectangle(
                                cornerRadius: KEIRATheme.cardCornerRadius,
                                style: .continuous
                            ))

                        Circle()
                            .frame(width: 40, height: 40)
                            .frame(width: 48, height: 48)
                            .padding(8)
                    }
                    .foregroundStyle(.secondary.opacity(0.25))
                    .redacted(reason: .placeholder)
                    .accessibilityHidden(true)
                }
            }
        } else if let error = store.errorMessage, store.items.isEmpty {
            ContentUnavailableView {
                Label("Discover is unavailable", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { Task { await store.reload() } }
                    .buttonStyle(GlassPrimaryButtonStyle())
            }
            .frame(minHeight: 360)
        } else if visibleItems.isEmpty {
            ContentUnavailableView(
                store.searchText.isEmpty ? "No visible wallpapers" : "No matching wallpapers",
                systemImage: "magnifyingglass",
                description: Text(model.settings.allowsMatureContent
                    ? "Try another search or sort order."
                    : "Try another search, or review the mature-content option in Settings.")
            )
            .frame(minHeight: 340)
            if store.hasMore { loadMoreButton }
        } else {
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(visibleItems) { metadata in
                    DiscoverWallpaperCard(metadata: metadata)
                }
            }
            if store.hasMore { loadMoreButton }
            if let error = store.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var visibleItems: [SteamWorkshopMetadata] {
        store.items.filter { metadata in
            !model.hiddenIDs.contains(metadata.id.rawValue)
                && (model.settings.allowsMatureContent || metadata.contentRating == .everyone)
                && store.filters.matches(metadata)
        }
    }

    private var loadMoreButton: some View {
        Button {
            Task { await store.loadMore() }
        } label: {
            if store.isLoadingMore {
                HStack { ProgressView(); Text("Loading more…") }
                    .frame(maxWidth: .infinity)
            } else {
                Label("Load More", systemImage: "arrow.down.circle")
                    .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.bordered)
        .disabled(store.isLoadingMore)
    }
}

private struct DiscoverWallpaperCard: View {
    let metadata: SteamWorkshopMetadata

    var body: some View {
        ZStack(alignment: .topLeading) {
            NavigationLink {
                DiscoverDetailView(metadata: metadata)
            } label: {
                KEIRAMediaTile(
                    title: metadata.title,
                    trailingBadge: metadata.contentRating == .everyone
                        ? nil
                        : .init(
                            title: metadata.contentRating.rawValue.capitalized,
                            systemImage: "exclamationmark.triangle.fill",
                            tint: KEIRATheme.pathGold
                        )
                ) {
                    WorkshopArtwork(metadata: metadata)
                }
            }
            .buttonStyle(KEIRATileButtonStyle())

            WorkshopGetButton(metadata: metadata, presentation: .card)
                .padding(8)
        }
        .accessibilityElement(children: .contain)
    }
}

struct DiscoverDetailView: View {
    @Environment(AppModel.self) private var model
    let metadata: SteamWorkshopMetadata

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                KEIRADetailHero(
                    title: metadata.title,
                    metadata: [
                        (metadata.keiraInferredKind.title, metadata.keiraInferredKind.keiraSystemImage),
                        (metadata.contentRating.rawValue.capitalized, "checkmark.shield"),
                    ]
                ) {
                    WorkshopArtwork(metadata: metadata)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Label("About", systemImage: "text.alignleft")
                        .font(.headline)
                    if !metadata.summary.isEmpty {
                        Text(metadata.summary)
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                }

                if !metadata.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(metadata.tags.prefix(12), id: \.self) { tag in
                                Text(tag)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 7)
                                    .background(.thinMaterial, in: Capsule())
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    WorkshopGetButton(metadata: metadata)
                    Label(
                        "Your paired desktop renders a phone-ready wallpaper using the full Keira engine, then sends it directly to this iPhone.",
                        systemImage: "macbook.and.iphone"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(18)
                .keiraContentSurface(tint: KEIRATheme.auroraCyan.opacity(0.06))

                Link(destination: metadata.id.workshopURL) {
                    Label("View, subscribe, or report on Steam", systemImage: "arrow.up.right.square")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(KEIRATheme.pageInset)
            .padding(.bottom, 120)
        }
        .background(AuroraBackdrop(intensity: 0.45))
        .navigationTitle(metadata.title)
        .navigationBarTitleDisplayMode(.inline)
    }

}

struct WorkshopGetButton: View {
    enum Presentation: Equatable {
        case card
        case detail
    }

    @Environment(AppModel.self) private var model
    let metadata: SteamWorkshopMetadata
    var presentation: Presentation = .detail

    var body: some View {
        Group {
            if presentation == .card {
                cardActionButton
                    .buttonStyle(KEIRACardActionButtonStyle(tint: actionTint))
            } else {
                detailActionButton.buttonStyle(.borderedProminent)
            }
        }
        .disabled(isBusy)
        .accessibilityHint(
            model.isInstalled(metadata)
                ? "Opens the Keira library"
                : model.pairedHost == nil
                    ? "Opens desktop pairing before this wallpaper can be imported"
                    : "Asks your paired desktop to render and transfer this wallpaper"
        )
    }

    private var cardActionButton: some View {
        Button(action: performAction) {
            if isBusy {
                ProgressView()
                    .tint(.white)
                    .controlSize(.small)
            } else {
                Image(systemName: actionSystemImage)
            }
        }
        .accessibilityLabel(actionTitle)
    }

    private var detailActionButton: some View {
        Button(action: performAction) {
            Group {
                if let progress = model.syncProgressByItem[metadata.id.rawValue], progress.phase != .failed {
                    HStack(spacing: 7) {
                        ProgressView()
                        Text(progressTitle(progress.phase))
                    }
                } else {
                    Label(actionTitle, systemImage: actionSystemImage)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func performAction() {
        if model.isInstalled(metadata) {
            model.selectedTab = .library
        } else if model.pairedHost == nil {
            model.presentedSheet = .pairHost
        } else {
            Task { await install() }
        }
    }

    private var actionTitle: String {
        if let progress = model.syncProgressByItem[metadata.id.rawValue] {
            return progress.phase == .failed ? "Retry Import" : progressTitle(progress.phase)
        }
        if model.isInstalled(metadata) { return "In Library" }
        if model.pairedHost == nil { return "Pair Desktop to Import" }
        return presentation == .card ? "Get \(metadata.title)" : "Get from Desktop"
    }

    private var actionSystemImage: String {
        if model.isInstalled(metadata) { return "checkmark" }
        return "arrow.down.to.line"
    }

    private var actionTint: Color {
        if model.isInstalled(metadata) { return KEIRATheme.auroraCyan }
        return KEIRATheme.motionViolet
    }

    private func install() async {
        do {
            try await model.acquire(metadata)
            Haptics.success(enabled: model.settings.hapticsEnabled)
        } catch {
            model.notice = AppNotice(
                kind: .error,
                title: "Desktop import failed",
                message: error.localizedDescription
            )
        }
    }

    private var isBusy: Bool {
        model.syncProgressByItem[metadata.id.rawValue].map { $0.phase != .failed } ?? false
    }

    private func progressTitle(_ phase: CompanionSyncProgress.Phase) -> String {
        switch phase {
        case .requestingDesktop: "Rendering on desktop…"
        case .waitingForSteam: "Waiting for Steam…"
        case .fetchingManifest: "Preparing transfer…"
        case .downloading: "Receiving…"
        case .verifying: "Verifying…"
        case .installing: "Installing…"
        case .complete: "Ready"
        case .failed: "Retry Import"
        }
    }
}
