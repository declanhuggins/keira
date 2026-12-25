import AppKit
import CoreGraphics
import SwiftUI

enum SteamWorkshopPreviewImages {
  // Request a Retina-sized tile only for plain Steam UGC URLs. Keep signed
  // URLs untouched and use the original image for the inspector.
  static func tileURL(_ url: URL) -> URL {
    guard url.scheme == "https", url.host == "images.steamusercontent.com",
          url.user == nil, url.password == nil, url.port == nil,
          url.path.hasPrefix("/ugc/"), url.query == nil, url.fragment == nil,
          var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    parts.query = "imw=400&imh=400&ima=fit&impolicy=Letterbox&letterbox=false"
    return parts.url ?? url
  }

  // Collection covers belong to the parent Workshop file. Both surfaces use
  // the same source and crop locally, even when the cover is panoramic.
  static func coverURLs(for item: SteamWorkshopItem) -> [URL] {
    let primary = item.previewURL.map { [$0] } ?? []
    return (primary + item.additionalPreviewURLs.prefix(1)).flatMap { url -> [URL] in
      let thumbnail = tileURL(url)
      return thumbnail == url ? [url] : [url, thumbnail]
    }
  }

  // Speculate only on the next two resized Steam tiles. Never prefetch
  // original files, collection covers, or signed third-party URLs.
  static func lookahead(_ items: [SteamWorkshopItem], after visibleEnd: Int) -> [URL] {
    items.dropFirst(visibleEnd).prefix(2).compactMap { item in
      guard !item.isCollection, let url = item.previewURL else { return nil }
      let target = tileURL(url)
      return target == url ? nil : target
    }
  }

  // Animation upgrades have their own small cache and connection pool.
  // They must never displace stills or block grid and lookahead requests.
  static let animations = WallpaperDescriptionImageLoader(
    maximumPixelSize: 720, cacheCostLimit: 32 * 1_024 * 1_024,
    cacheCountLimit: 24, maximumConnectionsPerHost: 2
  )

  static let loader = WallpaperDescriptionImageLoader(
    maximumDownloadBytes: 8 * 1_024 * 1_024,
    maximumPixelSize: 720,
    cacheCostLimit: 96 * 1_024 * 1_024,
    cacheCountLimit: 160,
    maximumConnectionsPerHost: 6,
    retainsAnimation: false
  )
}

extension SteamWorkshopDiscoveryStore {
  func prefetchCreator(id: String, apiKey: String) async {
    let items = await prepareCreator(id: id, apiKey: apiKey)
    for url in SteamWorkshopPreviewImages.lookahead(items, after: 0) {
      guard !Task.isCancelled else { return }
      await SteamWorkshopPreviewImages.loader.prefetch(url)
    }
  }
}

private extension WorkshopLibraryInterests.Revision {
  @MainActor
  init(library: WallpaperStore, store: SteamWorkshopDiscoveryStore) {
    self.init(generation: library.libraryContentGeneration, favorites: library.favoriteProjectIDs,
              hidden: library.hiddenProjectIDs, showsMatureContent: store.showsMatureContent)
  }
}

private struct SteamWorkshopDiscoveryLoadID: Hashable {
  let query: SteamWorkshopDiscoveryQuerySignature
  let keyRevision: Int
  let refreshRevision: Int
  let recommendations: Bool
  let libraryRevision: WorkshopLibraryInterests.Revision?
}

// Keep the query alive while the split view switches to the compact inspector.
struct WorkshopDiscoveryLoader: View {
  @AppStorage("discover.recommendations") private var recommendations = true
  @AppStorage(WorkshopUpdateMonitor.preference) private var automaticChecks = false
  @AppStorage("discover.personalizeTopics") private var personalizeTopics = true
  let store: SteamWorkshopDiscoveryStore
  let library: WallpaperStore
  @State private var credentials = SteamWorkshopCredentials.shared

  private var updateSession: UUID? {
    guard automaticChecks, library.settings.enablesWorkshopDiscovery, !library.isRefreshing,
          !library.projects.isEmpty else { return nil }
    return credentials.activeDownload?.id
  }

  var body: some View {
    Color.clear.frame(width: 0, height: 0)
      .task(id: updateSession) {
        guard updateSession != nil else { return }
        await WorkshopUpdateMonitor.shared.check(library: library, automatic: true)
      }
      .task(id: loadID) {
        let apiKey = credentials.apiKey
        if !store.querySignature.searchText.isEmpty {
          try? await Task.sleep(for: .milliseconds(350))
        }
        guard !Task.isCancelled else { return }
        await refresh(apiKey: apiKey)
        while recommendations && (store.isDiscoverHome || store.isBrowsingCollections) {
          do { try await Task.sleep(for: .seconds(21_600)) } catch { return }
          guard !Task.isCancelled else { return }
          await refresh(apiKey: credentials.apiKey)
        }
      }
  }

  private func refresh(apiKey: String?) async {
    let revision = loadID.libraryRevision
    await store.refresh(apiKey: apiKey, communityPages: true, recommendations: recommendations,
                        force: store.consumeRefreshRequest(),
                        projects: revision == nil ? [] : library.projects, revision: revision)
  }

  private var loadID: SteamWorkshopDiscoveryLoadID {
    SteamWorkshopDiscoveryLoadID(
      query: store.querySignature,
      keyRevision: credentials.keyRevision,
      refreshRevision: store.refreshRevision, recommendations: recommendations,
      libraryRevision: (credentials.hasAPIKey || credentials.usesCommunity) && recommendations && personalizeTopics && store.isDiscoverHome
        ? .init(library: library, store: store)
        : nil
    )
  }
}

