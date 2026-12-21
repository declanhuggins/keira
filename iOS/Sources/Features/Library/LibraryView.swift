import SwiftUI

private enum LibrarySortOrder: String, CaseIterable, Identifiable {
    case favorites
    case title
    case type
    case contentRating

    var id: String { rawValue }
    var title: String {
        switch self {
        case .favorites: "Favorites first"
        case .title: "Title"
        case .type: "Wallpaper type"
        case .contentRating: "Age rating"
        }
    }
    var systemImage: String {
        switch self {
        case .favorites: "heart"
        case .title: "textformat"
        case .type: "square.stack.3d.up"
        case .contentRating: "person.badge.shield.checkmark"
        }
    }
}

private enum LibrarySortDirection: String, CaseIterable, Identifiable {
    case ascending
    case descending

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var systemImage: String { self == .ascending ? "arrow.up" : "arrow.down" }
}

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var filters = WallpaperFacetFilters()
    @State private var sortOrder: LibrarySortOrder = .favorites
    @State private var sortDirection: LibrarySortDirection = .ascending
    @State private var presentedFilterSheet: WallpaperFilterSheetDestination?
    @State private var showsAllDesktopWallpapers = false
    @ScaledMetric(relativeTo: .body) private var minimumTileLength: CGFloat = 150

    private var columns: [GridItem] {
        [GridItem(
            .adaptive(minimum: minimumTileLength, maximum: 1_024),
            spacing: KeiraTheme.gridSpacing
        )]
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                refinementBar
                localLibrary
                desktopLibrary

            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, KeiraTheme.pageInset)
            .padding(.bottom, 130)
        }
        .background(AuroraBackdrop(intensity: 0.42))
        .navigationTitle("Library")
        .searchable(text: $query, prompt: "Search your wallpapers")
        .refreshable {
            await model.refreshLocalLibrary()
            if model.pairedHost != nil { await model.refreshHost() }
        }
        .task(id: model.pairedHost) {
            if model.pairedHost != nil { await model.refreshHost(showErrors: false) }
        }
        .onChange(of: model.settings.allowsMatureContent) { _, allowsMatureContent in
            guard !allowsMatureContent else { return }
            filters.includedRatings.subtract([.questionable, .mature])
            filters.excludedRatings.subtract([.questionable, .mature])
        }
        .sheet(item: $presentedFilterSheet) { _ in
            WallpaperFiltersSheet(
                scope: .library,
                filters: filters,
                allowsMatureContent: model.settings.allowsMatureContent
            ) { filters = $0 }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task {
                        await model.refreshLocalLibrary()
                        if model.pairedHost != nil { await model.refreshHost() }
                    }
                }
                Button("Discover", systemImage: "sparkle.magnifyingglass") {
                    model.selectedTab = .discover
                }
            }
        }
    }

    private var localLibrary: some View {
        VStack(alignment: .leading, spacing: 14) {
            KeiraSectionHeader(
                title: "On This iPhone",
                subtitle: "Imported and ready to preview or export"
            )
            if model.isLoadingLibrary {
                LazyVGrid(columns: columns, spacing: KeiraTheme.gridSpacing) {
                    ForEach(0 ..< 4, id: \.self) { _ in
                        ArtworkPlaceholder(kind: .unknown)
                            .aspectRatio(1, contentMode: .fit)
                            .clipShape(RoundedRectangle(
                                cornerRadius: KeiraTheme.cardCornerRadius,
                                style: .continuous
                            ))
                            .redacted(reason: .placeholder)
                    }
                }
            } else if visibleProjects.isEmpty {
                ContentUnavailableView(
                    emptyTitle,
                    systemImage: emptySystemImage,
                    description: Text(emptyDescription)
                )
                .frame(minHeight: 220)
                if query.isEmpty, filters.activeCount == 0 {
                    Button {
                        model.selectedTab = .discover
                    } label: {
                        Label("Explore Discover", systemImage: "sparkle.magnifyingglass")
                    }
                    .buttonStyle(GlassPrimaryButtonStyle())
                } else {
                    Button("Clear Filters", systemImage: "line.3.horizontal.decrease.circle") {
                        query = ""
                        filters = WallpaperFacetFilters()
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(visibleProjects) { project in
                        WallpaperCard(project: project)
                    }
                }
            }
        }
    }

    private var refinementBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(visibleProjects.count) \(visibleProjects.count == 1 ? "wallpaper" : "wallpapers")")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
            ViewThatFits(in: .horizontal) {
                KeiraGlassControlGroup {
                    HStack(spacing: 10) {
                        filterButton
                        sortMenu
                        sortDirectionButton
                    }
                }
                KeiraGlassControlGroup {
                    VStack(spacing: 10) {
                        filterButton
                        sortMenu
                        sortDirectionButton
                    }
                }
            }
        }
    }

    private var desktopLibrary: some View {
        VStack(alignment: .leading, spacing: 14) {
            KeiraSectionHeader(
                title: "Available from Desktop",
                subtitle: desktopLibrarySubtitle,
                actionTitle: remoteOnly.count > 12
                    ? (showsAllDesktopWallpapers ? "Show Less" : "Show All")
                    : nil,
                action: remoteOnly.count > 12
                    ? { withAnimation(.snappy) { showsAllDesktopWallpapers.toggle() } }
                    : nil
            )
            if model.pairedHost == nil {
                ContentUnavailableView(
                    "Pair a desktop to import",
                    systemImage: "macbook.and.iphone",
                    description: Text("Pairing adds wallpapers available from Keira Desktop without hiding the wallpapers already on this iPhone.")
                )
                .frame(minHeight: 150)
                Button {
                    model.presentedSheet = .pairHost
                } label: {
                    Label("Pair Desktop", systemImage: "qrcode.viewfinder")
                }
                .buttonStyle(.borderedProminent)
            } else if model.isRefreshingHost {
                ProgressView()
                    .frame(maxWidth: .infinity)
            } else if remoteOnly.isEmpty {
                ContentUnavailableView(
                    "No matching desktop wallpapers",
                    systemImage: "macbook.and.iphone",
                    description: Text(model.hostStatusMessage ?? "Pull to refresh the paired Mac.")
                )
                .frame(minHeight: 150)
            } else {
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(showsAllDesktopWallpapers ? remoteOnly : Array(remoteOnly.prefix(12))) { remote in
                        RemoteWallpaperCard(remote: remote)
                    }
                }
            }
        }
        .padding(16)
        .keiraContentSurface(cornerRadius: KeiraTheme.panelCornerRadius)
    }

    private var desktopLibrarySubtitle: String {
        guard let host = model.pairedHost else { return "Optional source for new imports" }
        if model.isRefreshingHost { return "Loading \(host.displayName)…" }
        return "\(remoteOnly.count) from \(host.displayName)"
    }

    private var filterButton: some View {
        Button {
            presentedFilterSheet = .filters
        } label: {
            KeiraFilterControlLabel(
                eyebrow: "Refine",
                title: filters.activeCount == 0 ? "All filters" : "\(filters.activeCount) active",
                systemImage: "line.3.horizontal.decrease"
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Filter library")
        .accessibilityValue(filters.activeCount == 0 ? "No active filters" : "\(filters.activeCount) active")
    }

    private var sortDirectionButton: some View {
        Button {
            sortDirection = sortDirection == .ascending ? .descending : .ascending
            Haptics.selection(enabled: model.settings.hapticsEnabled)
        } label: {
            KeiraFilterControlLabel(
                eyebrow: "Order",
                title: sortDirection.title,
                systemImage: sortDirection.systemImage
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Library sort direction")
        .accessibilityValue(sortDirection.title)
    }

    private var sortMenu: some View {
        Menu {
            ForEach(LibrarySortOrder.allCases) { order in
                Button {
                    withAnimation(.snappy) { sortOrder = order }
                    Haptics.selection(enabled: model.settings.hapticsEnabled)
                } label: {
                    if sortOrder == order {
                        Label(order.title, systemImage: "checkmark")
                    } else {
                        Label(order.title, systemImage: order.systemImage)
                    }
                }
            }
        } label: {
            KeiraFilterControlLabel(
                eyebrow: "Sort",
                title: sortOrder.title,
                systemImage: sortOrder.systemImage
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sort library")
        .accessibilityValue(sortOrder.title)
    }

    private var visibleProjects: [WallpaperProject] {
        model.filteredProjects
            .filter { filters.matches($0, isFavorite: model.favoriteIDs.contains($0.id)) }
            .filter { project in
                query.isEmpty
                    || project.title.localizedCaseInsensitiveContains(query)
                    || project.tags.contains(where: { $0.localizedCaseInsensitiveContains(query) })
            }
            .sorted(by: projectPrecedes)
    }

    private var emptyTitle: String {
        if !query.isEmpty { return "No matching wallpapers" }
        if filters.favorites == .included { return "No favorites yet" }
        if filters.activeCount > 0 { return "No wallpapers match these filters" }
        return "Your wallpapers will appear here"
    }

    private var emptySystemImage: String {
        if filters.favorites == .included { return "heart" }
        return query.isEmpty ? "sparkles.rectangle.stack" : "magnifyingglass"
    }

    private var emptyDescription: String {
        if query.isEmpty, filters.activeCount == 0 {
            return "Browse Discover and ask your paired desktop to render a wallpaper for this iPhone."
        }
        return "Clear the current search or choose another wallpaper type."
    }

    private func projectPrecedes(_ left: WallpaperProject, _ right: WallpaperProject) -> Bool {
        switch sortOrder {
        case .favorites:
            let leftFavorite = model.favoriteIDs.contains(left.id)
            let rightFavorite = model.favoriteIDs.contains(right.id)
            if leftFavorite != rightFavorite { return leftFavorite }
        case .type:
            let typeOrder = left.kind.title.localizedStandardCompare(right.kind.title)
            if typeOrder != .orderedSame { return ordered(typeOrder) }
        case .contentRating:
            let ratingOrder = left.contentRating.rawValue.localizedStandardCompare(
                right.contentRating.rawValue
            )
            if ratingOrder != .orderedSame { return ordered(ratingOrder) }
        case .title:
            break
        }
        return ordered(left.title.localizedStandardCompare(right.title))
    }

    private func ordered(_ comparison: ComparisonResult) -> Bool {
        sortDirection == .ascending
            ? comparison == .orderedAscending
            : comparison == .orderedDescending
    }

    private var remoteOnly: [RemoteWallpaper] {
        remoteWallpapersWithoutDownloaded
            .filter { remote in
                (query.isEmpty || remote.title.localizedCaseInsensitiveContains(query))
                    && matchesRemote(remote)
            }
            .sorted {
                ordered($0.title.localizedStandardCompare($1.title))
        }
    }

    private func matchesRemote(_ remote: RemoteWallpaper) -> Bool {
        let isFavorite = model.favoriteIDs.contains(remote.id)
        let matchesFavorite = switch filters.favorites {
        case .any: true
        case .included: isFavorite
        case .excluded: !isFavorite
        }
        return (filters.includedKinds.isEmpty || filters.includedKinds.contains(remote.kind))
            && !filters.excludedKinds.contains(remote.kind)
            && (filters.includedRatings.isEmpty || filters.includedRatings.contains(remote.contentRating))
            && !filters.excludedRatings.contains(remote.contentRating)
            && matchesFavorite
            && filters.customizable == .any
            && filters.audioResponsive == .any
            && filters.includedGenres.isEmpty
            && filters.excludedGenres.isEmpty
            && filters.includedFeatures.isEmpty
            && filters.excludedFeatures.isEmpty
            && filters.includedResolutions.isEmpty
            && filters.excludedResolutions.isEmpty
            && !filters.excludedSources.contains(.workshop)
            && (filters.includedSources.isEmpty || filters.includedSources.contains(.workshop))
    }

    private var remoteWallpapersWithoutDownloaded: [RemoteWallpaper] {
        model.remoteWallpapers.filter { !$0.isDownloaded }
    }
}
