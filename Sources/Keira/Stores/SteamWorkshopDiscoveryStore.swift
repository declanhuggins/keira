import Foundation
import Observation

struct SteamWorkshopDiscoveryQuerySignature: Hashable, Sendable {
    let searchText: String
    let sort: SteamWorkshopSort
    let trendingPeriod: SteamWorkshopTrendingPeriod
    let requiredTags: [String]
    let excludedTags: [String]
    let showsMatureContent: Bool
    var scope: SteamWorkshopScope = .wallpapers
    var rankedList = false

    func refinedItems(_ items: [SteamWorkshopItem], searchTags: Bool = false) -> [SteamWorkshopItem] {
        let required = Set(requiredTags.map { $0.lowercased() })
        let excluded = Set(excludedTags.map { $0.lowercased() })
        let matches = items.filter { item in
            guard searchText.isEmpty || item.title.localizedStandardContains(searchText)
                || (searchTags && item.tags.contains { $0.localizedStandardContains(searchText) }) else { return false }
            guard item.isVisible(showsMatureContent: showsMatureContent) else { return false }
            if required.contains("everyone"), item.contentRating != .everyone { return false }
            let tags = Set(item.tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            return required.isSubset(of: tags) && excluded.isDisjoint(with: tags)
        }
        // Swift's stable sort preserves the source order for ties.
        switch sort {
        case .trending, .relevance: return matches
        case .newest: return matches.sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
        case .recentlyUpdated: return matches.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        case .mostSubscribed: return matches.sorted { $0.subscriptions > $1.subscriptions }
        case .topRated: return matches.sorted { ($0.votes?.positiveFraction ?? -1) > ($1.votes?.positiveFraction ?? -1) }
        }
    }

    var filterScope: Self {
        Self(searchText: "", sort: sort, trendingPeriod: trendingPeriod, requiredTags: requiredTags,
             excludedTags: excludedTags, showsMatureContent: showsMatureContent, scope: scope, rankedList: rankedList)
    }
}

@MainActor
@Observable
final class SteamWorkshopDiscoveryStore {
    // A recommendation page and a flat ranking can use the same first Steam
    // request. Keep the presentation in query identity and navigation history.
    enum Order: Hashable {
        case recommended
        case ranking(SteamWorkshopSort)
    }

    private(set) var usesPublicCatalog = false
    private(set) var usesCommunityPages = false
    private(set) var showingFeaturedFallback = false
    @ObservationIgnored private var publicCache: (recommendations: Bool, date: ContinuousClock.Instant, catalog: PublicWorkshopCatalog)?
    @ObservationIgnored private var lookupCache: (item: SteamWorkshopItem, date: ContinuousClock.Instant)?
    @ObservationIgnored private var recentPages: [(query: SteamWorkshopQuery, date: ContinuousClock.Instant, page: SteamWorkshopPage)] = []
    @ObservationIgnored private var pendingCreator: (query: SteamWorkshopQuery, task: Task<SteamWorkshopPage, Error>)?
    @ObservationIgnored private var preparedCreator: (query: SteamWorkshopQuery, date: ContinuousClock.Instant, page: SteamWorkshopPage)?
    @ObservationIgnored private var creatorRetryAfter: ContinuousClock.Instant?
    let creators: WorkshopCreatorDirectory
    var creatorRequest: WorkshopCreatorDirectory.Creator?

    private var rankedList = false
    var searchText = "" {
        didSet {
            if sort == .relevance && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sort = isBrowsingCollections ? .topRated : .trending
                rankedList = false
            }
        }
    }
    var sort: SteamWorkshopSort = .trending
    var trendingPeriod: SteamWorkshopTrendingPeriod = .oneWeek
    private(set) var requiredTags: Set<String> = ["Everyone", "Approved"]
    private(set) var excludedTags: Set<String> = []
    private(set) var showsMatureContent = false
    private(set) var remoteItems: [SteamWorkshopItem] = []
    private(set) var scope: SteamWorkshopScope = .wallpapers
    private(set) var destinationTitle: String?
    private struct Visit {
        let query: SteamWorkshopDiscoveryQuerySignature
        let title: String?
        let category: WorkshopFeed.Category?
        let selection: SteamWorkshopItem?
        let collectionRating: WallpaperContentRating?
    }

    private var collectionRating: WallpaperContentRating?
    private var restoringQuery: SteamWorkshopDiscoveryQuerySignature?
    private var backHistory: [Visit] = []
    private var forwardHistory: [Visit] = []
    var canGoBack: Bool { !backHistory.isEmpty }
    var canGoForward: Bool { !forwardHistory.isEmpty }

    private var currentVisit: Visit {
        Visit(query: querySignature, title: destinationTitle, category: openedCategory,
              selection: selectedItem, collectionRating: collectionRating)
    }
    private(set) var creatorNames: [String: String] = [:]
    private(set) var schedule = SteamWorkshopDiscoveryStore.makeSchedule([])
    private static func makeSchedule(_ topics: [WorkshopRecommendations.Topic], interests: [String] = []) -> [WorkshopFeed.Category] {
        let calendar = Calendar.current
        let today = Date()
        return WorkshopFeed.Category.schedule(month: calendar.component(.month, from: today),
                                              dayOfYear: calendar.ordinality(of: .day, in: .year, for: today) ?? 1,
                                              live: topics, interests: interests)
    }
    private var recommendationsFeed = WorkshopRecommendations()
    private var creatorCovers: [SteamWorkshopItem] = []
    @ObservationIgnored private var nextFeedUpdate: ContinuousClock.Instant?
    @ObservationIgnored private let fetchRecommendations: (@Sendable () async throws -> WorkshopRecommendations)?

    private(set) var categoryCount = 0
    private var loadingShelves = false
    private var openingReady = false