struct SteamWorkshopDiscoverView: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Bindable var store: SteamWorkshopDiscoveryStore
  @AppStorage(LibraryGridMetrics.zoomKey) private var preferredWidth = Double(LibraryGridMetrics.idealCellWidth)
  let library: WallpaperStore
  let openSteamSettings: () -> Void
  @AppStorage("discover.recommendations") private var recommendations = true
  @AppStorage("discover.personalizeTopics") private var personalizeTopics = true
  let onSelect: (SteamWorkshopItem) -> Void
  @State private var credentials = SteamWorkshopCredentials.shared
  @FocusState private var hasKeyboardNavigationFocus: Bool

  var body: some View {
    discoverContent
  }

  private var showPublicHeader: Bool {
    !credentials.hasAPIKey && store.showingFeaturedFallback
  }

  private var publicHeader: some View {
    let query = store.querySignature
    let searching = !query.searchText.isEmpty
    return HStack {
      Text(searching ? "Featured results" : store.isBrowsingCollections ? "Featured sets" : "Featured wallpapers")
        .font(.headline)
      Spacer(minLength: 6)
      Link(destination: WorkshopLinks.browseURL(search: query.searchText,
              collections: store.isBrowsingCollections, everyoneOnly: !query.showsMatureContent)) {
        Label(searching ? "Search all of Workshop" : "Browse Workshop", systemImage: "arrow.up.right")
      }
      .help("Opens Steam Community in your browser. Paste a Workshop link into Search to preview it here.")
    }
    .padding(.horizontal, LibraryGridMetrics.horizontalInset)
    .padding(.top, LibraryGridMetrics.horizontalInset)
  }

  private var discoverContent: some View {
    VStack(spacing: 0) {
      if showPublicHeader && store.items.isEmpty && !store.showsInitialProgress { publicHeader }
      if store.showsInitialProgress {
        ProgressView("Loading Workshop wallpapers…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if store.items.isEmpty, let cursor = store.nextCursor {
        VStack(spacing: 12) {
          if let error = store.errorMessage {
            Text(error).foregroundStyle(.secondary)
          }
          pageFooter(cursor: cursor, preloadBoundary: nil)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let errorMessage = store.errorMessage, store.items.isEmpty {
        ContentUnavailableView {
          Label("Couldn’t Load the Workshop", systemImage: "exclamationmark.icloud")
        } description: {
          Text(errorMessage)
        } actions: {
          Button("Try Again") {
            store.requestRefresh()
          }
          .keiraProminentGlassButtonStyle()

          Button("Open Steam Workshop Settings") {
            openSteamSettings()
          }
        }
      } else if store.items.isEmpty && store.lookupID != nil {
        ContentUnavailableView {
          Label("No Matching Workshop Item", systemImage: "magnifyingglass")
        } description: {
          Text("Check the item type, content rating and active filters.")
        } actions: {
          if store.hasWallpaperFilters { Button("Clear Filters") { store.clearFilters() } }
        }
      } else if store.items.isEmpty && !store.searchText.isEmpty && store.titleIndex.isIndexing {
        ProgressView("Checking translated titles…")
      } else if store.items.isEmpty && store.isBrowsingCollections && store.activeFilterCount > 0 {
        ContentUnavailableView {
          Label("No Matching Collections", systemImage: "rectangle.stack")
        } description: {
          if !store.showsMatureContent {
            Text("Hide mature content limits collections to those rated Everyone.")
          }
        } actions: {
          if store.hasWallpaperFilters {
            Button("Clear Filters") { store.clearFilters() }
          }
        }
      } else if store.items.isEmpty && store.hasWallpaperFilters && (!credentials.hasAPIKey || store.showsRecommendations || store.isViewingCollection || store.isViewingYear || store.isViewingCreator) {
        ContentUnavailableView {
          Label("No Matching Wallpapers", systemImage: "line.3.horizontal.decrease.circle")
        } actions: {
          Button("Clear Filters") { store.clearFilters() }
        }
      } else if store.items.isEmpty {
        ContentUnavailableView.search(text: store.searchText)
      } else {
        workshopGrid
      }
    }
  }

  private var featured: WorkshopFeed? {
    guard !store.showingFeaturedFallback, recommendations, store.isDiscoverHome else { return nil }
    return WorkshopFeed(items: store.remoteItems, pages: store.shelfPages, schedule: store.schedule)
  }

  private func workshopCard(_ item: SteamWorkshopItem, installed: Bool) -> some View {
    SquareWallpaperGridCell(
      contentInset: WallpaperCardLayout.modernCellInset
    ) {
      SteamWorkshopItemCard(
        settings: library.settings, item: item,
        installed: installed,
        isSelected: store.selectedItem?.id == item.id
      ) {
        hasKeyboardNavigationFocus = true
        onSelect(item)
      }
    }
    .id(item.id)
    .onAppear { enqueueCreator(item) }
    .contextMenu {
      Button {
        hasKeyboardNavigationFocus = true
        onSelect(item)
      } label: {
        Label(
          "Show Wallpaper Details",
          systemImage: "sidebar.trailing"
        )
      }

      if !item.creatorID.isEmpty && item.creatorID != "0" {
        if credentials.hasAPIKey {
          Button("More by This Creator", systemImage: "person.crop.circle") {
            let artist = store.creators.creator(for: item.id, creatorID: item.creatorID)
            store.openCreator(id: item.creatorID, name: artist?.name ?? "Creator Wallpapers")
          }
        } else if let url = WorkshopLinks.creatorURL(item.creatorID) {
          Link("View Creator on Steam", destination: url)
        }
      }
      if !item.relatedGenres.isEmpty {
        Menu("Related Wallpapers", systemImage: "rectangle.stack") {
          ForEach(item.relatedGenres, id: \.self) { genre in
            Toggle(genre, isOn: Binding(
              get: { store.filterState(for: genre) == .included },
              set: { store.setFilterState($0 ? .included : .any, for: genre) }
            ))
          }
        }
      }
      Divider()
      if let links = WorkshopLinks(item.id) {
        WorkshopOpenActions(links: links)
      }
      Menu("Copy", systemImage: "doc.on.doc") {
        WallpaperTitleCopyActions(
          title: item.title, translation: store.titleIndex.translations[item.title],
          copy: copyMenuText
        )
        WorkshopCopyActions(id: item.id)
      }
    }
  }

  private var workshopGrid: some View {
    let installed = Set(library.projects.compactMap { project in
      library.isContentVisible(project) ? project.workshopID : nil
    })
    let feed = featured
    let rows = feed?.shelves ?? []
    let results = feed == nil ? store.items : rows.flatMap(\.items)
    return GeometryReader { geometry in
      let width = geometry.size.width
      let columnCount = LibraryGridMetrics.columnCount(for: width, preferredWidth: preferredWidth)
      let size = LibraryGridMetrics.cellWidth(for: width, preferredWidth: preferredWidth)

      ScrollViewReader { scrollProxy in
        ScrollView {
          if showPublicHeader { publicHeader }
          if let feed {
            LazyVStack(spacing: 8) {
              let split = feed.introCount
              ForEach(rows.prefix(split)) { row in
                wallpaperShelf(row, size: size, columns: columnCount, installed: installed)
              }
              spotlight(size: size, columns: columnCount)
              ForEach(rows.dropFirst(split)) { row in
                wallpaperShelf(row, size: size, columns: columnCount, installed: installed)
              }
              if store.hasMoreShelves {
                if let error = store.shelfError {
                  VStack {
                    Text(error).foregroundStyle(.secondary)
                    Button("Try Again") { Task { await loadShelves() } }
                      .keiraGlassButtonStyle()
                  }
                } else {
                  ProgressView().controlSize(.small).padding()
                    .accessibilityLabel("Loading more categories")
                    .task(id: store.categoryCount) {
                      guard store.categoryCount > 0 else { return }
                      await loadShelves()
                    }
                }
              }
            }
            .modifier(WorkshopScrollActivity())
            .padding(.bottom, 24)
          } else {
            LazyVGrid(
              columns: LibraryGridMetrics.liveColumns(columnCount),
              alignment: .leading,
              spacing: LibraryGridMetrics.spacing
            ) {
              ForEach(results) { item in
                if item.isCollection {
                  collectionCard(item)
                } else {
                  workshopCard(item, installed: installed.contains(item.id))
                }
              }
            }
            .modifier(WorkshopScrollActivity())
            .padding(.horizontal, LibraryGridMetrics.horizontalInset)
            .padding(.vertical, LibraryGridMetrics.horizontalInset)
            .frame(maxWidth: .infinity, alignment: .topLeading)

            if let cursor = store.nextCursor, !store.isLoading {
              pageFooter(cursor: cursor, preloadBoundary: geometry.size.height + 2 * (size + LibraryGridMetrics.spacing))
                .padding(.bottom, 24)
            }
          }
          if let errorMessage = store.errorMessage, !store.items.isEmpty {
            Label(errorMessage, systemImage: "exclamationmark.triangle")
              .font(.caption)
              .foregroundStyle(.orange)
              .padding(.horizontal, 18)
              .padding(.bottom, 16)
          }
        }
        .keiraTopScrollEdgeEffect(isEnabled: true)
        .focusable()
        .focused($hasKeyboardNavigationFocus)
        .focusEffectDisabled()
        .background {
          WallpaperGridKeyboardMonitor(
            isActive: hasKeyboardNavigationFocus,
            move: { direction in
              moveSelection(
                direction,
                results: results,
                rows: rows, columnCount: columnCount,
                scrollProxy: scrollProxy
              )
            },
            apply: store.selectedItem?.isCollection == true ? {
              if let item = store.selectedItem { store.openCollection(item) }
            } : nil
          )
          .frame(width: 0, height: 0)
        }
        .onAppear {
          hasKeyboardNavigationFocus = true
        }
        .onChange(of: store.selectedItem?.id) { _, selectedItemID in
          // Keep a clicked collection under the pointer for the second click.
          // Keyboard movement performs its own scroll in moveSelection.
          guard hasKeyboardNavigationFocus, store.selectedItem?.isCollection != true,
                let selectedItemID else { return }
          withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
            scrollProxy.scrollTo(selectedItemID, anchor: .center)
          }
        }
        .refreshable {
          let personalized = (credentials.hasAPIKey || credentials.usesCommunity) && recommendations && personalizeTopics && store.isDiscoverHome
          await store.refresh(apiKey: credentials.apiKey, communityPages: true, recommendations: recommendations, force: true,
                              projects: personalized ? library.projects : [],
                              revision: personalized ? .init(library: library, store: store) : nil)
        }
      }
    }
  }

  private func wallpaperShelf(_ row: WorkshopFeed.Shelf, size: CGFloat, columns: Int,
                              installed: Set<String>) -> some View {
    WorkshopShelf(row: row, size: size, page: columns, showAll: { store.openCategory($0) }) { item in
      workshopCard(item, installed: installed.contains(item.id))
    }
  }

  private func collectionCard(_ item: SteamWorkshopItem) -> some View {
    SquareWallpaperGridCell(contentInset: WallpaperCardLayout.modernCellInset) {
      SteamWorkshopItemCard(settings: library.settings, item: item, installed: false, isSelected: store.selectedItem?.id == item.id,
                            open: { store.openCollection(item) }) {
        hasKeyboardNavigationFocus = true
        onSelect(item)
      }
    }
    .onAppear { enqueueCreator(item) }
    .accessibilityAction(named: "Open Collection") { store.openCollection(item) }
    .contextMenu {
      Button("View Collection", systemImage: "rectangle.stack") { store.openCollection(item) }
      if let links = WorkshopLinks(item.id) { WorkshopOpenActions(links: links) }
    }
  }

  private func enqueueCreator(_ item: SteamWorkshopItem) {
    guard let key = credentials.apiKey else { return }
    store.creators.enqueue(item.creatorID, apiKey: key)
  }

  @ViewBuilder
  private func spotlight(size: CGFloat, columns: Int) -> some View {
    let names = store.creatorNames
    let creators = store.featuredCreators.filter { names[$0.creatorID] != nil }
    if !creators.isEmpty {
      WorkshopShelf(row: .init(title: "Recommended Creators", items: creators, category: nil),
                    size: size, page: columns, showAll: { _ in }) { item in
        let name = names[item.creatorID] ?? "Creator"
        SquareWallpaperGridCell(contentInset: WallpaperCardLayout.modernCellInset) {
          SteamWorkshopItemCard(settings: library.settings, item: item, installed: false, isSelected: false, creator: name, prepare: {
            guard let key = credentials.apiKey else { return }
            await store.prefetchCreator(id: item.creatorID, apiKey: key)
          }) {
            store.openCreator(id: item.creatorID, name: name)
          }
        }
      }
    }
    if let collections = store.shelfPages[.collections], !collections.isEmpty {
      WorkshopShelf(row: .init(title: WorkshopFeed.Category.collections.shelfTitle, items: collections, category: .collections),
                    size: size, page: columns, showAll: { _ in store.openCollections() }) { item in
        collectionCard(item)
      }
    }
  }

  private func loadShelves() async {
    await store.loadShelfBatch(apiKey: credentials.apiKey)
  }

  private func moveSelection(
    _ direction: LibraryGridNavigationDirection,
    results: [SteamWorkshopItem], rows: [WorkshopFeed.Shelf], columnCount: Int,
    scrollProxy: ScrollViewProxy
  ) {
    let current = results.firstIndex { $0.id == store.selectedItem?.id }
    guard let index = WorkshopFeed.destination(
      from: current, direction: direction, rowSizes: rows.map { $0.items.count },
      count: results.count, columns: columnCount
    ) else { return }
    let destination = results[index]
    onSelect(destination)
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
      scrollProxy.scrollTo(destination.id, anchor: .center)
    }
  }

  private func pageFooter(cursor: String, preloadBoundary: CGFloat?) -> some View {
    WorkshopPageControl(
      loaded: store.remoteItems.count, total: store.total,
      loading: store.isLoadingMore, retry: store.errorMessage != nil,
      preloadBoundary: preloadBoundary
    ) {
      guard store.nextCursor == cursor else { return }
      await store.loadMore(apiKey: credentials.apiKey)
    }
    // Measure again after each append, including pages hidden by local filters.
    .id(cursor)
  }
}

