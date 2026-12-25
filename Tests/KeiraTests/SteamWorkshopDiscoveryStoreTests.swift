import XCTest
@testable import Keira

@MainActor
final class SteamWorkshopDiscoveryStoreTests: XCTestCase {
    func testTileSizingIsLimitedToUnsignedSteamPreviews() throws {
        let original = try XCTUnwrap(URL(string: "https://images.steamusercontent.com/ugc/123/hash/"))
        let sized = SteamWorkshopPreviewImages.tileURL(original)
        XCTAssertEqual(sized.host, original.host)
        XCTAssertEqual(sized.path, original.path)
        XCTAssertTrue(sized.query?.contains("imw=400") == true)
        for raw in [original.absoluteString + "?signature=test", "https://example.org/ugc/123/hash/"] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertEqual(SteamWorkshopPreviewImages.tileURL(url), url)
        }
    }

    func testPendingSearchKeepsResultsAndDoesNotShowAnEmptyPageFromAnotherQuery() {
        let store = SteamWorkshopDiscoveryStore()
        let empty = SteamWorkshopPage(items: [], total: 0, nextCursor: nil)
        XCTAssertTrue(store.showsInitialProgress)
        store.install(empty, for: store.querySignature)
        XCTAssertFalse(store.showsInitialProgress)

        store.searchText = "night"
        XCTAssertTrue(store.showsInitialProgress)
        let match = item("3", "Night", tags: ["Approved"])
        store.install(.init(items: [match], total: 1, nextCursor: nil), for: store.querySignature)
        store.selectedItem = match
        store.searchText = "day"
        XCTAssertFalse(store.showsInitialProgress)
        XCTAssertEqual(store.items, [match])
        XCTAssertEqual(store.selectedItem, match)

        store.install(empty, for: store.querySignature)
        XCTAssertFalse(store.showsInitialProgress)
        store.clearFilters()
        XCTAssertTrue(store.showsInitialProgress)
        XCTAssertEqual(store.searchText, "day")
        XCTAssertFalse(store.hasWallpaperFilters)
        XCTAssertEqual(store.requiredTags, ["Everyone"])
    }

    func testInitialFailureIsVisibleUntilSearchChangesAndRetryReplacesIt() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkshopFeedFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let store = SteamWorkshopDiscoveryStore(client: .init(session: session))
        store.searchText = "coast"
        await store.refresh(apiKey: "invalid")
        XCTAssertNotNil(store.errorMessage)
        XCTAssertFalse(store.showsInitialProgress)

        store.searchText = "hill"
        XCTAssertTrue(store.showsInitialProgress)
        await store.refresh(apiKey: String(repeating: "A", count: 32))
        XCTAssertNil(store.errorMessage)
        XCTAssertFalse(store.showsInitialProgress)
        XCTAssertFalse(store.items.isEmpty)
    }

    func testTagFilterStateKeepsIncludeAndExcludeMutuallyExclusive() {
        let store = SteamWorkshopDiscoveryStore()

        XCTAssertEqual(store.filterState(for: "Scene"), .any)

        store.setFilterState(.included, for: "Scene")
        XCTAssertEqual(store.filterState(for: "Scene"), .included)
        XCTAssertEqual(store.requiredTags, ["Everyone", "Approved", "Scene"])
        XCTAssertTrue(store.excludedTags.isEmpty)

        store.setFilterState(.excluded, for: "Scene")
        XCTAssertEqual(store.filterState(for: "Scene"), .excluded)
        XCTAssertEqual(store.requiredTags, ["Everyone", "Approved"])
        XCTAssertEqual(store.excludedTags, ["Scene"])

        store.setFilterState(.any, for: "Scene")
        XCTAssertEqual(store.filterState(for: "Scene"), .any)
        XCTAssertEqual(store.requiredTags, ["Everyone", "Approved"])
        XCTAssertTrue(store.excludedTags.isEmpty)
    }

    func testTagFilterCyclesFromAnyToIncludeToExcludeAndBackToAny() {
        let store = SteamWorkshopDiscoveryStore()

        store.cycleFilterState(for: "Scene")
        XCTAssertEqual(store.filterState(for: "Scene"), .included)

        store.cycleFilterState(for: "Scene")
        XCTAssertEqual(store.filterState(for: "Scene"), .excluded)

        store.cycleFilterState(for: "Scene")
        XCTAssertEqual(store.filterState(for: "Scene"), .any)
        XCTAssertEqual(store.activeFilterCount, 2)
    }

    func testResolutionCategoryBulkActionsAndMixedSummaryUseCanonicalTags() throws {
        let store = SteamWorkshopDiscoveryStore()
        let category = try XCTUnwrap(
            SidebarFilterSchema.resolutionCategories.first { $0.id == "widescreen" }
        )
        let tags = Set(category.options(for: .discover).compactMap(\.workshopTag))

        store.setResolutionCategoryState(.included, for: category)

        XCTAssertEqual(store.resolutionCategoryState(category), .included)
        XCTAssertEqual(store.requiredTags, tags.union(["Everyone", "Approved"]))
        XCTAssertTrue(store.excludedTags.isEmpty)

        let firstTag = try XCTUnwrap(category.options(for: .discover).first?.workshopTag)
        store.setFilterState(.excluded, for: firstTag)
        XCTAssertEqual(store.resolutionCategoryState(category), .mixed)

        store.setResolutionCategoryState(.excluded, for: category)
        XCTAssertEqual(store.resolutionCategoryState(category), .excluded)
        XCTAssertEqual(store.requiredTags, ["Everyone", "Approved"])
        XCTAssertEqual(store.excludedTags, tags)

        store.setResolutionCategoryState(.any, for: category)
        XCTAssertEqual(store.resolutionCategoryState(category), .any)
        XCTAssertEqual(store.activeFilterCount, 2)
    }

    func testTrendingPeriodParticipatesInQueryIdentity() {
        let store = SteamWorkshopDiscoveryStore()
        let oneWeek = store.querySignature

        store.trendingPeriod = .threeMonths

        XCTAssertNotEqual(store.querySignature, oneWeek)
        XCTAssertEqual(store.querySignature.trendingPeriod, .threeMonths)
    }

    func testRefreshRequestChangesLoadIdentityWithoutChangingQuery() {
        let store = SteamWorkshopDiscoveryStore()
        let query = store.querySignature

        store.requestRefresh()

        XCTAssertEqual(store.refreshRevision, 1)
        XCTAssertEqual(store.querySignature, query)
    }

    func testExplicitRefreshBypassesCacheOnlyOnceForTheRequestedQuery() {
        let store = SteamWorkshopDiscoveryStore()
        XCTAssertFalse(store.consumeRefreshRequest())
        store.requestRefresh()
        XCTAssertTrue(store.consumeRefreshRequest())
        XCTAssertFalse(store.consumeRefreshRequest())
        store.requestRefresh()
        store.searchText = "mountains"
        XCTAssertFalse(store.consumeRefreshRequest())
        store.requestRefresh()
        store.clear()
        XCTAssertFalse(store.consumeRefreshRequest())
    }

    func testDiscoverWallpapersReturnsFromCollectionsAndPreservesPageHistory() {
        let store = SteamWorkshopDiscoveryStore()
        store.openCollections()
        XCTAssertTrue(store.isBrowsingCollections)
        store.showWallpaperBrowser()
        XCTAssertEqual(store.querySignature.scope, .wallpapers)
        store.goBack()
        XCTAssertTrue(store.isBrowsingCollections)
        store.goForward()
        store.searchText = "city"
        store.showWallpaperBrowser()
        XCTAssertEqual(store.searchText, "city")
    }

    func testFreshDiscoverDefaultsToEveryoneAndMatureToggleOwnsRatingFilters() {
        let store = SteamWorkshopDiscoveryStore()

        XCTAssertFalse(store.showsMatureContent)
        XCTAssertEqual(store.filterState(for: "Everyone"), .included)
        XCTAssertEqual(store.requiredTags, ["Everyone", "Approved"])

        store.setFilterState(.included, for: "Mature")
        store.setFilterState(.any, for: "Everyone")
        XCTAssertEqual(store.requiredTags, ["Everyone", "Approved"])

        store.setShowsMatureContent(true)
        XCTAssertTrue(store.showsMatureContent)
        XCTAssertEqual(store.requiredTags, ["Approved"])
        store.setFilterState(.included, for: "Mature")
        XCTAssertEqual(store.requiredTags, ["Mature", "Approved"])

        store.setShowsMatureContent(false)
        XCTAssertEqual(store.requiredTags, ["Everyone", "Approved"])
        XCTAssertEqual(store.filterState(for: "Mature"), .any)

        store.clearFilters()
        XCTAssertEqual(store.requiredTags, ["Everyone"])
    }

    func testClearingStoreResetsSelectionAndRefreshRevisionWhilePreservingQuery() {
        let store = SteamWorkshopDiscoveryStore()
        store.setFilterState(.included, for: "Scene")
        store.requestRefresh()

        store.clear()

        XCTAssertEqual(store.refreshRevision, 0)
        XCTAssertEqual(store.filterState(for: "Scene"), .included)
        XCTAssertNil(store.selectedItem)
    }
}