    // Popular supplies the base page, but isn't the first row on screen.
    // Keep the opening layout stable until both spotlights have settled.
    var showsInitialProgress: Bool {
        if isLoading { return items.isEmpty || (isDiscoverHome && !openingReady) }
        // A query changes before the debounced loader starts. Keep any visible
        // results, but don't present an old empty page or failure as the new one.
        guard remoteItems.isEmpty else { return false }
        let query = querySignature
        return loadedQuery != query && failedQuery != query
    }
    private var failedQuery: SteamWorkshopDiscoveryQuerySignature?
    private(set) var shelfError: String?

    var isViewingCreator: Bool {
        if case .creator = scope { return true }
        return false
    }
    var isViewingYear: Bool {
        if case .bestOf = scope { return true }
        return false
    }
    var isViewingCollection: Bool {
        if case .collection = scope { return true }
        return false
    }
    var availableSorts: [SteamWorkshopSort] {
        if usesPublicCatalog && !usesCommunityPages { return [.trending, .newest, .recentlyUpdated, .mostSubscribed] }
        var choices: [SteamWorkshopSort] = [.trending, .topRated, .newest, .recentlyUpdated]
        if !isBrowsingCollections { choices.append(.mostSubscribed) }
        if isViewingCreator { choices.removeAll { $0 == .trending } }
        if !isViewingCollection && !isViewingCreator && !querySignature.searchText.isEmpty {
            choices.insert(.relevance, at: 0)
        }
        return choices
    }

    func offersRecommendations(enabled: Bool) -> Bool {
        if usesPublicCatalog && (!usesCommunityPages || showingFeaturedFallback) { return false }
        if isBrowsingCollections { return !hasWallpaperFilters }
        return enabled && scope == .wallpapers && openedCategory == nil && querySignature.searchText.isEmpty
    }

    func order(recommendations: Bool) -> Order {
        if offersRecommendations(enabled: recommendations), !rankedList,
           sort == (isBrowsingCollections ? .topRated : .trending) { return .recommended }
        return .ranking(sort)
    }

    func selectOrder(_ order: Order) {
        switch order {
        case .recommended:
            rankedList = false
            sort = isBrowsingCollections ? .topRated : .trending
        case .ranking(let ranking):
            guard availableSorts.contains(ranking) else { return }
            rankedList = true
            sort = ranking
        }
    }

    var recommendationsTitle: String { isBrowsingCollections ? "Featured Mix" : "Recommended" }

    func orderDescription(recommendations: Bool) -> String {
        if order(recommendations: recommendations) == .recommended { return recommendationsTitle }
        let title = sortTitle(sort)
        return usesTrendingPeriod ? "\(title) · \(trendingPeriod.title)" : title
    }

    func sortTitle(_ sort: SteamWorkshopSort) -> String {
        if usesPublicCatalog && !usesCommunityPages && sort == .trending { return isViewingCollection ? "Collection Order" : "Featured" }
        if isBrowsingCollections && sort == .trending { return "Most Popular" }
        if isViewingCollection && sort == .trending { return "Collection Order" }
        if (isViewingCreator || isViewingCollection) && sort == .topRated { return "Highest Positive Rating" }
        return sort.title
    }

    @ObservationIgnored private var memberCache: (scope: SteamWorkshopScope, date: ContinuousClock.Instant, items: [SteamWorkshopItem])?

    private var needsMemberList: Bool {
        guard isViewingCollection || isViewingCreator else { return false }
        if case .collection(let id) = scope, WorkshopSet.definition(id)?.hasUnlistedPage == true { return true }
        return hasWallpaperFilters || !querySignature.searchText.isEmpty
            || sort != (isViewingCreator ? .recentlyUpdated : .trending)
    }

    var usesTrendingPeriod: Bool { (!usesPublicCatalog || usesCommunityPages) && sort == .trending && !isViewingCollection && !isViewingCreator }
    var isBrowsingCollections: Bool { scope == .collections }
    var hasMoreShelves: Bool {
        showsRecommendations && shelfQuery == querySignature && categoryCount < schedule.count
    }

    private var shelfQuery: SteamWorkshopDiscoveryQuerySignature?
    private var cachedShelves: [WorkshopFeed.Category: (date: ContinuousClock.Instant, page: SteamWorkshopPage)] = [:]

    private func isFresh(_ category: WorkshopFeed.Category) -> Bool {
        guard let cached = cachedShelves[category] else { return false }
        return cached.date.duration(to: .now) < .seconds(120)
    }

    var shelfPages: [WorkshopFeed.Category: [SteamWorkshopItem]] {
        guard showsRecommendations, shelfQuery == querySignature else { return [:] }
        return cachedShelves.filter { $0.key != .popular }.mapValues { $0.page.items }
    }

    private func clearShelves() {
        openingReady = false
        shelfQuery = nil
        categoryCount = 0
        loadingShelves = false
        shelfError = nil
        creatorNames = [:]
        creatorCovers = []
        cachedShelves = [:]
    }

    private(set) var openedCategory: WorkshopFeed.Category?
    private var loadedQuery: SteamWorkshopDiscoveryQuerySignature?
    let titleIndex = WallpaperTitleIndex()
    private var recent: [SteamWorkshopItem] = []
    private var translationScope: SteamWorkshopDiscoveryQuerySignature?

    private(set) var total = 0
    private(set) var nextCursor: String?
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var errorMessage: String?
    private(set) var refreshRevision = 0
    @ObservationIgnored private var requestedRefresh: SteamWorkshopDiscoveryQuerySignature?
    var selectedItem: SteamWorkshopItem?

    @ObservationIgnored private var keyRevision: Int?
    @ObservationIgnored private let client: SteamWorkshopAPIClient
    @ObservationIgnored private var requestGeneration = UUID()
    @ObservationIgnored private var consumedCursors = Set<String>()

    @ObservationIgnored private let translate: WallpaperTitleIndex.Translate