struct WorkshopPageControl: View {
  let loaded: Int
  let total: Int
  let loading: Bool
  let retry: Bool
  let preloadBoundary: CGFloat?
  let action: @MainActor () async -> Void
  @State private var reachedThreshold = false

  var body: some View {
    VStack(spacing: 9) {
      Group {
        if retry {
          Button("Try Again", systemImage: "arrow.clockwise") { Task { await action() } }
            .keiraGlassButtonStyle()
            .buttonBorderShape(.capsule)
            .accessibilityLabel("Retry loading wallpapers")
        } else if loading {
          ProgressView("Loading wallpapers…").controlSize(.small)
        } else {
          Color.clear
        }
      }
      .frame(height: 32)

      if total > loaded {
        Text("\(loaded.formatted()) of \(total.formatted()) Workshop results")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity)
    // A ScrollView builds this sibling of the lazy grid even when it is far
    // below the viewport. Only start on proximity, then let that page finish.
    .onGeometryChange(for: Bool.self) { proxy in
      guard let preloadBoundary else { return true } // No visible results yet.
      return proxy.frame(in: .scrollView).minY <= preloadBoundary
    } action: { nearEnd in
      if nearEnd { reachedThreshold = true }
    }
    .task(id: reachedThreshold) {
      guard reachedThreshold, !retry, !Task.isCancelled else { return }
      await action()
    }
  }
}

private struct WorkshopShelf<Card: View>: View {
  let row: WorkshopFeed.Shelf
  let size: CGFloat
  let page: Int
  let showAll: (WorkshopFeed.Category) -> Void
  @ViewBuilder let card: (SteamWorkshopItem) -> Card
  @State private var leading: String?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let inset = LibraryGridMetrics.horizontalInset
    let index = row.items.firstIndex { $0.id == leading } ?? 0
    let upcoming = SteamWorkshopPreviewImages.lookahead(row.items, after: index + page)
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Text(row.title).font(.title3.weight(.semibold)).lineLimit(2)
        Spacer()
        if let category = row.category {
          Button { showAll(category) } label: {
            Text("Show All").font(.body.weight(.medium))
              .padding(.horizontal, 3).frame(minHeight: 20)
          }
            .keiraGlassButtonStyle()
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
            .fixedSize()
            .accessibilityLabel("Show all \(row.title)")
        }
        if row.items.count > page {
          ForEach([-1, 1], id: \.self) { step in
            Button {
              let next = min(row.items.count - page, max(0, index + step * page))
              withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                leading = row.items[next].id
              }
            } label: {
              Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .font(.body.weight(.semibold))
                .frame(width: 20, height: 20)
                .contentShape(Circle())
            }
            .keiraGlassButtonStyle()
            .buttonBorderShape(.circle)
            .controlSize(.regular)
            .help(step < 0 ? "Previous wallpapers" : "Next wallpapers")
            .accessibilityLabel(step < 0 ? "Previous wallpapers" : "Next wallpapers")
            .disabled(step < 0 ? index == 0 : index + page >= row.items.count)
          }
        }
      }
      .padding(.horizontal, inset)
      ScrollView(.horizontal) {
        LazyHStack(spacing: LibraryGridMetrics.spacing) {
          ForEach(row.items) { item in
            card(item).frame(width: size, height: size)
          }
        }
        .modifier(WorkshopScrollActivity())
        .scrollTargetLayout()
      }
      .contentMargins(.horizontal, inset, for: .scrollContent)
      .scrollTargetBehavior(.viewAligned)
      .scrollPosition(id: $leading, anchor: .leading)
      .task(id: upcoming, priority: .utility) {
        // Do not compete with initial paints or chase a moving scroll target.
        guard !upcoming.isEmpty else { return }
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        for url in upcoming {
          guard !Task.isCancelled else { return }
          await SteamWorkshopPreviewImages.loader.prefetch(url)
        }
      }
      .scrollIndicators(.hidden)
      .frame(height: size)
    }
    .padding(.top, 16)
  }
}