extension SteamWorkshopDiscoveryStoreTests {
    private func item(_ id: String, _ title: String, rating: String = "Everyone", tags: [String] = []) -> SteamWorkshopItem {
        SteamWorkshopItem(
            publishedFileID: id, title: title, description: "", creatorID: "1", consumerAppID: 431960,
            previewURL: nil, additionalPreviewURLs: [], createdAt: nil, updatedAt: nil,
            subscriptions: 0, lifetimeSubscriptions: 0, favorites: 0, views: 0, tags: ["Scene", rating] + tags
        )
    }

    func testApprovedDefaultCanBeClearedWithoutChangingSafety() {
        let store = SteamWorkshopDiscoveryStore()
        let page = SteamWorkshopPage(items: [
            item("1", "Regular"), item("2", "Approved", tags: ["Approved"]),
            item("3", "Restricted", rating: "Mature", tags: ["Approved"])
        ], total: 3, nextCursor: nil)
        XCTAssertEqual(store.filterState(for: "Approved"), .included)
        store.install(page, for: store.querySignature)
        XCTAssertEqual(store.items.map(\.id), ["2"])
        store.setFilterState(.any, for: "Approved")
        store.install(page, for: store.querySignature)
        XCTAssertEqual(store.items.map(\.id), ["1", "2"])
        store.openCollections()
        XCTAssertEqual(store.destinationTitle, "Collections")
        XCTAssertEqual(store.requiredTags, ["Everyone"])
        store.goBack()
        XCTAssertEqual(store.filterState(for: "Approved"), .any)
    }

    func testOpeningRowsPrecedeSpotlightsAndRotatingTopics() {
        let schedule = WorkshopFeed.Category.schedule(month: 12)
        let tomorrow = WorkshopFeed.Category.schedule(month: 12, dayOfYear: 2)
        XCTAssertEqual(schedule.prefix(4), tomorrow.prefix(4))
        XCTAssertNotEqual(schedule[4], tomorrow[4])
        XCTAssertEqual(Set(schedule), Set(tomorrow))
        let recent = item("1", "Recent")
        let popular = item("2", "Popular")
        let seasonal = item("3", "Snow")
        let topic = item("4", "Mountain")
        let feed = WorkshopFeed(items: [recent, popular], pages: [
            .approved: [recent], .winter: [seasonal], .landscape: [topic]
        ], schedule: schedule)
        XCTAssertEqual(feed.shelves.map(\.title), [
            "Recently Approved Wallpapers", "Popular Right Now",
            "Recommended Winter Wallpapers", "Popular Landscape Wallpapers"
        ])
        XCTAssertEqual(feed.introCount, 3)
        XCTAssertEqual(feed.shelves[1].items, [popular])
        let sparse = WorkshopFeed(items: [popular], pages: [.landscape: [topic]], schedule: schedule)
        XCTAssertEqual(sparse.introCount, 1)
    }