    init(client: SteamWorkshopAPIClient = SteamWorkshopAPIClient(),
         fetchRecommendations: (@Sendable () async throws -> WorkshopRecommendations)? = nil,
         translate: @escaping WallpaperTitleIndex.Translate = WallpaperTranslationRequest.onDevice) {
        self.client = client
        self.creators = WorkshopCreatorDirectory(client: client)
        self.fetchRecommendations = fetchRecommendations
        self.translate = translate
    }

    var querySignature: SteamWorkshopDiscoveryQuerySignature {
        SteamWorkshopDiscoveryQuerySignature(
            searchText: searchText.trimmingCharacters(in: .whitespacesAndNewlines),
            sort: sort,
            trendingPeriod: trendingPeriod,
            requiredTags: requiredTags.sorted(),
            excludedTags: excludedTags.sorted(),
            showsMatureContent: showsMatureContent, scope: scope, rankedList: rankedList
        )
    }

    var isDiscoverHome: Bool {
        scope == .wallpapers && openedCategory == nil && !rankedList && sort == .trending
            && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var showsRecommendations: Bool {
        isDiscoverHome && loadedQuery == querySignature
    }

    var hasWallpaperFilters: Bool {
        !excludedTags.isEmpty || requiredTags != (showsMatureContent ? [] : ["Everyone"])
    }

    var translatedMatches: [SteamWorkshopItem] {
        let query = querySignature
        guard lookupID == nil, !query.searchText.isEmpty, loadedQuery == query, titleIndex.configuration != nil,
              translationScope == query.filterScope else { return [] }
        let remoteIDs = Set(remoteItems.map(\.id))
        return recent.filter { item in
            !remoteIDs.contains(item.id) &&
                titleIndex.translations[item.title]?.localizedStandardContains(query.searchText) == true
        }
    }

    var items: [SteamWorkshopItem] {
        let pages = shelfPages
        if !pages.isEmpty {
            var seen = Set(remoteItems.map(\.id))
            return remoteItems + schedule.filter { $0 != .collections }.flatMap { pages[$0] ?? [] }
                .filter { seen.insert($0.id).inserted }
        }
        let extra = translatedMatches
        return extra.isEmpty ? remoteItems : extra + remoteItems
    }

    // A Workshop collection may itself contain collections. These tiles
    // open a new page and must never become inspector or playback targets.
    var inspectableItems: [SteamWorkshopItem] {
        if isBrowsingCollections { return [] }
        return isViewingCollection || lookupID != nil ? items.filter { !$0.isCollection } : items
    }

    var selectedIndex: Int? {
        guard let id = selectedItem?.id else { return nil }
        return inspectableItems.firstIndex { $0.id == id }
    }

    func neighbor(_ offset: Int) -> SteamWorkshopItem? {
        guard let id = selectedItem?.id else { return nil }
        let results = inspectableItems
        guard let selectedIndex = results.firstIndex(where: { $0.id == id }) else { return nil }
        let index = selectedIndex + offset
        return results.indices.contains(index) ? results[index] : nil
    }

    // Keep a bounded, session-only set of already fetched titles. Steam still
    // receives exactly the typed query and owns pagination and result totals.
    func configureTranslation(_ configuration: WallpaperTitleIndex.Configuration?) {
        guard configuration != titleIndex.configuration else { return }
        if configuration == nil { recent = []; translationScope = nil }
        indexTitles(configuration)
        reconcileSelection()
    }

    @discardableResult
    private func indexTitles(_ configuration: WallpaperTitleIndex.Configuration?) -> Task<Void, Never>? {
        if configuration != nil, let scope = loadedQuery?.filterScope {
            if scope != translationScope { recent = [] }
            translationScope = scope
            var ids = Set<String>()
            let candidates = Array(items.suffix(120)) + recent
            recent = Array(candidates.filter { ids.insert($0.id).inserted }.prefix(120))
        }
        return titleIndex.update(titles: recent.map(\.title), configuration: configuration,
                                 translate: translate, onChange: {})
    }

    private func reconcileSelection() {
        guard let selection = selectedItem else { return }
        let candidates = selection.isCollection && showsRecommendations ? shelfPages[.collections] ?? [] : items
        selectedItem = candidates.first { $0.id == selection.id && $0.isCollection == selection.isCollection }
    }

    @discardableResult
    func install(_ page: SteamWorkshopPage, for query: SteamWorkshopDiscoveryQuerySignature,
                 loadingRecommendations: Bool = false) -> Task<Void, Never>? {
        guard query == querySignature else { return nil }
        loadedQuery = query
        failedQuery = nil
        errorMessage = nil
        isLoading = loadingRecommendations
        consumedCursors.removeAll()
        remoteItems = contentSafeItems(from: page.items)
        total = page.total
        nextCursor = page.nextCursor
        let job = indexTitles(titleIndex.configuration)
        // A restored selection may live on a later page or an unloaded shelf.
        // Preserve its preview through the initial page request only.
        if restoringQuery != query { reconcileSelection() }
        restoringQuery = nil
        return job
    }

    var canLoadMore: Bool {
        nextCursor != nil && !isLoading && !isLoadingMore
    }

    var activeFilterCount: Int {
        requiredTags.count + excludedTags.count
    }

    func openCategory(_ category: WorkshopFeed.Category?) {
        navigate(to: category == .collections ? .collections : .wallpapers,
                 title: category?.rawValue, category: category)
    }

    func openCreator(id: String, name: String) {
        navigate(to: .creator(id), title: name)
    }

    // One speculative page per window, separate from actual navigation history.
    // The request survives the inspector disappearing when the user clicks it.
    func prepareCreator(id: String, apiKey: String) async -> [SteamWorkshopItem] {
        guard !Task.isCancelled, WorkshopLinks(id) != nil, scope != .creator(id),
              creatorRetryAfter.map({ $0 <= .now }) != false else { return [] }
        let request = SteamWorkshopQuery(sort: .recentlyUpdated, trendingPeriod: trendingPeriod,
                                         requiredTags: showsMatureContent ? [] : ["Everyone"], scope: .creator(id))
        guard cachedPage(for: request) == nil, pendingCreator?.query != request else { return [] }
        pendingCreator?.task.cancel()
        let task = Task(priority: .utility) { [client] in
            try await client.query(request, apiKey: apiKey)
        }
        pendingCreator = (request, task)
        let result = await task.result
        guard pendingCreator?.task == task, !task.isCancelled else { return [] }
        pendingCreator = nil
        guard case .success(let page) = result else {
            creatorRetryAfter = .now.advanced(by: .seconds(60))
            return []
        }
        preparedCreator = (request, .now, page)
        return page.items.filter { $0.isVisible(showsMatureContent: showsMatureContent) }
    }

    private func clearCreatorPreview() {
        pendingCreator?.task.cancel()
        pendingCreator = nil
        preparedCreator = nil
    }

    func showWallpaperBrowser() {
        if isBrowsingCollections || isViewingCollection || isViewingYear { openCategory(nil) }
    }

    func openCollections() { openCategory(.collections) }

    func openCollection(_ item: SteamWorkshopItem) {
        guard item.isCollection, item.isVisible(showsMatureContent: showsMatureContent) else { return }
        let destination = item.collectionYear.map(SteamWorkshopScope.bestOf) ?? .collection(item.id)
        navigate(to: destination, title: item.title, collectionRating: item.contentRating)
    }

    func goBack() {
        guard let previous = backHistory.popLast() else { return }
        forwardHistory.append(currentVisit)
        restore(previous)
    }

    func goForward() {
        guard let next = forwardHistory.popLast() else { return }
        backHistory.append(currentVisit)
        restore(next)
    }

    private func navigate(to next: SteamWorkshopScope, title: String?, category: WorkshopFeed.Category? = nil,
                          collectionRating: WallpaperContentRating? = nil) {
        let previous = currentVisit
        // Show All continues the filtered shelf. Other destinations start fresh.
        if category == nil || next != .wallpapers || !showsRecommendations { clearFilters() }
        if next == .wallpapers && category == nil { requiredTags.insert("Approved") }
        var query = (category ?? .popular).query(in: querySignature)
        if usesPublicCatalog && !usesCommunityPages && next != .collections { query.sort = .trending }
        if case .creator = next { query.sort = .recentlyUpdated }
        if case .bestOf = next {
            query.sort = .topRated
            query.excludedTags = ["Anime", "MMD", "Unspecified"]
        }
        let target = SteamWorkshopDiscoveryQuerySignature(
            searchText: query.searchText, sort: query.sort, trendingPeriod: query.trendingPeriod,
            requiredTags: query.requiredTags.sorted(), excludedTags: query.excludedTags.sorted(),
            showsMatureContent: showsMatureContent, scope: next)
        if previous.query != target || previous.category != category {
            if backHistory.count >= 50 { backHistory.removeFirst() }
            backHistory.append(previous)
            forwardHistory.removeAll()
        }
        restore(Visit(query: target, title: title, category: category, selection: nil,
                      collectionRating: collectionRating))
    }

    private func restore(_ visit: Visit) {
        requestGeneration = UUID()
        openedCategory = visit.category
        destinationTitle = visit.title
        scope = visit.query.scope
        collectionRating = visit.collectionRating
        searchText = visit.query.searchText
        sort = visit.query.sort
        rankedList = visit.query.rankedList
        trendingPeriod = visit.query.trendingPeriod
        requiredTags = Set(visit.query.requiredTags)
        excludedTags = Set(visit.query.excludedTags)
        restoringQuery = visit.selection == nil ? nil : visit.query
        selectedItem = visit.selection
        remoteItems = []
        loadedQuery = nil
        nextCursor = nil
        total = 0
        failedQuery = nil
        errorMessage = nil
        loadingShelves = false
        isLoadingMore = false
        isLoading = true
        // Install a warm profile in the navigation transaction itself, before
        // SwiftUI schedules the loader or paints an empty grid.
        if isViewingCreator, !needsMemberList, visit.selection == nil,
           let page = cachedPage(for: makeQuery(cursor: "*")) {
            install(page, for: visit.query)
        }
        requestRefresh()
    }

    private func clearHistory() {
        restoringQuery = nil
        backHistory.removeAll()
        forwardHistory.removeAll()
    }

    @ObservationIgnored private var rankedRevision: WorkshopLibraryInterests.Revision?
    @ObservationIgnored private var rankedTopics: [String] = []
    @ObservationIgnored private var rankedCatalog: [String] = []

    private func updateRecommendations(force: Bool, generation: UUID,
                                       projects: [WallpaperProject], revision: WorkshopLibraryInterests.Revision?) async {
        var feed = recommendationsFeed
        if let fetchRecommendations, force || nextFeedUpdate.map({ $0 <= .now }) != false {
            let fresh = try? await fetchRecommendations()
            guard generation == requestGeneration, !Task.isCancelled else { return }
            nextFeedUpdate = .now.advanced(by: .seconds(fresh == nil ? 900 : 21_600))
            if let fresh { feed = fresh }
        }
        let topics = feed.topics
        let catalog = topics.map(\.keyword)
        if let revision, rankedRevision != revision || rankedCatalog != catalog {
            let worker = Task.detached(priority: .utility) {
                WorkshopLibraryInterests.ranked(projects: projects, revision: revision, topics: topics)
            }
            let result = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
            guard generation == requestGeneration, !Task.isCancelled else { return }
            rankedTopics = result
            rankedRevision = revision
            rankedCatalog = catalog
        } else if revision == nil {
            rankedRevision = nil
            rankedTopics = []
        }
        let updated = Self.makeSchedule(topics, interests: rankedTopics)
        if feed != recommendationsFeed || schedule != updated {
            clearShelves()
            schedule = updated
            recommendationsFeed = feed
        }
    }

    var lookupID: String? {
        guard scope == .wallpapers || scope == .collections else { return nil }
        return WorkshopLinks.lookupID(searchText)
    }

    private func publicPage(query: SteamWorkshopDiscoveryQuerySignature, recommendations: Bool,
                            force: Bool, generation: UUID) async throws -> SteamWorkshopPage {
        let source: [SteamWorkshopItem]
        if let id = lookupID {
            let item: SteamWorkshopItem
            if !force, let cached = lookupCache, cached.item.id == id, cached.date.duration(to: .now) < .seconds(120) {
                item = cached.item
            } else {
                item = try await client.publicLookup(id: id)
                guard generation == requestGeneration, !Task.isCancelled else { throw CancellationError() }
                lookupCache = (item, .now)
            }
            // A direct set link can be pasted on the wallpaper grid. Wallpaper
            // feature tags (including Approved) don't describe the parent set.
            let items = item.isCollection
                ? [item].filter { $0.isVisible(showsMatureContent: query.showsMatureContent) }
                : query.filterScope.refinedItems([item]).filter { _ in !isBrowsingCollections }
            return SteamWorkshopPage(items: items, total: items.count, nextCursor: nil)
        }
        if case .collection(let id) = query.scope {
            if !force, let cache = publicCache, cache.recommendations == recommendations,
               cache.date.duration(to: .now) < .seconds(120),
               let parent = cache.catalog.collections.first(where: { $0.id == id }),
               parent.isVisible(showsMatureContent: query.showsMatureContent),
               cache.catalog.resolvedSets.contains(id) {
                source = cache.catalog.items(in: query.scope)
            } else if !force, let cache = memberCache, cache.scope == query.scope, cache.date.duration(to: .now) < .seconds(120) {
                source = cache.items
            } else {
                let result = try await client.publicCatalog(feed: WorkshopRecommendations(), collectionID: id,
                                                            showsMatureContent: query.showsMatureContent)
                guard generation == requestGeneration, !Task.isCancelled else { throw CancellationError() }
                guard let parent = result.collections.first, parent.isVisible(showsMatureContent: query.showsMatureContent)
                else { throw SteamWorkshopAPIError.itemUnavailable }
                source = result.items(in: query.scope)
                memberCache = (query.scope, .now, source)
            }
        } else if !force, let cache = publicCache, cache.recommendations == recommendations,
                  cache.date.duration(to: .now) < .seconds(21_600) {
            source = cache.catalog.items(in: query.scope)
        } else {
            if recommendations {
                await updateRecommendations(force: force, generation: generation, projects: [], revision: nil)
            }
            guard generation == requestGeneration, !Task.isCancelled else { throw CancellationError() }
            let catalog = try await client.publicCatalog(feed: recommendations ? recommendationsFeed : WorkshopRecommendations())
            guard generation == requestGeneration, !Task.isCancelled else { throw CancellationError() }
            guard !catalog.wallpapers.isEmpty || !catalog.collections.isEmpty else { throw SteamWorkshopAPIError.itemUnavailable }
            publicCache = (recommendations, .now, catalog)
            source = catalog.items(in: query.scope)
        }
        let items = query.refinedItems(source, searchTags: true)
        return SteamWorkshopPage(items: items, total: items.count, nextCursor: nil)
    }

    func refresh(apiKey: String?, communityPages: Bool = false, recommendations: Bool = false, force: Bool = false,
                 projects: [WallpaperProject] = [], revision: WorkshopLibraryInterests.Revision? = nil) async {
        if usesPublicCatalog != (apiKey == nil) {
            recentPages = []
            clearShelves()
            if apiKey == nil {
                clearCreatorPreview()
                creators.clear()
            }
        }
        usesPublicCatalog = apiKey == nil
        usesCommunityPages = usesPublicCatalog && communityPages && (scope == .wallpapers || scope == .collections || isViewingYear) && lookupID == nil
        showingFeaturedFallback = false
        if usesPublicCatalog && !availableSorts.contains(sort) { sort = .trending }
        let query = querySignature
        let generation = UUID()
        requestGeneration = generation
        if force {
            memberCache = nil
            clearCreatorPreview()
        }
        if !recommendations || force || (usesPublicCatalog && !communityPages) { clearShelves() }
        if isDiscoverHome && (shelfQuery != query || !isFresh(.popular)) { openingReady = false }
        loadingShelves = false
        isLoading = true
        isLoadingMore = false
        failedQuery = nil
        errorMessage = nil
        defer {
            if requestGeneration == generation {
                isLoading = false
            }
        }

        let mixSets = isBrowsingCollections && order(recommendations: recommendations) == .recommended
        // Show All should keep the exact mixed shelf, including its Steam cursor.
        // Explicit rankings must still start from a plain Steam response.
        if mixSets, query.searchText.isEmpty, isFresh(.collections),
           shelfQuery?.showsMatureContent == query.showsMatureContent,
           let cached = cachedShelves[.collections] {
            install(cached.page, for: query)
            return
        }

        do {
            if usesCommunityPages {
                let request = makeQuery(cursor: "*")
                let page: SteamWorkshopPage
                if !force, let cached = cachedPage(for: request) {
                    page = cached
                } else {
                    do {
                        let result = try await client.communityPage(request)
                        guard generation == requestGeneration, !Task.isCancelled, query == querySignature else { return }
                        remember(result, for: request)
                        page = result
                    } catch {
                        guard generation == requestGeneration, !Task.isCancelled, query == querySignature else { return }
                        if isViewingYear || error as? SteamWorkshopAPIError == .rateLimited { throw error }
                        showingFeaturedFallback = true
                        clearShelves()
                        page = try await publicPage(query: query, recommendations: recommendations, force: force, generation: generation)
                    }
                }
                if recommendations && (isDiscoverHome || mixSets) && !showingFeaturedFallback {
                    await updateRecommendations(force: force, generation: generation, projects: projects, revision: revision)
                }
                await display(page, for: query, generation: generation, apiKey: nil,
                              recommendations: recommendations && !showingFeaturedFallback, force: force)
                return
            }
            guard let apiKey, lookupID == nil else {
                let page = try await publicPage(query: query, recommendations: recommendations, force: force, generation: generation)
                guard generation == requestGeneration, !Task.isCancelled, query == querySignature else { return }
                install(page, for: query)
                return
            }
            let request = makeQuery(cursor: "*")
            let page: SteamWorkshopPage
            if needsMemberList {
                let source: [SteamWorkshopItem]
                if let cache = memberCache, cache.scope == query.scope, cache.date.duration(to: .now) < .seconds(120) {
                    source = cache.items
                } else {
                    let items = try await client.refinementItems(scope: query.scope, apiKey: apiKey)
                    guard requestGeneration == generation, !Task.isCancelled, query == querySignature else { return }
                    source = contentSafeItems(from: items)
                    memberCache = (query.scope, .now, source)
                }
                let matches = query.refinedItems(source)
                page = SteamWorkshopPage(items: matches, total: matches.count, nextCursor: nil)
            } else if !force, !isBrowsingCollections, let scope = shelfQuery, scope.showsMatureContent == query.showsMatureContent,
               let category = schedule.first(where: { $0.query(in: scope) == request }),
               let cached = cachedShelves[category], cached.date.duration(to: .now) < .seconds(120) {
                page = cached.page
                if recommendations && isDiscoverHome {
                    await updateRecommendations(force: false, generation: generation, projects: projects, revision: revision)
                }
            } else if recommendations && (isDiscoverHome || mixSets) {
                async let popular = client.query(request, apiKey: apiKey)
                await updateRecommendations(force: force, generation: generation, projects: projects, revision: revision)
                page = try await popular
            } else if !force, let cached = cachedPage(for: request) {
                page = cached
                if let preparedCreator, preparedCreator.query == request {
                    remember(page, for: request, date: preparedCreator.date)
                    self.preparedCreator = nil
                }
            } else {
                if let pending = pendingCreator, pending.query == request {
                    pendingCreator = nil
                    page = try await withTaskCancellationHandler {
                        try await pending.task.value
                    } onCancel: {
                        pending.task.cancel()
                    }
                } else {
                    page = try await client.query(request, apiKey: apiKey)
                }
                guard generation == requestGeneration, !Task.isCancelled, query == querySignature else { return }
                // Back/forward and repeated searches should not incur another round trip.
                remember(page, for: request)
            }
            await display(page, for: query, generation: generation, apiKey: apiKey,
                          recommendations: recommendations, force: force)
        } catch is CancellationError {
            return
        } catch {
            guard requestGeneration == generation, !Task.isCancelled, query == querySignature else { return }
            remoteItems = []
            loadedQuery = nil
            selectedItem = nil
            total = 0
            nextCursor = nil
            failedQuery = query
            errorMessage = error.localizedDescription
        }
    }

    private func display(_ page: SteamWorkshopPage, for query: SteamWorkshopDiscoveryQuerySignature,
                         generation: UUID, apiKey: String?, recommendations: Bool, force: Bool) async {
        guard requestGeneration == generation, !Task.isCancelled, query == querySignature else { return }
        var page = page
        if isBrowsingCollections && order(recommendations: recommendations) == .recommended {
            let feed = recommendations ? recommendationsFeed : WorkshopRecommendations()
            let picks = try? await client.recommendedCollections(feed, apiKey: apiKey,
                                                                 showsMatureContent: query.showsMatureContent)
            guard requestGeneration == generation, !Task.isCancelled, query == querySignature else { return }
            page = WorkshopSet.mixed(picks ?? [], into: page, showsMatureContent: query.showsMatureContent,
                                     searchText: query.searchText)
        }
        install(page, for: query, loadingRecommendations: recommendations && isDiscoverHome)
        guard recommendations, showsRecommendations else { return }
        if shelfQuery != query || !isFresh(.popular) {
            clearShelves()
            shelfQuery = query
        }
        if force || !isFresh(.popular) {
            cachedShelves[.popular] = (.now, SteamWorkshopPage(items: remoteItems, total: total,
                                                               nextCursor: nextCursor))
        }
        async let creators: Void = loadFeaturedCreators(apiKey: apiKey, generation: generation)
        await loadShelfBatch(apiKey: apiKey, initial: true)
        await creators
        guard generation == requestGeneration, !Task.isCancelled, query == querySignature else { return }
        openingReady = true
    }

    // Keep requests proportional to visible shelves and retain the first pages
    // while drilling into a category. Offscreen batches never start on launch.
    func loadShelfBatch(apiKey: String?, initial: Bool = false) async {
        guard showsRecommendations, let query = shelfQuery, query == querySignature,
              !loadingShelves, initial || hasMoreShelves else { return }
        let generation = requestGeneration
        loadingShelves = true
        shelfError = nil
        defer { if generation == requestGeneration { loadingShelves = false } }
        let start = initial ? 0 : categoryCount
        let end = min(schedule.count, start + 4)
        let categories = schedule[start..<end].filter { category in
            guard category != .popular, !isFresh(category) else { return false }
            // Collection tags describe the collection, not its member wallpapers.
            if category == .collections {
                return excludedTags.isEmpty && requiredTags.subtracting(["Approved"]) == (showsMatureContent ? [] : ["Everyone"])
            }
            let request = category.query(in: query)
            return request.requiredTags.isDisjoint(with: request.excludedTags)
        }

        do {
            // Publish each batch together. Moving the lazy loading indicator
            // offscreen mid-batch can cancel the task that requested it.
            let pages = try await withThrowingTaskGroup(
                of: (WorkshopFeed.Category, SteamWorkshopPage?).self
            ) { group in
                for category in categories {
                    group.addTask { [client, recommendationsFeed] in
                        do {
                            let request = category.query(in: query)
                            func listing() async throws -> SteamWorkshopPage {
                                if let apiKey { return try await client.query(request, apiKey: apiKey) }
                                return try await client.communityPage(request)
                            }
                            guard category == .collections else { return (category, try await listing()) }
                            async let picks = try? client.recommendedCollections(recommendationsFeed, apiKey: apiKey,
                                showsMatureContent: query.showsMatureContent)
                            let page = try await listing()
                            return (category, WorkshopSet.mixed(await picks ?? [], into: page,
                                                                showsMatureContent: query.showsMatureContent))
                        } catch let error as SteamWorkshopAPIError where
                            [.rateLimited, .accessDenied, .invalidAPIKey].contains(error) {
                            throw error
                        } catch {
                            // One unavailable category should not hide its siblings.
                            return (category, nil)
                        }
                    }
                }
                var pages = [WorkshopFeed.Category: SteamWorkshopPage]()
                for try await (category, page) in group {
                    guard generation == requestGeneration, !Task.isCancelled,
                          query == querySignature else { throw CancellationError() }
                    guard let page else { continue }
                    let safe = SteamWorkshopPage(items: contentSafeItems(from: page.items),
                                                 total: page.total, nextCursor: page.nextCursor)
                    pages[category] = safe
                }
                if pages.isEmpty && !categories.isEmpty { throw SteamWorkshopAPIError.invalidResponse }
                return pages
            }
            guard generation == requestGeneration, !Task.isCancelled, query == querySignature else { return }
            for (category, page) in pages {
                cachedShelves[category] = (.now, page)
            }
            categoryCount = max(categoryCount, end)
            indexTitles(titleIndex.configuration)
        } catch {
            guard generation == requestGeneration, !Task.isCancelled, query == querySignature else { return }
            shelfError = "Couldn’t load more categories."
        }
    }

    private func loadFeaturedCreators(apiKey: String?, generation: UUID) async {
        guard let apiKey else { return }
        if creatorNames.isEmpty, !recommendationsFeed.creators.isEmpty,
           let covers = try? await client.recommendedCreators(recommendationsFeed, apiKey: apiKey) {
            guard generation == requestGeneration, !Task.isCancelled, showsRecommendations else { return }
            creatorCovers = querySignature.refinedItems(covers)
        }
        let ids = featuredCreators.map(\.creatorID)
        guard !ids.isEmpty, creatorNames.isEmpty, !Task.isCancelled,
              let names = try? await client.creatorNames(for: ids, apiKey: apiKey),
              generation == requestGeneration, !Task.isCancelled, showsRecommendations else { return }
        creators.rememberFeatured(names)
        creatorNames = names
    }

    var featuredCreators: [SteamWorkshopItem] {
        if !creatorCovers.isEmpty { return creatorCovers }
        var seen = Set<String>()
        return Array(remoteItems.filter {
            !$0.creatorID.isEmpty && $0.creatorID != "0" && seen.insert($0.creatorID).inserted
        }.prefix(12))
    }

    private func cachedPage(for request: SteamWorkshopQuery) -> SteamWorkshopPage? {
        if let preparedCreator, preparedCreator.query == request,
           preparedCreator.date.duration(to: .now) < .seconds(120) { return preparedCreator.page }
        return recentPages.first {
            $0.query == request && $0.date.duration(to: .now) < .seconds(120)
        }?.page
    }

    private func remember(_ page: SteamWorkshopPage, for request: SteamWorkshopQuery, date: ContinuousClock.Instant = .now) {
        recentPages.removeAll { $0.query == request }
        recentPages.insert((request, date, page), at: 0)
        if recentPages.count > 8 { recentPages.removeLast() }
    }

    func loadMore(apiKey: String?) async {
        guard (apiKey != nil && !usesPublicCatalog) || (apiKey == nil && usesCommunityPages) else { return }
        guard !Task.isCancelled, canLoadMore,
              let loadedQuery, loadedQuery == querySignature else { return }
        let generation = requestGeneration
        var cursor = nextCursor
        var visited = Set<String>()
        isLoadingMore = true
        failedQuery = nil
        errorMessage = nil
        defer {
            if requestGeneration == generation {
                isLoadingMore = false
                if !Task.isCancelled, loadedQuery == querySignature {
                    consumedCursors.formUnion(visited)
                    nextCursor = cursor
                }
            }
        }

        do {
            var knownIDs = Set(remoteItems.map(\.id))
            // Skip filtered and overlapping pages without waiting for a layout
            // change. Pause if Steam keeps advancing without adding any cards.
            while let current = cursor, visited.count < 5 {
                let request = makeQuery(cursor: current)
                let page: SteamWorkshopPage
                if let apiKey { page = try await client.query(request, apiKey: apiKey) }
                else { page = try await client.communityPage(request) }
                guard requestGeneration == generation, !Task.isCancelled, loadedQuery == querySignature else { return }
                visited.insert(current)
                cursor = page.nextCursor.flatMap { visited.contains($0) || consumedCursors.contains($0) ? nil : $0 }

                let newItems = contentSafeItems(from: page.items)
                    .filter { knownIDs.insert($0.id).inserted }
                total = max(total, page.total, remoteItems.count + newItems.count)
                if !newItems.isEmpty {
                    remoteItems.append(contentsOf: newItems)
                    indexTitles(titleIndex.configuration)
                    return
                }
            }
            if cursor != nil {
                errorMessage = "No new matches in the last five pages."
            }
        } catch is CancellationError {
            return
        } catch {
            guard requestGeneration == generation, loadedQuery == querySignature, !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    func clearFilters() {
        requiredTags = showsMatureContent ? [] : ["Everyone"]
        excludedTags.removeAll()
    }

    func filterState(for tag: String) -> SidebarFilterSelectionState {
        if requiredTags.contains(tag) { return .included }
        if excludedTags.contains(tag) { return .excluded }
        return .any
    }

    func setFilterState(_ state: SidebarFilterSelectionState, for tag: String) {
        if !showsMatureContent, isAgeRatingTag(tag) {
            if tag.localizedCaseInsensitiveCompare("Everyone") == .orderedSame {
                requiredTags.insert("Everyone")
                excludedTags.remove("Everyone")
            }
            return
        }
        requiredTags.remove(tag)
        excludedTags.remove(tag)
        switch state {
        case .any:
            break
        case .included:
            requiredTags.insert(tag)
        case .excluded:
            excludedTags.insert(tag)
        }
    }

    func cycleFilterState(for tag: String) {
        setFilterState(filterState(for: tag).next, for: tag)
    }

    func resolutionCategoryState(
        _ category: SidebarResolutionCategory
    ) -> SidebarFilterAggregateState {
        SidebarFilterAggregateState(
            category.options(for: .discover).compactMap(\.workshopTag).map(filterState)
        )
    }

    func setResolutionCategoryState(
        _ state: SidebarFilterSelectionState,
        for category: SidebarResolutionCategory
    ) {
        for tag in category.options(for: .discover).compactMap(\.workshopTag) {
            setFilterState(state, for: tag)
        }
    }

    func requestRefresh() {
        requestedRefresh = querySignature
        refreshRevision &+= 1
    }

    // Only an explicit reload bypasses cached results. A later search or
    // periodic recommendations update should keep using the normal cache.
    func consumeRefreshRequest() -> Bool {
        defer { requestedRefresh = nil }
        return requestedRefresh == querySignature
    }

    /// The app-wide safety preference owns the default rating constraint. When
    /// disabled, Discover remains Everyone-only even after Clear Filters; when
    /// enabled, the enforced default is removed and the user may refine any
    /// rating normally in the Discover sidebar.
    func setShowsMatureContent(_ showsMatureContent: Bool) {
        guard self.showsMatureContent != showsMatureContent else { return }
        clearCreatorPreview()
        memberCache = nil
        recentPages = []
        clearShelves()
        clearHistory()
        requestGeneration = UUID()
        isLoadingMore = false
        self.showsMatureContent = showsMatureContent
        clearTranslationHistory()
        if showsMatureContent {
            requiredTags.remove("Everyone")
        } else {
            requiredTags = requiredTags.filter {
                $0.localizedCaseInsensitiveCompare("Questionable") != .orderedSame
                    && $0.localizedCaseInsensitiveCompare("Mature") != .orderedSame
            }
            excludedTags = excludedTags.filter {
                $0.localizedCaseInsensitiveCompare("Everyone") != .orderedSame
                    && $0.localizedCaseInsensitiveCompare("Questionable") != .orderedSame
                    && $0.localizedCaseInsensitiveCompare("Mature") != .orderedSame
            }
            requiredTags.insert("Everyone")
            if selectedItem?.isVisible(showsMatureContent: showsMatureContent) == false {
                selectedItem = nil
            }
            if (isViewingCollection || isViewingYear) && collectionRating != .everyone {
                openCollections()
                clearHistory()
            } else {
                remoteItems = contentSafeItems(from: remoteItems)
            }
        }
    }

    private func clearTranslationHistory() {
        recent = []
        translationScope = nil
        titleIndex.update(titles: [], configuration: titleIndex.configuration, translate: translate, onChange: {})
    }

    func updateCredentialRevision(_ revision: Int, stayingPublic: Bool = false) {
        defer { keyRevision = revision }
        if let keyRevision, keyRevision != revision {
            // Guest and Steam share public metadata. Keep the page, including
            // a selection reached through infinite scrolling, across sign-in.
            if stayingPublic && usesPublicCatalog { restoringQuery = querySignature }
            else { clear() }
        }
    }

    func clear() {
        clearCreatorPreview()
        creatorRetryAfter = nil
        creators.clear()
        creatorRequest = nil
        memberCache = nil
        publicCache = nil
        lookupCache = nil
        recentPages = []
        requestGeneration = UUID()
        clearShelves()
        openedCategory = nil
        rankedList = false
        if isBrowsingCollections { clearFilters() }
        scope = .wallpapers
        collectionRating = nil
        destinationTitle = nil
        clearHistory()
        remoteItems = []
        loadedQuery = nil
        clearTranslationHistory()
        total = 0
        nextCursor = nil
        isLoading = false
        isLoadingMore = false
        failedQuery = nil
        errorMessage = nil
        refreshRevision = 0
        requestedRefresh = nil
        selectedItem = nil
    }

    private func makeQuery(cursor: String) -> SteamWorkshopQuery {
        SteamWorkshopQuery(
            searchText: searchText,
            sort: sort,
            trendingPeriod: trendingPeriod,
            requiredTags: isViewingCollection ? [] : requiredTags,
            excludedTags: excludedTags,
            cursor: cursor,
            pageSize: 30, scope: scope
        )
    }

    private func isAgeRatingTag(_ tag: String) -> Bool {
        ["Everyone", "Questionable", "Mature"].contains {
            tag.localizedCaseInsensitiveCompare($0) == .orderedSame
        }
    }

    private func contentSafeItems(from candidates: [SteamWorkshopItem]) -> [SteamWorkshopItem] {
        var seen = Set<String>()
        let approvedOnly = (scope == .wallpapers || isViewingYear) && requiredTags.contains("Approved")
        return candidates.filter { item in
            (!approvedOnly || item.isCollection || item.isWorkshopApproved)
                && (item.isVisible(showsMatureContent: showsMatureContent))
                && seen.insert(item.id).inserted
        }
    }
}