extension EnvironmentValues {
  @Entry var workshopLayoutTransitioning = false
  @Entry fileprivate var workshopScrollActivity = LibraryGridScrollActivity.idle
}

// Shelves scroll horizontally inside the vertical feed. Either scroll view
// can temporarily suppress playback for its descendants.
private struct WorkshopScrollActivity: ViewModifier {
  @Environment(\.workshopScrollActivity) private var parent
  @State private var activity = LibraryGridScrollActivity.idle

  func body(content: Content) -> some View {
    content
      .environment(\.workshopScrollActivity, parent.permitsPreviewUpgrades ? activity : parent)
      .background(alignment: .topLeading) {
        LibraryGridScrollActivityReporter(activity: $activity)
          .frame(width: 1, height: 1)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
          .onDisappear { activity = .idle }
      }
  }
}

private struct SteamWorkshopItemCard: View {
  @Environment(\.workshopScrollActivity) private var activity
  @Environment(\.workshopLayoutTransitioning) private var transitioning
  let settings: UserSettings

  private var policy: ProjectPreviewLoadingPolicy {
    .library(activity: activity, projectID: item.id, isLayoutTransitioning: transitioning,
             layoutPreviewUpgradesAreSettled: !transitioning)
  }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isHovered = false

  let item: SteamWorkshopItem
  let installed: Bool
  let isSelected: Bool
  var creator: String?
  var prepare: (() async -> Void)?
  var open: (() -> Void)?
  let action: () -> Void