    func testApprovedQueryAndShowAllPreserveSafetyAndPagination() {
        let store = SteamWorkshopDiscoveryStore()
        let query = WorkshopFeed.Category.approved.query(in: store.querySignature)
        XCTAssertEqual(query.requiredTags, ["Everyone", "Approved"])
        XCTAssertEqual(query.sort, .newest)
        let approved = (1...30).map { item(String($0), "Approved", tags: ["Anime", "Approved"]) }
        let feed = WorkshopFeed(items: [approved[0]], pages: [.approved: approved], schedule: store.schedule)
        XCTAssertEqual(feed.shelves.first?.items, approved)
        store.openCategory(.approved)
        XCTAssertEqual(store.requiredTags, query.requiredTags)
        XCTAssertEqual(store.sort, query.sort)
        store.install(.init(items: approved, total: 131, nextCursor: "second"), for: store.querySignature)
        XCTAssertTrue(store.canLoadMore)
        XCTAssertFalse(store.showsRecommendations)
        store.openCategory(nil)
        XCTAssertEqual(store.requiredTags, ["Everyone", "Approved"])
        XCTAssertEqual(store.sort, .trending)
        XCTAssertNil(store.openedCategory)
    }

    func testPopularShelfKeepsEveryTrendingResultInOrder() {
        let items = (1...60).map { item(String($0), "Title") }
        let feed = WorkshopFeed(items: items, schedule: [.popular])
        XCTAssertEqual(feed.shelves.first?.items, items)
        XCTAssertEqual(WorkshopFeed.destination(from: 7, direction: .down, rowSizes: [8],
                                                  count: 60, columns: 3), 8)
        XCTAssertEqual(WorkshopFeed.destination(from: 10, direction: .up, rowSizes: [8],
                                                  count: 60, columns: 3), 0)
    }

    func testSettingsSearchFindsOneDestinationForCommonTasks() {
        XCTAssertEqual(SettingsCategory.matches("API KEY"), [.steam])
        XCTAssertEqual(SettingsCategory.matches("lock screen"), [.systemIntegration])
        #if DEBUG
        XCTAssertEqual(SettingsCategory.matches("pairing"), [.mobilePairing])
        #else
        XCTAssertNil(SettingsCategory(rawValue: "mobilePairing"))
        for term in ["pairing", "iPhone", "iPad", "Tailscale"] {
            XCTAssertTrue(SettingsCategory.matches(term).isEmpty, term)
        }
        #endif
        XCTAssertEqual(SettingsCategory.matches("scene assets"), [.sceneRuntime])
        let categories = SettingsCategory.matches("")
        XCTAssertEqual(Set(categories).count, categories.count)
        if #available(macOS 26, *) { XCTAssertEqual(Set(categories), Set(SettingsCategory.allCases)) }
    }

    func testTranslatedDiscoverSearchPreservesSteamPaginationAndCompactSelection() async {
        let store = SteamWorkshopDiscoveryStore(translate: { $0.text == "海" ? "Ocean" : nil })
        store.configureTranslation(.init(target: "en", revision: 0))
        let sea = item("1", "海", tags: ["Approved"])
        let sunset = item("2", "Ocean sunset", tags: ["Approved"])
        await store.install(.init(items: [sea], total: 1, nextCursor: nil), for: store.querySignature)?.value
        store.searchText = "oCEan"
        await store.install(.init(items: [sunset], total: 50, nextCursor: "page2"), for: store.querySignature)?.value
        XCTAssertEqual(store.items, [sea, sunset])
        XCTAssertEqual(store.total, 50)
        XCTAssertEqual(store.nextCursor, "page2")
        store.selectedItem = sea
        XCTAssertNil(store.neighbor(-1))
        XCTAssertEqual(store.neighbor(1), sunset)
        store.selectedItem = sunset
        XCTAssertEqual(store.neighbor(-1), sea)
        XCTAssertNil(store.neighbor(1))
        store.install(.init(items: [sea, sunset], total: 2, nextCursor: nil), for: store.querySignature)
        XCTAssertTrue(store.translatedMatches.isEmpty)
        XCTAssertEqual(store.items, [sea, sunset])
    }

    func testDiscoverDropsTranslatedResultsWhenFiltersOrLanguageChange() async {
        let store = SteamWorkshopDiscoveryStore(translate: { _ in "City lights" })
        store.configureTranslation(.init(target: "en", revision: 0))
        let city = item("1", "都市", tags: ["Approved"])
        let empty = SteamWorkshopPage(items: [], total: 0, nextCursor: nil)
        await store.install(.init(items: [city, item("2", "夜", rating: "Mature")], total: 2, nextCursor: nil),
                            for: store.querySignature)?.value
        store.searchText = "lights"
        await store.install(empty, for: store.querySignature)?.value
        XCTAssertEqual(store.items, [city])
        store.selectedItem = city
        store.setFilterState(.included, for: "Video")
        store.install(empty, for: store.querySignature)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertNil(store.selectedItem)
        XCTAssertTrue(store.titleIndex.translations.isEmpty)
        store.clearFilters()
        await store.install(.init(items: [city], total: 1, nextCursor: nil), for: store.querySignature)?.value
        store.install(empty, for: store.querySignature)
        XCTAssertEqual(store.items, [city])
        store.configureTranslation(nil)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(store.titleIndex.translations.isEmpty)
    }
}

// Hold only the collection request until the test cancels the page.
private final class PendingCollectionFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.path.contains("/GetDetails/") == true
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {}
}

private final class PendingCreatorNamesFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.path.contains("/GetPlayerSummaries/") == true
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {}
}

