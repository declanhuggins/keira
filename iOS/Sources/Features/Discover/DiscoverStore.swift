import Foundation
import Observation

@MainActor
@Observable
final class DiscoverStore {
    var items: [SteamWorkshopMetadata] = []
    var searchText = ""
    var selectedSort: SteamWorkshopBrowseSort = .trending
    var filters = WallpaperFacetFilters()
    var isLoading = false
    var isLoadingMore = false
    var hasMore = false
    var errorMessage: String?

    @ObservationIgnored private let client: SteamWorkshopClient
    @ObservationIgnored private var currentPage = 0
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var initialLoadTask: Task<Void, Never>?

    init(client: SteamWorkshopClient = SteamWorkshopClient()) {
        self.client = client
    }

    func loadIfNeeded() async {
        guard items.isEmpty else { return }
        if let initialLoadTask {
            await initialLoadTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.reload()
        }
        initialLoadTask = task
        await task.value
        initialLoadTask = nil
    }

    func reload() async {
        generation &+= 1
        let requestGeneration = generation
        let request = SteamWorkshopBrowseQuery(
            searchText: searchText,
            sort: selectedSort,
            requiredTags: filters.requiredWorkshopTags,
            excludedTags: filters.excludedWorkshopTags,
            page: 1
        )
        isLoading = true
        isLoadingMore = false
        errorMessage = nil
        defer {
            if requestGeneration == generation { isLoading = false }
        }
        do {
            let page = try await client.browse(request)
            guard requestGeneration == generation, page.query == request else { return }
            items = page.items
            currentPage = page.query.page
            hasMore = page.hasMore
        } catch is CancellationError {
            return
        } catch {
            guard requestGeneration == generation else { return }
            errorMessage = error.localizedDescription
            items = []
            currentPage = 0
            hasMore = false
        }
    }

    func updateSearch(_ value: String) async {
        let normalized = SteamWorkshopBrowseQuery(searchText: value).searchText
        guard normalized != searchText || currentPage == 0 else { return }
        searchText = normalized
        await reload()
    }

    func selectSort(_ sort: SteamWorkshopBrowseSort) async {
        guard sort != selectedSort else { return }
        selectedSort = sort
        await reload()
    }

    func updateFilters(_ value: WallpaperFacetFilters) async {
        guard value != filters else { return }
        filters = value
        await reload()
    }

    func loadMore() async {
        guard hasMore, !isLoading, !isLoadingMore,
              currentPage > 0, currentPage < SteamWorkshopBrowseQuery.maximumPage else { return }
        generation &+= 1
        let requestGeneration = generation
        let request = SteamWorkshopBrowseQuery(
            searchText: searchText,
            sort: selectedSort,
            requiredTags: filters.requiredWorkshopTags,
            excludedTags: filters.excludedWorkshopTags,
            page: currentPage + 1
        )
        isLoadingMore = true
        errorMessage = nil
        defer {
            if requestGeneration == generation { isLoadingMore = false }
        }
        do {
            let page = try await client.browse(request)
            guard requestGeneration == generation, page.query == request else { return }
            var seen = Set(items.map(\.id))
            items.append(contentsOf: page.items.filter { seen.insert($0.id).inserted })
            currentPage = page.query.page
            hasMore = page.hasMore
        } catch is CancellationError {
            return
        } catch {
            guard requestGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }
}