  var body: some View {
    GeometryReader { geometry in
      let cardLength = min(geometry.size.width, geometry.size.height)
      let hoverScale = WallpaperCardLayout.displayScale(
        for: cardLength,
        isSelected: isSelected,
        isHovered: isHovered,
        reduceMotion: reduceMotion
      )

      WallpaperSelectionButton(select: action, apply: open ?? action) {
        cardSurface(length: cardLength)
      }
      .buttonStyle(.plain)
      .frame(width: cardLength, height: cardLength)
      .scaleEffect(hoverScale)
      .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
    }
    .zIndex(isSelected ? 2 : (isHovered ? 1 : 0))
    .onHover { isHovered = !policy.pausesAnimatedPlayback && $0 }
    .onChange(of: policy.pausesAnimatedPlayback) { _, paused in
      if paused { isHovered = false }
    }
    .task(id: isHovered && prepare != nil) {
      guard isHovered, let prepare else { return }
      do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      await prepare()
    }
    .animation(
      reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8),
      value: isSelected
    )
    .animation(
      reduceMotion ? nil : .easeOut(duration: 0.14),
      value: isHovered
    )
    .help(creator ?? item.title)
    .accessibilityLabel(creator.map { "Wallpapers by \($0)" } ?? "\(item.title), \(item.isCollection ? "collection" : "wallpaper")")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  private func cardSurface(length: CGFloat) -> some View {
    ZStack {
      SteamWorkshopPreviewImage(
        request: .init(item: item),
        playsAnimation: MotionPreferenceResolver.allowsPreviewMotion(
          normalMode: settings.libraryPreviewMotion, hoverMode: settings.libraryPreviewHoverMotion,
          isHovered: isHovered, respectsSystemReduceMotion: settings.respectsSystemReduceMotion,
          systemReduceMotionEnabled: reduceMotion
        ),
        policy: policy
      )
        .allowsHitTesting(false)
        .frame(maxWidth: .infinity, maxHeight: .infinity)

      LinearGradient(
        colors: [.clear, .black.opacity(0.12), .black.opacity(0.84)],
        startPoint: .top,
        endPoint: .bottom
      )
      .allowsHitTesting(false)

      VStack(alignment: .leading, spacing: 7) {
        HStack(alignment: .top, spacing: 1) {
          if creator != nil {
            WallpaperCardBadge(symbol: "person.fill", label: "Creator")
          } else if item.isCollection {
            WallpaperCardBadge(symbol: "rectangle.stack.fill", label: "Collection")
          } else {
            if item.isWorkshopApproved { WorkshopApprovalBadge() }
            if installed { WallpaperCardBadge(symbol: "checkmark", label: "Installed") }
          }
          Spacer(minLength: 0)
          if item.tags.contains(where: { $0 == "Mature" }) {
            metadataBadge("Mature")
          }
        }
        .padding([.top, .leading], 10)

        Spacer(minLength: 0)

        WallpaperCardTextOverlay(
          title: creator ?? item.title,
          contentWidth: WallpaperCardLayout.textContentWidth(
            for: length
          )
        )
        .padding([.leading, .bottom], 12)
      }
      .padding(.trailing, 12)
    }
    .frame(width: length, height: length)
    .clipShape(cardShape)
    .overlay {
      cardShape.strokeBorder(
        Color.white.opacity(
          WallpaperCardLayout.modernOutlineOpacity(
            isSelected: isSelected,
            isHovered: isHovered
          )
        ),
        lineWidth: WallpaperCardLayout.modernOutlineWidth
      )
      .allowsHitTesting(false)
    }
    .shadow(
      color: .black.opacity(isSelected ? 0.2 : 0.1),
      radius: isSelected ? 12 : 7,
      y: isSelected ? 5 : 3
    )
    .contentShape(cardShape)
  }

  private var cardShape: RoundedRectangle {
    RoundedRectangle(
      cornerRadius: WallpaperCardLayout.modernCornerRadius,
      style: .continuous
    )
  }

  private func metadataBadge(_ text: String) -> some View {
    Text(text)
      .font(.caption2.weight(.semibold))
      .foregroundStyle(.white)
      .lineLimit(1)
      .padding(.horizontal, 7)
      .padding(.vertical, 4)
      .background(.ultraThinMaterial, in: Capsule())
  }
}

struct SteamWorkshopPreviewRequest: Equatable {
  let sources: [URL]
  let interimTile: URL?

  init(item: SteamWorkshopItem, isTile: Bool = true) {
    if item.isCollection {
      // Preserve the curator's original cover and its panoramic crop.
      self.init(sources: SteamWorkshopPreviewImages.coverURLs(for: item), interimTile: nil)
    } else {
      self.init(url: item.previewURL, isTile: isTile)
    }
  }

  private init(sources: [URL], interimTile: URL?) {
    self.sources = sources
    self.interimTile = interimTile
  }