private final class WorkshopFeedFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let input = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value ?? ""
        let payload = try! JSONSerialization.jsonObject(with: Data(input.utf8)) as! [String: Any]
        let approved = (payload["query_type"] as? Int) == SteamWorkshopSort.newest.queryType
        let next = input.contains("pageTwo")
        let id = approved ? (next ? "3" : "2") : "1"
        let data = Data("""
        {"response":{"total":2,"next_cursor":"\(next ? "*" : "pageTwo")","publishedfiledetails":[
            {"publishedfileid":"\(id)","title":"Wallpaper \(id)","tags":[{"tag":"Approved"},{"tag":"Everyone"}]},
            {"publishedfileid":"4","title":"Restricted","tags":[{"tag":"Mature"}]}
        ]}}
        """.utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200,
                                 httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension SteamWorkshopDiscoveryStoreTests {
    func testFilteredHomeKeepsShelvesAndCarriesFiltersThroughShowAll() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkshopFeedFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let store = SteamWorkshopDiscoveryStore(client: .init(session: session))
        let key = String(repeating: "A", count: 32)
        store.setFilterState(.included, for: "Scene")
        store.setFilterState(.excluded, for: "Music")
        await store.refresh(apiKey: key, recommendations: true)
        XCTAssertTrue(store.showsRecommendations)
        XCTAssertTrue(store.searchText.isEmpty)
        XCTAssertNil(store.shelfPages[.collections])
        XCTAssertEqual(store.shelfPages[.approved]?.map(\.id), ["2"])
        store.openCategory(.approved)
        XCTAssertEqual(store.requiredTags, ["Scene", "Everyone", "Approved"])
        XCTAssertEqual(store.excludedTags, ["Music"])
        store.goBack()
        XCTAssertEqual(store.requiredTags, ["Scene", "Everyone", "Approved"])
        store.setFilterState(.excluded, for: "Approved")
        await store.refresh(apiKey: key, recommendations: true)
        XCTAssertTrue(store.showsRecommendations)
        XCTAssertNil(store.shelfPages[.approved])
        XCTAssertTrue(store.hasMoreShelves)
    }

    func testApprovalBadgeRequiresAnExactWorkshopTag() {
        XCTAssertTrue(WorkshopApprovalBadge.matches(["Scene", "approved"]))
        XCTAssertFalse(WorkshopApprovalBadge.matches(["Unapproved", "Approved by user"]))
    }

    func testShowAllAndBackCanReusePagesWhileOffline() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkshopFeedFixture.self]
        let session = URLSession(configuration: config)
        let store = SteamWorkshopDiscoveryStore(client: .init(session: session))
        let key = String(repeating: "B", count: 32)
        await store.refresh(apiKey: key, recommendations: true)
        session.finishTasksAndInvalidate()
        store.openCategory(.approved)
        await store.refresh(apiKey: key, recommendations: true)
        XCTAssertEqual(store.remoteItems.map(\.id), ["2"])
        XCTAssertEqual(store.nextCursor, "pageTwo")
        store.openCategory(nil)
        await store.refresh(apiKey: key, recommendations: true)
        XCTAssertEqual(store.remoteItems.map(\.id), ["1"])
        XCTAssertNil(store.errorMessage)
    }

    func testApprovedResultsRemainSeparateFromTrendingAndSurviveRoundTrip() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkshopFeedFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let store = SteamWorkshopDiscoveryStore(client: .init(session: session))
        let key = String(repeating: "A", count: 32)
        await store.refresh(apiKey: key, recommendations: true)
        XCTAssertEqual(store.remoteItems.map(\.id), ["1"])
        XCTAssertEqual(store.shelfPages[.approved]?.map(\.id), ["2"])
        XCTAssertEqual(store.items.map(\.id), ["1", "2"])
        store.openCategory(.approved)
        await store.refresh(apiKey: key, recommendations: true)
        await store.loadMore(apiKey: key)
        XCTAssertEqual(store.items.map(\.id), ["2", "3"])
        XCTAssertFalse(store.canLoadMore)
        store.openCategory(nil)
        await store.refresh(apiKey: key, recommendations: true)
        XCTAssertEqual(store.shelfPages[.approved]?.map(\.id), ["2"])
        store.clear()
        XCTAssertTrue(store.shelfPages.isEmpty)
    }
}

extension SteamWorkshopDiscoveryStoreTests {
    func testThemeScheduleDistinguishesKeywordsFromOfficialWorkshopTags() {
        let query = SteamWorkshopDiscoveryStore().querySignature
        let december = WorkshopFeed.Category.schedule(month: 12)
        XCTAssertEqual(Array(december.prefix(4)), [.approved, .popular, .winter, .collections])
        XCTAssertEqual(Set(december).count, december.count)
        XCTAssertEqual(WorkshopFeed.Category.schedule(month: 6)[2], .summer)
        XCTAssertEqual(WorkshopFeed.Category.sports.query(in: query).requiredTags, ["Everyone", "Approved", "Sports"])
        let desert = WorkshopFeed.Category.desert.query(in: query)
        XCTAssertEqual(desert.searchText, "desert")
        XCTAssertEqual(desert.requiredTags, ["Everyone", "Approved"])
        XCTAssertEqual(WorkshopFeed.Category.collections.query(in: query).scope, .collections)
    }

    func testOpeningFeedStaysBehindProgressWhileCollectionsArePending() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingCollectionFixture.self, WorkshopFeedFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let store = SteamWorkshopDiscoveryStore(client: .init(session: session))
        let refresh = Task {
            await store.refresh(apiKey: String(repeating: "C", count: 32), recommendations: true)
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while store.remoteItems.isEmpty && ContinuousClock.now < deadline {
            await Task.yield()
        }
        XCTAssertTrue(store.shelfPages.isEmpty)
        XCTAssertEqual(store.categoryCount, 0)
        XCTAssertFalse(store.remoteItems.isEmpty)
        XCTAssertTrue(store.showsInitialProgress)
        refresh.cancel()
        await refresh.value
        XCTAssertFalse(store.showsInitialProgress)
        XCTAssertNil(store.shelfError)
    }