  init(url: URL?, isTile: Bool) {
    guard let url else {
      self.init(sources: [], interimTile: nil)
      return
    }
    let tile = SteamWorkshopPreviewImages.tileURL(url)
    self.init(sources: isTile && tile != url ? [tile, url] : [url],
              interimTile: !isTile && tile != url ? tile : nil)
  }

  // A valid resized image can still be available when Steam serves the
  // original with a non-image MIME type. Try it even on a cold inspector.
  var loadOrder: [URL] { sources + (interimTile.map { [$0] } ?? []) }

  func cachedImage(in loader: WallpaperDescriptionImageLoader) -> CGImage? {
    for url in sources {
      if let image = loader.cachedImage(for: url) { return image }
    }
    return interimTile.flatMap { loader.cachedImage(for: $0) }
  }
}

private struct WorkshopInspectorPreview: View {
  let request: SteamWorkshopPreviewRequest
  let settings: UserSettings
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false

  var body: some View {
    SteamWorkshopPreviewImage(
      request: request,
      playsAnimation: MotionPreferenceResolver.allowsPreviewMotion(
        normalMode: settings.inspectorPreviewMotion, hoverMode: settings.inspectorPreviewHoverMotion,
        isHovered: hovered, respectsSystemReduceMotion: settings.respectsSystemReduceMotion,
        systemReduceMotionEnabled: reduceMotion
      )
    )
    .contentShape(Rectangle())
    .onHover { hovered = $0 }
  }
}

struct SteamWorkshopPreviewImage: View {
  let request: SteamWorkshopPreviewRequest
  let playsAnimation: Bool
  var policy: ProjectPreviewLoadingPolicy = .immediate
  var loader = SteamWorkshopPreviewImages.loader
  var animationLoader = SteamWorkshopPreviewImages.animations
  @State private var displayed: (request: SteamWorkshopPreviewRequest, image: CGImage, gif: URL?)?
  @State private var interim: (url: URL, image: CGImage)?

  var body: some View {
    let tile = interim?.url == request.interimTile ? interim?.image : nil
    let image = displayed?.request == request ? displayed?.image : request.cachedImage(in: loader) ?? tile
    // Steam collection covers often have extreme aspect ratios. The artwork
    // must fill an already-sized square, never propose its size to the card.
    SquareWallpaperGridCell {
      if let image {
        Image(decorative: image, scale: 1)
          .resizable()
          .scaledToFill()
          .overlay {
            if playsAnimation, displayed?.request == request, let url = displayed?.gif {
              WorkshopAnimatedPreview(url: url, policy: policy, loader: animationLoader)
                .id(url)
                .transition(.identity)
            }
          }
      } else {
        Image(systemName: "photo")
          .font(.title2)
          .foregroundStyle(.tertiary)
      }
    }
    .background(.quaternary)
    .clipped()
    .task(id: request.interimTile) {
      guard let url = request.interimTile, displayed?.request != request,
            let image = await loader.cachedOrLoadingImage(for: url),
            !Task.isCancelled, displayed?.request != request else { return }
      interim = (url, image)
    }
    .task(id: request) {
      // Keep a previous paint for this exact request when a lazy card reappears.
      // A reused inspector must never show the previous selection's artwork.
      if displayed?.request == request { return }
      for url in request.sources {
        if let hit = loader.cachedContent(for: url) {
          displayed = (request, hit.stillImage, hit.hasGIFPreview ? url : nil)
          return
        }
      }
      for source in request.loadOrder {
        guard !Task.isCancelled else { return }
        if let loaded = await loader.content(for: .remote(source)) {
          guard !Task.isCancelled else { return }
          displayed = (request, loaded.stillImage, loaded.hasGIFPreview ? source : nil)
          interim = nil
          return
        }
      }
    }
  }
}

private struct WorkshopAnimatedPreview: View {
  let url: URL
  let policy: ProjectPreviewLoadingPolicy
  let loader: WallpaperDescriptionImageLoader
  @State private var data: Data?

  var body: some View {
    Color.clear
      .overlay {
        if let data {
          WallpaperDescriptionAnimatedImage(data: data, isPaused: policy.pausesAnimatedPlayback)
            .accessibilityHidden(true)
        }
      }
      .allowsHitTesting(false)
      .task(id: policy.permitsAnimatedMount) {
        guard policy.permitsAnimatedMount, data == nil else { return }
        do { try await Task.sleep(for: .milliseconds(policy.animatedMountDelayMilliseconds)) }
        catch { return }
        guard let content = await loader.content(for: .remote(url)), content.hasGIFPreview,
              !Task.isCancelled else { return }
        data = content.animationData
      }
      .onDisappear { data = nil }
  }
}

private struct WorkshopInformation: View {
  let displayedItem: SteamWorkshopItem
  var ageRating: String? = nil

  var body: some View {
    InspectorSection("Information", systemImage: "info.circle") {
      VStack(spacing: 8) {
        if let count = displayedItem.itemCount, displayedItem.isCollection {
          InspectorMetadataRow("Items", value: count.formatted())
        }
        if let votes = displayedItem.votes {
          let percent = votes.positiveFraction.formatted(.percent.precision(.fractionLength(0)))
          InspectorMetadataRow("Positive votes", value: percent)
          InspectorMetadataRow("Total votes", value: votes.total.formatted())
        }
        if !displayedItem.isCollection, let type = displayedItem.wallpaperType {
          InspectorMetadataRow("Type", value: type)
        }
        InspectorMetadataRow("Source", value: "Steam Workshop")
        if let rating = ageRating {
          InspectorMetadataRow("Age rating", value: rating)
        }
        if !displayedItem.isCollection, let resolution = displayedItem.displayResolution {
          InspectorMetadataRow("Wallpaper resolution", value: resolution)
        }
        if !displayedItem.isCollection, let size = displayedItem.displaySize {
          InspectorMetadataRow("Download size", value: size)
        }
        if !displayedItem.isCollection || displayedItem.lifetimeSubscriptions > 0 {
          InspectorMetadataRow("Subscribers", value: displayedItem.lifetimeSubscriptions.formatted())
        }
        InspectorMetadataRow(
          "Favorites",
          value: displayedItem.favorites.formatted()
        )
        InspectorMetadataRow("Views", value: displayedItem.views.formatted())
        if let createdAt = displayedItem.createdAt {
          InspectorMetadataRow(
            "Published",
            value: createdAt.formatted(date: .abbreviated, time: .omitted)
          )
        }
        if let updatedAt = displayedItem.updatedAt {
          InspectorMetadataRow(
            "Updated",
            value: updatedAt.formatted(date: .abbreviated, time: .omitted)
          )
        }
        InspectorMetadataRow(
          "Workshop ID",
          value: displayedItem.publishedFileID
        )
      }
      .font(.callout)
    }
  }
}

struct WorkshopCollectionInspector: View {
  let item: SteamWorkshopItem
  let settings: UserSettings
  let open: () -> Void

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        WorkshopInspectorPreview(request: .init(item: item, isTile: false), settings: settings)
          .aspectRatio(1, contentMode: .fit)
          .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        VStack(alignment: .leading, spacing: 4) {
          WallpaperInspectorTitle(title: item.title, alignment: .leading)
          if item.collectionYear == nil {
            WorkshopCreatorByline(publishedFileID: item.id, creatorID: item.creatorID)
          }
          Label(item.collectionYear == nil ? "Workshop Collection" : "Wallpaper Engine · Top Rated",
                systemImage: item.collectionYear == nil ? "rectangle.stack" : "calendar")
            .foregroundStyle(.secondary)
        }
        .font(.callout)
        Button(action: open) {
          Text("Open Collection").frame(maxWidth: .infinity)
        }
        .keiraProminentGlassButtonStyle()
        .controlSize(.large)
        if !item.description.isEmpty {
          InspectorSection("About", systemImage: "text.alignleft") {
            RichWallpaperDescriptionView(text: item.description, baseDirectoryURL: nil)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.top, 3)
          }
        }
        if item.collectionYear == nil && !item.isSetShortcut {
          WorkshopInformation(displayedItem: item)
        }
        if let links = WorkshopLinks(item.id) {
          Link("Open Workshop Page", destination: links.page)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, LibraryShellMetrics.modernInspectorHorizontalContentInset)
      .padding(.top, LibraryShellMetrics.modernInspectorTopContentInset)
      .padding(.bottom, 20)
      .background { KeiraScrollContentInsetInstaller(topInset: 0).frame(width: 0, height: 0) }
    }
    .contentMargins(.top, LibraryShellMetrics.modernInspectorScrollerTopInset, for: .scrollIndicators)
  }
}

struct SteamWorkshopItemInspectorView: View {
  let item: SteamWorkshopItem?
  let library: WallpaperStore
  var scrollerTopInset: CGFloat = 0
  var contentTopInset = LibraryShellMetrics.modernInspectorTopContentInset