    func testShelvesLoadOnlyOneBatchAtATimeAndStopOutsideHome() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkshopFeedFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let store = SteamWorkshopDiscoveryStore(client: .init(session: session))
        let key = String(repeating: "C", count: 32)
        await store.refresh(apiKey: key, recommendations: true)
        XCTAssertEqual(store.categoryCount, 4)
        XCTAssertNil(store.shelfPages[store.schedule[4]])
        XCTAssertTrue(store.hasMoreShelves)
        await store.loadShelfBatch(apiKey: key)
        XCTAssertEqual(store.categoryCount, 8)
        XCTAssertEqual(store.shelfPages[store.schedule[4]]?.map(\.id), ["1"])
        store.openCreator(id: "42", name: "Artist")
        XCTAssertFalse(store.hasMoreShelves)
        await store.loadShelfBatch(apiKey: key)
        XCTAssertEqual(store.categoryCount, 8)
        XCTAssertTrue(store.shelfPages.isEmpty)
        store.clear()
        XCTAssertEqual(store.categoryCount, 0)
        XCTAssertNil(store.destinationTitle)
    }

    func testCollectionSafetyRequiresExplicitEveryoneAndRechecksExistingSelection() {
        let store = SteamWorkshopDiscoveryStore()
        XCTAssertEqual(WorkshopFeed.Category.collections.query(in: store.querySignature).requiredTags, ["Everyone"])
        store.openCollections()
        store.setFilterState(.excluded, for: "Everyone")
        XCTAssertEqual(store.filterState(for: "Everyone"), .included)
        var covers = [item("1", "Safe", rating: " EVERYONE "), item("2", "Unknown", rating: ""),
                      item("3", "Mixed", tags: ["Mature"]), item("4", "Restricted", rating: "Questionable")]
        for index in covers.indices { covers[index].isCollection = true }
        let page = SteamWorkshopPage(items: covers, total: covers.count, nextCursor: nil)
        store.install(page, for: store.querySignature)
        XCTAssertEqual(store.items.map(\.id), ["1"])
        store.setShowsMatureContent(true)
        let unlocked = store.querySignature
        store.install(page, for: unlocked)
        XCTAssertEqual(store.items.count, 4)
        store.selectedItem = covers[1]
        store.setShowsMatureContent(false)
        XCTAssertNil(store.selectedItem)
        store.install(page, for: unlocked)
        XCTAssertEqual(store.items.map(\.id), ["1"])
        store.setShowsMatureContent(true)
        store.openCollection(covers[1])
        XCTAssertTrue(store.isViewingCollection)
        store.setShowsMatureContent(false)
        XCTAssertTrue(store.isBrowsingCollections)
        XCTAssertFalse(store.canGoBack)
        store.openCollection(covers[0])
        let members = [item("5", "Safe"), item("6", "Unknown", rating: "Unrated"), item("7", "Mixed", tags: ["Questionable"])]
        XCTAssertEqual(store.querySignature.refinedItems(members).map(\.id), ["5"])
        store.openCreator(id: "1", name: "Artist")
        XCTAssertEqual(store.querySignature.refinedItems(members).map(\.id), ["5"])
    }

    func testCollectionFiltersAreScopedAndRestoredWithHistory() {
        let store = SteamWorkshopDiscoveryStore()
        store.openCollections()
        store.setFilterState(.included, for: "Scene")
        store.setFilterState(.excluded, for: "Asset")
        XCTAssertEqual(store.activeFilterCount, 3)
        let filtered = store.querySignature
        store.openCategory(nil)
        XCTAssertEqual(store.requiredTags, ["Everyone", "Approved"])
        store.goBack()
        XCTAssertEqual(store.querySignature, filtered)
        store.clearFilters()
        XCTAssertEqual(store.activeFilterCount, 1)
        store.install(.init(items: [item("1", "Restricted", rating: "Mature")], total: 1, nextCursor: nil),
                      for: store.querySignature)
        XCTAssertTrue(store.items.isEmpty)
    }

    func testHistoryRestoresCollectionSelectionAndInvalidatesForwardBranch() {
        let store = SteamWorkshopDiscoveryStore()
        store.openCollections()
        store.searchText = "Nature"
        store.sort = .newest
        var collection = item("789", "Forests")
        collection.isCollection = true
        store.selectedItem = collection
        let list = store.querySignature
        store.openCollection(collection)
        let contents = store.querySignature
        store.openCreator(id: "10", name: "Artist")
        store.goBack()
        XCTAssertEqual(store.querySignature, contents)
        store.goBack()
        XCTAssertEqual(store.querySignature, list)
        store.install(.init(items: [], total: 42, nextCursor: "second"), for: list)
        XCTAssertEqual(store.selectedItem, collection)
        XCTAssertTrue(store.canGoForward)
        store.goForward()
        XCTAssertEqual(store.querySignature, contents)
        store.openCategory(.approved)
        XCTAssertFalse(store.canGoForward)
        store.setShowsMatureContent(true)
        XCTAssertFalse(store.canGoBack)
        store.openCollections()
        store.goBack()
        store.setShowsMatureContent(false)
        XCTAssertFalse(store.canGoForward)
    }

    func testCollectionBrowserAndCreatorDoNotLeakItemsAcrossScopes() {
        let store = SteamWorkshopDiscoveryStore()
        var collection = item("1234", "Collection")
        collection.isCollection = true
        store.openCollections()
        store.searchText = "Trees"
        store.sort = .newest
        let listing = store.querySignature
        store.install(.init(items: [collection], total: 1, nextCursor: nil), for: listing)
        XCTAssertTrue(store.isBrowsingCollections)
        XCTAssertTrue(store.inspectableItems.isEmpty)
        XCTAssertFalse(store.showsRecommendations)
        store.openCollection(collection)
        XCTAssertEqual(store.querySignature.scope, .collection("1234"))
        XCTAssertTrue(store.canGoBack)
        XCTAssertTrue(store.isViewingCollection)
        XCTAssertTrue(store.items.isEmpty)
        store.install(.init(items: [collection], total: 1, nextCursor: nil), for: listing)
        XCTAssertTrue(store.items.isEmpty)
        store.install(.init(items: [item("8", "Restricted", rating: "Mature")],
                            total: 34, nextCursor: "2"), for: store.querySignature)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(store.canLoadMore)
        var nested = item("90", "Nested collection")
        nested.isCollection = true
        let wallpaper = item("92", "Forest")
        store.install(.init(items: [nested, wallpaper], total: 2, nextCursor: nil), for: store.querySignature)
        XCTAssertEqual(store.items, [nested, wallpaper])
        XCTAssertEqual(store.inspectableItems, [wallpaper])
        store.selectedItem = wallpaper
        XCTAssertNil(store.neighbor(-1))
        store.goBack()
        XCTAssertEqual(store.querySignature, listing)
        store.goBack()
        XCTAssertEqual(store.scope, .wallpapers)
        XCTAssertEqual(store.requiredTags, ["Everyone", "Approved"])
        XCTAssertTrue(store.searchText.isEmpty)
        let first = item("6", "First", tags: ["Approved"])
        store.install(.init(items: [first, item("7", "Same artist")], total: 2, nextCursor: nil),
                      for: store.querySignature)
        XCTAssertEqual(store.featuredCreators, [first])
        store.selectedItem = first
        store.openCreator(id: "1", name: "Artist")
        XCTAssertTrue(store.isViewingCreator)
        XCTAssertEqual(store.destinationTitle, "Artist")
        XCTAssertEqual(store.querySignature.scope, .creator("1"))
        XCTAssertNil(store.selectedItem)
        XCTAssertTrue(store.items.isEmpty)
        store.goBack()
        XCTAssertEqual(store.scope, .wallpapers)
        XCTAssertNil(store.destinationTitle)
    }
}