  @ViewBuilder
  var body: some View {
    Group {
      if let item, library.installedProject(for: item) != nil {
        InspectorView(store: library, workshopItem: item,
                      modernContentTopPadding: contentTopInset,
                      modernScrollerTopInset: scrollerTopInset,
                      usesSoftTopScrollEdge: contentTopInset == LibraryShellMetrics.modernCompactInspectorContentTopInset)
          .environment(library.titleIndex)
      } else if let item {
        SteamWorkshopItemInspectorContent(
          item: item, library: library,
          scrollerTopInset: scrollerTopInset, contentTopInset: contentTopInset
        )
        .id(item.id)
      } else {
        InspectorPrompt.wallpaper
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}

private struct SteamWorkshopItemInspectorContent: View {
  let listing: SteamWorkshopItem
  @State private var displayedItem: SteamWorkshopItem
  @State private var detailError: String?
  let library: WallpaperStore
  let scrollerTopInset: CGFloat

  let contentTopInset: CGFloat

  init(item: SteamWorkshopItem, library: WallpaperStore, scrollerTopInset: CGFloat, contentTopInset: CGFloat) {
    self.library = library
    self.contentTopInset = contentTopInset
    listing = item
    _displayedItem = State(initialValue: item)
    self.scrollerTopInset = scrollerTopInset
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 16) {
        WorkshopInspectorPreview(request: .init(url: displayedItem.previewURL ?? listing.previewURL, isTile: false), settings: library.settings)
          .aspectRatio(1, contentMode: .fit)
          .clipShape(
            RoundedRectangle(
              cornerRadius: 16,
              style: .continuous
            )
          )

        VStack(alignment: .leading, spacing: 4) {
          WallpaperInspectorTitle(title: displayedItem.title, alignment: .leading)
          WorkshopCreatorByline(publishedFileID: displayedItem.id, creatorID: displayedItem.creatorID)
          let details = displayedItem.inspectorSummary(fallback: listing)
          if !details.isEmpty {
            Text(verbatim: details).foregroundStyle(.secondary)
          }
        }
        .font(.callout)

        WorkshopDownloadActions(item: displayedItem, library: library)

        if let detailError {
          Label(detailError, systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        if !genres.isEmpty {
          InspectorSection("Genre", systemImage: "theatermasks") {
            WrappingFlowLayout {
              ForEach(genres, id: \.self) { genre in
                tagPill(genre)
              }
            }
            .padding(.top, 3)
          }
        }

        if !features.isEmpty {
          InspectorSection("Features", systemImage: "checklist") {
            WrappingFlowLayout {
              ForEach(features, id: \.self) { feature in
                tagPill(feature)
              }
            }
            .padding(.top, 3)
          }
        }

        if !displayedItem.description.isEmpty {
          InspectorSection("About", systemImage: "text.alignleft") {
            RichWallpaperDescriptionView(
              text: displayedItem.description,
              baseDirectoryURL: nil
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 3)
          }
        }

        WorkshopInformation(displayedItem: displayedItem, ageRating: ageRating)

        Menu {
          Button("Open Workshop Page") {
            SteamWorkshopItemOpener.open(displayedItem)
          }
          Divider()
          Button("Copy Workshop ID") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(
              displayedItem.publishedFileID,
              forType: .string
            )
          }
        } label: {
          Label("More Actions", systemImage: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
      }
      .padding(.horizontal, inspectorHorizontalInset)
      .padding(.top, contentTopInset)
      .padding(.bottom, 20)
      .frame(maxWidth: .infinity, alignment: .topLeading)
      .background {
        KeiraScrollContentInsetInstaller(topInset: 0)
          .frame(width: 0, height: 0)
      }
    }
    .contentMargins(.top, scrollerTopInset, for: .scrollIndicators)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .task(id: library.settings.showsMatureContent) {
      displayedItem = listing
      if !listing.hasFullDetails { await loadDetails() }
    }
  }

  private var inspectorHorizontalInset: CGFloat {
    LibraryShellMetrics.modernInspectorHorizontalContentInset
  }

  private var ageRating: String? {
    let ratingTags = SidebarFilterSchema.group(.ageRating).workshopTags
    return ratingTags.first { candidate in
      displayedItem.tags.contains {
        $0.caseInsensitiveCompare(candidate) == .orderedSame
      }
    }
  }

  private var genres: [String] {
    displayedItem.relatedGenres
  }

  private var features: [String] {
    matchingTags(in: SidebarFilterSchema.group(.showOnly).workshopTags)
  }

  private func matchingTags(in candidates: [String]) -> [String] {
    candidates.filter { candidate in
      displayedItem.tags.contains {
        $0.caseInsensitiveCompare(candidate) == .orderedSame
      }
    }
  }

  private func tagPill(_ text: String) -> some View {
    Text(text)
      .font(.caption.weight(.medium))
      .lineLimit(1)
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .background(.quaternary, in: Capsule())
  }

  private func loadDetails() async {
    detailError = nil
    do {
      var item = try await SteamWorkshopAPIClient().details(for: displayedItem.id)
      guard !Task.isCancelled, item.id == displayedItem.id,
            item.consumerAppID == SteamWorkshopAPIClient.wallpaperEngineAppID,
            item.isVisible(showsMatureContent: library.settings.showsMatureContent) else { return }
      item.fileSize = item.fileSize ?? listing.fileSize
      displayedItem = item
    } catch {
      guard !Task.isCancelled else { return }
      detailError = error.localizedDescription
    }
  }

}

// Keep the subscription action available during Steam's delete/re-download
// cycle, even when the detail request fails or the local preview disappears.
struct RemovedWorkshopInspector: View {
  let library: WallpaperStore
  let project: WallpaperProject
  let publishedFileID: String
  let scrollerTopInset: CGFloat
  let contentTopInset: CGFloat
  @State private var item: SteamWorkshopItem?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        WorkshopInspectorPreview(request: .init(url: item?.previewURL, isTile: false), settings: library.settings)
          .aspectRatio(1, contentMode: .fit)
          .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        VStack(alignment: .leading, spacing: 4) {
          WallpaperInspectorTitle(title: project.title, alignment: .leading)
          if let item {
            WorkshopCreatorByline(publishedFileID: publishedFileID, creatorID: item.creatorID)
          }
          if let item, !item.inspectorSummary().isEmpty {
            Text(verbatim: item.inspectorSummary()).foregroundStyle(.secondary)
          }
          Text("Not installed").foregroundStyle(.secondary)
        }
        .font(.callout)
        if let item {
          WorkshopDownloadActions(item: item, library: library)
        } else {
          WorkshopSubscriptionButton(library: library, publishedFileID: publishedFileID)
          WorkshopSubscriptionError(publishedFileID: publishedFileID)
        }
        if SteamWorkshopCredentials.shared.hasAPIKey, let links = WorkshopLinks(publishedFileID) {
          Link("Open Workshop Page", destination: links.page)
        }
      }
      .padding(.horizontal, LibraryShellMetrics.modernInspectorHorizontalContentInset)
      .padding(.top, contentTopInset)
      .padding(.bottom, 20)
      .background { KeiraScrollContentInsetInstaller(topInset: 0).frame(width: 0, height: 0) }
    }
    .contentMargins(.top, scrollerTopInset, for: .scrollIndicators)
    .task(id: library.settings.showsMatureContent) {
      item = nil
      guard let details = try? await SteamWorkshopAPIClient().details(for: publishedFileID),
            !Task.isCancelled, details.id == publishedFileID,
            details.consumerAppID == SteamWorkshopAPIClient.wallpaperEngineAppID,
            details.isVisible(showsMatureContent: library.settings.showsMatureContent)
      else { return }
      item = details
    }
  }
}

enum SteamWorkshopItemOpener {
  @MainActor
  static var hasSteam: Bool {
    NSWorkspace.shared.urlForApplication(toOpen: URL(string: "steam://open/main")!) != nil
  }

  @MainActor
  static func open(_ item: SteamWorkshopItem) {
    guard let links = WorkshopLinks(item.id) else { return }
    open(links)
  }

  @MainActor
  static func open(_ links: WorkshopLinks) {
    let workspace = NSWorkspace.shared
    if workspace.urlForApplication(toOpen: links.steam) == nil || !workspace.open(links.steam) {
      workspace.open(links.page)
    }
  }
}

extension WorkshopFeed {
  static func destination(from index: Int?, direction: LibraryGridNavigationDirection,
                          rowSizes: [Int], count: Int, columns: Int) -> Int? {
    guard let index, (0..<count).contains(index) else { return count > 0 ? 0 : nil }
    if direction == .left || direction == .right {
      let next = index + (direction == .left ? -1 : 1)
      return (0..<count).contains(next) ? next : nil
    }
    var start = 0
    var previous = 0
    for size in rowSizes {
      if index < start + size {
        if direction == .up { return start == 0 ? nil : previous }
        return start + size < count ? start + size : nil
      }
      previous = start
      start += size
    }
    if direction == .up, start > 0, index - start < columns { return previous }
    return LibraryGridNavigation.destinationIndex(
      from: index - start, direction: direction, itemCount: count - start, columnCount: columns
    ).map { start + $0 }
  }
}