private final class WorkshopMemberFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let input = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first!.value!
        let payload = try! JSONSerialization.jsonObject(with: Data(input.utf8)) as! [String: Any]
        let entries: [[String: Any]]
        if payload["includechildren"] as? Bool == true {
            entries = [["publishedfileid": "900", "consumer_appid": 431960, "file_type": 2,
                        "children": (1...101).map { ["publishedfileid": String($0), "sortorder": String($0)] }]]
        } else {
            let second = payload["page"] as? Int == 2
            let ids = payload["publishedfileids"] as? [String] ?? (second ? ["101"] : ["1", "2", "3"])
            entries = ids.map { id -> [String: Any] in
                ["publishedfileid": id, "consumer_appid": 431960, "creator": "42",
                 "title": "Forest " + id, "time_created": Int(id)!, "subscriptions": Int(id)!,
                 "tags": [["tag": "Scene"], ["tag": id == "2" ? "Mature" : "Everyone"],
                          ["tag": id == "3" ? "Music" : "Nature"]]]
            }
        }
        let data = try! JSONSerialization.data(withJSONObject: [
            "response": ["total": 101, "publishedfiledetails": entries] as [String: Any]
        ])
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200,
            httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension SteamWorkshopDiscoveryStoreTests {
    func testCollectionAndCreatorRefinementsReachLaterPagesAndRespectSafety() async {
        for collection in [true, false] {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [WorkshopMemberFixture.self]
            let session = URLSession(configuration: config)
            let store = SteamWorkshopDiscoveryStore(client: .init(session: session))
            if collection {
                var parent = item("900", "Forests")
                parent.isCollection = true
                store.openCollection(parent)
                XCTAssertEqual(store.sortTitle(store.sort), "Collection Order")
            } else {
                store.openCreator(id: "42", name: "Artist")
                XCTAssertEqual(store.sort, .recentlyUpdated)
            }
            store.sort = .newest
            store.setFilterState(.included, for: "Scene")
            store.setFilterState(.excluded, for: "Music")
            let key = String(repeating: "D", count: 32)
            await store.refresh(apiKey: key)
            XCTAssertNil(store.errorMessage)
            XCTAssertEqual(store.items.first?.id, "101")
            XCTAssertEqual(store.total, collection ? 99 : 2)
            XCTAssertFalse(store.items.contains { ["2", "3"].contains($0.id) })
            XCTAssertFalse(store.canLoadMore)
            session.finishTasksAndInvalidate()
            store.searchText = "forest 101"
            store.sort = .mostSubscribed
            await store.refresh(apiKey: key)
            XCTAssertEqual(store.items.map(\.id), ["101"])
        }
    }
}

private actor ChangingDiscoverFeed {
    var requests = 0

    func fetch() throws -> WorkshopRecommendations {
        requests += 1
        if requests > 2 { throw URLError(.timedOut) }
        return try WorkshopRecommendations.decode(Data("""
        {"response":{"items":[
          {"category":"keyword","keyword":"Season \(requests)","querytypes":["trend_year"],
           "exact":true,"includetags":["Approved"],"excludetags":["Music"]},
          {"category":"creator","itemid":"101","coversubmission":"301"},
          {"category":"creator","itemid":"102","coversubmission":"302"},
          {"category":"creator","itemid":"103","coversubmission":"303"},
          {"category":"collection","itemid":"401"}
        ]}}
        """.utf8))
    }
}

private final class RecommendationFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.path.contains("/GetDetails/") == true || request.url?.path.contains("/GetPlayerSummaries/") == true
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let data = Data(#"""
        {"response":{"players":[{"steamid":"101","personaname":"Studio"}],"publishedfiledetails":[
          {"publishedfileid":"301","creator":"101","consumer_appid":431960,"tags":[{"tag":"Approved"},{"tag":"Everyone"}]},
          {"publishedfileid":"302","creator":"102","consumer_appid":431960,"tags":[{"tag":"Approved"},{"tag":"Mature"}]},
          {"publishedfileid":"303","creator":"104","consumer_appid":431960,"tags":[{"tag":"Approved"},{"tag":"Everyone"}]},
          {"publishedfileid":"401","consumer_appid":431960,"file_type":2,"title":"New collection","tags":[{"tag":"Everyone"}]}
        ]}}
        """#.utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200,
                                httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension SteamWorkshopDiscoveryStoreTests {
    func testOpeningFeedWaitsForCreatorNamesEvenWhenCollectionsAreReady() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingCreatorNamesFixture.self, RecommendationFixture.self, WorkshopFeedFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let feed = ChangingDiscoverFeed()
        let store = SteamWorkshopDiscoveryStore(client: .init(session: session),
                                                 fetchRecommendations: { try await feed.fetch() })
        let refresh = Task {
            await store.refresh(apiKey: String(repeating: "A", count: 32), recommendations: true)
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while store.categoryCount == 0 && ContinuousClock.now < deadline {
            await Task.yield()
        }
        XCTAssertEqual(store.shelfPages[.collections]?.map(\.id), ["401", "1"])
        XCTAssertTrue(store.showsInitialProgress)
        refresh.cancel()
        await refresh.value
        XCTAssertFalse(store.showsInitialProgress)
    }

    func testSetsMixOnlyInDefaultOrderAndKeepSearchScoped() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecommendationFixture.self, WorkshopFeedFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let feed = ChangingDiscoverFeed()
        let store = SteamWorkshopDiscoveryStore(client: .init(session: session),
                                                 fetchRecommendations: { try await feed.fetch() })
        let key = String(repeating: "A", count: 32)
        store.openCollections()
        await store.refresh(apiKey: key, recommendations: true)
        XCTAssertEqual(store.items.map(\.id), ["401", "1"])
        await store.loadMore(apiKey: key)
        // This ranking's second page repeats the same Steam result.
        XCTAssertEqual(store.items.map(\.id), ["401", "1"])
        XCTAssertNil(store.nextCursor)
        store.selectOrder(.ranking(.topRated))
        await store.refresh(apiKey: key, recommendations: true)
        XCTAssertEqual(store.items.map(\.id), ["1"])
        store.selectOrder(.recommended)
        store.searchText = "Wallpaper"
        await store.refresh(apiKey: key, recommendations: true)
        XCTAssertEqual(store.items.map(\.id), ["1"])
    }

    func testLiveRecommendationsRefreshAndRetainLastGoodFeed() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecommendationFixture.self, WorkshopFeedFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let feed = ChangingDiscoverFeed()
        let store = SteamWorkshopDiscoveryStore(client: .init(session: session),
                                                 fetchRecommendations: { try await feed.fetch() })
        let key = String(repeating: "A", count: 32)
        await store.refresh(apiKey: key, recommendations: true)
        XCTAssertFalse(store.showsInitialProgress)
        XCTAssertEqual(store.schedule.last?.rawValue, "Season 1")
        XCTAssertEqual(store.featuredCreators.map(\.creatorID), ["101"])
        XCTAssertEqual(store.creatorNames["101"], "Studio")
        XCTAssertEqual(store.shelfPages[.collections]?.map(\.id), ["401", "1"])
        await store.refresh(apiKey: key, recommendations: true)
        let count = await feed.requests
        XCTAssertEqual(count, 1)
        await store.refresh(apiKey: key, recommendations: true, force: true)
        XCTAssertEqual(store.schedule.last?.rawValue, "Season 2")
        await store.refresh(apiKey: key, recommendations: true, force: true)
        let category = try XCTUnwrap(store.schedule.last)
        XCTAssertEqual(category.rawValue, "Season 2")
        store.openCategory(category)
        XCTAssertEqual(store.searchText, "\"Season 2\"")
        XCTAssertEqual(store.trendingPeriod, .oneYear)
        XCTAssertEqual(store.excludedTags, ["Music"])
        XCTAssertEqual(store.requiredTags, ["Approved", "Everyone"])
    }

    func testFeedRejectsBadIDsAndOversizeData() throws {
        let feed = try WorkshopRecommendations.decode(Data(#"""
        {"response":{"items":[
          {"category":"collection","itemid":"https://example.org"},
          {"category":"collection","itemid":"31"},
          {"category":"collection","itemid":"31"},
          {"category":"creator","itemid":"22","coversubmission":"-4"},
          {"category":"keyword","keyword":"New theme","querytypes":["top_rated"]},
          {"category":"keyword","keyword":"new theme","querytypes":["trend_year"]}
        ]}}
        """#.utf8))
        XCTAssertEqual(feed.collections, ["31"])
        XCTAssertTrue(feed.creators.isEmpty)
        XCTAssertEqual(feed.topics.count, 1)
        XCTAssertThrowsError(try WorkshopRecommendations.decode(Data(count: WorkshopRecommendations.byteLimit + 1)))
        XCTAssertThrowsError(try WorkshopRecommendations.decode(Data(#"{"response":{"items":[]}}"#.utf8)))
        let date = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: .init(year: 2026, month: 10, day: 31)))
        XCTAssertEqual(WorkshopSet.active(on: date), "1873353144")
    }
}

extension SteamWorkshopDiscoveryStoreTests {
    func testLibraryKeywordsRecognizeInitialsAndRespectVisibility() throws {
        let feed = try WorkshopRecommendations.decode(Data(#"""
        {"response":{"items":[
            {"category":"keyword","keyword":"SAO","querytypes":["top_rated"]},
            {"category":"keyword","keyword":"Sword","querytypes":["trend_year"]},
            {"category":"keyword","keyword":"Star Wars","querytypes":["trend_year"]},
            {"category":"keyword","keyword":"Rain","querytypes":["top_rated"]}
        ]}}
        """#.utf8))
        func project(_ id: String, _ title: String, rating: WallpaperContentRating = .everyone,
                     source: LibraryProjectSource = .workshop) -> WallpaperProject {
            WallpaperProject(id: id, directoryURL: URL(fileURLWithPath: "/fixtures"), title: title,
                             kind: .scene, workshopID: id, contentRating: rating, sourceHint: source)
        }
        let projects = [
            project("1", "Sword Art Online | Asuna"), project("2", "[SAO] Kirito"),
            project("3", "Elden Ring - Ranni"), project("4", "Elden Ring - Limgrave"),
            project("5", "Star Wars"), project("6", "Rain", rating: .mature),
            project("7", "Rain", source: .local), project("8", "Rainfall")
        ]
        func keywords(_ hidden: Set<String>) -> [String] {
            WorkshopLibraryInterests.ranked(projects: projects, revision: .init(
                generation: 1, favorites: ["5"], hidden: hidden, showsMatureContent: false
            ), topics: feed.topics)
        }
        let ranked = keywords([])
        XCTAssertEqual(ranked.first, "Star Wars")
        XCTAssertEqual(Set(ranked), ["Star Wars", "SAO", "Elden Ring"])
        XCTAssertEqual(keywords(["2", "4", "5"]), ["SAO"])
        XCTAssertTrue(keywords(["1", "2", "4", "5"]).isEmpty)
        let schedule = WorkshopFeed.Category.schedule(month: 1, live: feed.topics, interests: ranked)
        XCTAssertEqual(Array(schedule.prefix(4)), [.approved, .popular, .winter, .collections])
        XCTAssertEqual(schedule[4].rawValue, "Star Wars")
        XCTAssertFalse(ranked.contains(schedule[5].rawValue))
        XCTAssertEqual(schedule.filter { $0.rawValue == "SAO" }.count, 1)
        let query = SteamWorkshopDiscoveryStore().querySignature
        let custom = try XCTUnwrap(schedule.first { $0.rawValue == "Elden Ring" })
        XCTAssertEqual(custom.query(in: query).searchText, "elden ring")
        XCTAssertEqual(custom.query(in: query).requiredTags, ["Everyone", "Approved"])
        XCTAssertFalse(WorkshopFeed.Category.schedule(month: 1).contains { $0.rawValue == "Sword Art Online" })
    }

    func testPersonalizedTopicsChangeWithLibraryWithoutRefetchingFeed() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkshopFeedFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let store = SteamWorkshopDiscoveryStore(client: .init(session: session))
        let key = String(repeating: "C", count: 32)
        let projects = ["Elden Ring Ranni", "Elden Ring Limgrave"].enumerated().map { index, title in
            WallpaperProject(id: String(index), directoryURL: URL(fileURLWithPath: "/fixtures"),
                             title: title, kind: .scene, workshopID: String(index + 1), contentRating: .everyone)
        }
        await store.refresh(apiKey: key, recommendations: true, projects: projects,
                            revision: .init(generation: 1, favorites: [], hidden: [], showsMatureContent: false))
        XCTAssertEqual(store.schedule[4].rawValue, "Elden Ring")
        await store.refresh(apiKey: key, recommendations: true, projects: projects,
                            revision: .init(generation: 1, favorites: [], hidden: ["0"], showsMatureContent: false))
        XCTAssertFalse(store.schedule.contains { $0.rawValue == "Elden Ring" })
    }
}

extension SteamWorkshopDiscoveryStoreTests {
    func testSortMenuSeparatesHomeAndRankingsWithoutLosingFilters() {
        let store = SteamWorkshopDiscoveryStore()
        store.setFilterState(.included, for: "Scene")
        let home = store.querySignature
        XCTAssertEqual(store.orderDescription(recommendations: true), "Recommended")
        XCTAssertEqual(store.order(recommendations: false), .ranking(.trending))
        XCTAssertFalse(store.availableSorts.contains(.relevance))
        store.selectOrder(.ranking(.trending))
        XCTAssertFalse(store.isDiscoverHome)
        XCTAssertNotEqual(home, store.querySignature)
        XCTAssertEqual(store.orderDescription(recommendations: true), "Trending · One Week")
        store.openCollections()
        XCTAssertEqual(store.orderDescription(recommendations: true), "Featured Mix")
        XCTAssertFalse(store.availableSorts.contains(.mostSubscribed))
        let featured = store.querySignature
        store.selectOrder(.ranking(.topRated))
        XCTAssertEqual(store.order(recommendations: true), .ranking(.topRated))
        XCTAssertNotEqual(featured, store.querySignature)
        store.selectOrder(.ranking(.trending))
        XCTAssertEqual(store.orderDescription(recommendations: true), "Most Popular · One Week")
        store.goBack()
        XCTAssertEqual(store.order(recommendations: true), .ranking(.trending))
        store.selectOrder(.recommended)
        XCTAssertTrue(store.isDiscoverHome)
        XCTAssertEqual(store.querySignature, home)
    }

    func testSearchAndCollectionSortsAreScoped() {
        let store = SteamWorkshopDiscoveryStore()
        store.searchText = "blue"
        XCTAssertFalse(store.offersRecommendations(enabled: true))
        XCTAssertTrue(store.availableSorts.contains(.relevance))
        store.selectOrder(.ranking(.relevance))
        XCTAssertEqual(store.sort.queryType, 12)
        store.searchText = ""
        XCTAssertEqual(store.order(recommendations: true), .recommended)
        var collection = item("42", "Waves")
        collection.isCollection = true
        store.openCollection(collection)
        store.searchText = "ocean"
        XCTAssertFalse(store.availableSorts.contains(.relevance))
        XCTAssertEqual(store.orderDescription(recommendations: true), "Collection Order")
        XCTAssertFalse(store.usesTrendingPeriod)
        store.openCreator(id: "1", name: "Artist")
        XCTAssertFalse(store.availableSorts.contains(.trending))
        XCTAssertEqual(store.orderDescription(recommendations: true), "Recently Updated")
    }
}
