import Foundation

enum SteamWorkshopAPIError: Error, Equatable, LocalizedError, Sendable {
    case invalidAPIKey
    case invalidRequest
    case invalidResponse
    case accessDenied
    case rateLimited
    case server(statusCode: Int)
    case tooManyUploads
    case itemUnavailable
    case wrongWorkshop

    var errorDescription: String? {
        switch self {
        case .invalidAPIKey:
            return "The Steam Web API key is not valid. Replace it in Steam settings."
        case .invalidRequest:
            return "Keira could not create the Steam Workshop request."
        case .invalidResponse:
            return "Steam returned an unreadable Workshop response."
        case .accessDenied:
            return "Steam rejected this API key. Check that it is active, then try again."
        case .rateLimited:
            return "Steam is receiving too many requests. Wait a moment, then try again."
        case let .server(statusCode):
            return "Steam returned HTTP \(statusCode). Try again later."
        case .tooManyUploads:
            return "This creator has more than 10,000 uploads. Reset the filters and sort by Recently Updated to browse by page."
        case .itemUnavailable:
            return "This Workshop item is no longer publicly available."
        case .wrongWorkshop:
            return "This item does not belong to the Wallpaper Engine Workshop."
        }
    }
}

/// Workshop API requests must never follow a redirect. This guarantees that
/// the user's key remains scoped to the exact api.steampowered.com request.
final class SteamWorkshopAPISessionDelegate: NSObject, URLSessionTaskDelegate,
    @unchecked Sendable
{
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct SteamWorkshopAPIClient: Sendable {
    static let wallpaperEngineAppID = 431_960

    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            // Steam already supports a bounded server-side cache age. Avoid a
            // client response cache so replacing or testing a key always makes
            // an authenticated request instead of reusing another key's URL.
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.httpShouldSetCookies = false
            configuration.urlCredentialStorage = nil
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 30
            configuration.httpMaximumConnectionsPerHost = 4
            self.session = URLSession(
                configuration: configuration,
                delegate: SteamWorkshopAPISessionDelegate(),
                delegateQueue: nil
            )
        }
    }

    func query(_ query: SteamWorkshopQuery, apiKey: String) async throws -> SteamWorkshopPage {
        let request = try makeQueryRequest(query: query, apiKey: apiKey)
        let data = try await responseData(for: request)
        switch query.scope {
        case .collection(let id):
            let ids = try await resolvedMembers(data: data, id: id)
            let page = try query.pageNumber()
            let offset = (page - 1) * query.boundedPageSize
            let batch = Array(ids.dropFirst(offset).prefix(query.boundedPageSize))
            guard !batch.isEmpty else {
                return SteamWorkshopPage(items: [], total: ids.count, nextCursor: nil)
            }
            try Task.checkCancellation()
            let memberRequest = try detailsBatchRequest(ids: batch, includeChildren: false, apiKey: apiKey)
            let members = try await responseData(for: memberRequest)
            let items = try Self.orderedMembers(data: members, ids: batch)
            return SteamWorkshopPage(items: items, total: ids.count,
                                     nextCursor: offset + batch.count < ids.count ? String(page + 1) : nil)
        case .creator(let id):
            let page = try query.pageNumber()
            let result = try Self.decodePage(data: data)
            let items = result.items.filter {
                $0.creatorID == id && $0.consumerAppID == Self.wallpaperEngineAppID && !$0.isCollection
            }
            return SteamWorkshopPage(items: items, total: result.total,
                                     nextCursor: page * query.boundedPageSize < result.total ? String(page + 1) : nil)
        case .collections, .wallpapers, .bestOf:
            return try Self.decodePage(data: data, collections: query.scope == .collections)
        }
    }

    // QueryFiles cannot constrain results to a collection. Fetch its ordered
    // membership once, then resolve bounded batches for whole-list refinement.
    func refinementItems(scope: SteamWorkshopScope, apiKey: String) async throws -> [SteamWorkshopItem] {
        var items: [SteamWorkshopItem] = []
        var request = SteamWorkshopQuery(pageSize: 100, scope: scope)
        switch scope {
        case .collection(let id):
            let parent = try makeQueryRequest(query: request, apiKey: apiKey)
            let ids = try await resolvedMembers(data: responseData(for: parent), id: id)
            for start in stride(from: 0, to: ids.count, by: 100) {
                try Task.checkCancellation()
                let batch = Array(ids.dropFirst(start).prefix(100))
                let details = try detailsBatchRequest(ids: batch, includeChildren: false, apiKey: apiKey)
                let data = try await responseData(for: details)
                items += try Self.orderedMembers(data: data, ids: batch)
            }
        case .creator:
            repeat {
                try Task.checkCancellation()
                let page = try await query(request, apiKey: apiKey)
                guard page.total <= 10_000, try request.pageNumber() <= 100 else {
                    throw SteamWorkshopAPIError.tooManyUploads
                }
                items += page.items
                guard let cursor = page.nextCursor else { break }
                request.cursor = cursor
            } while true
        case .collections, .wallpapers, .bestOf:
            throw SteamWorkshopAPIError.invalidRequest
        }
        return items
    }

    func details(for publishedFileID: String) async throws -> SteamWorkshopItem {
        let request = try makeDetailsRequest(publishedFileID: publishedFileID)
        let data = try await responseData(for: request)
        return try Self.decodeDetails(data: data)
    }

    func validate(apiKey: String) async throws {
        var query = SteamWorkshopQuery()
        query.pageSize = 1
        _ = try await self.query(query, apiKey: apiKey)
    }

    func setSubscription(
        to isSubscribed: Bool,
        for item: SteamWorkshopItem,
        apiKey: String
    ) async throws {
        guard !item.isCollection else { throw SteamWorkshopAPIError.invalidRequest }
        if let consumerAppID = item.consumerAppID,
           consumerAppID != Self.wallpaperEngineAppID {
            throw SteamWorkshopAPIError.wrongWorkshop
        }
        try await setSubscription(
            to: isSubscribed,
            forPublishedFileID: item.publishedFileID,
            apiKey: apiKey
        )
    }

    func setSubscription(
        to isSubscribed: Bool,
        forPublishedFileID publishedFileID: String,
        apiKey: String
    ) async throws {
        let request = try makeSubscriptionRequest(
            publishedFileID: publishedFileID,
            isSubscribed: isSubscribed,
            apiKey: apiKey
        )
        _ = try await responseData(for: request)
    }

    func makeSubscriptionRequest(
        publishedFileID: String,
        isSubscribed: Bool,
        apiKey rawAPIKey: String
    ) throws -> URLRequest {
        let apiKey: String
        do {
            apiKey = try SteamWorkshopAPIKeyStore.validatedKey(rawAPIKey)
        } catch {
            throw SteamWorkshopAPIError.invalidAPIKey
        }
        guard UInt64(publishedFileID) != nil,
              let url = URL(
                string: "https://api.steampowered.com/IPublishedFileService/"
                    + (isSubscribed ? "Subscribe" : "Unsubscribe")
                    + "/v1/"
              ) else {
            throw SteamWorkshopAPIError.invalidRequest
        }

        var form = URLComponents()
        var queryItems = [
            URLQueryItem(name: "publishedfileid", value: publishedFileID),
            URLQueryItem(name: "list_type", value: "1"),
            URLQueryItem(name: "appid", value: String(Self.wallpaperEngineAppID)),
            URLQueryItem(name: "notify_client", value: "1"),
        ]
        if isSubscribed {
            queryItems.append(URLQueryItem(name: "include_dependencies", value: "1"))
        }
        form.queryItems = queryItems

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)
        request.setValue(apiKey, forHTTPHeaderField: "x-webapi-key")
        request.setValue(
            "application/x-www-form-urlencoded; charset=utf-8",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    func makeQueryRequest(
        query: SteamWorkshopQuery,
        apiKey rawAPIKey: String
    ) throws -> URLRequest {
        if case .collection(let id) = query.scope {
            return try detailsBatchRequest(ids: [id], includeChildren: true, apiKey: rawAPIKey)
        }
        if case .creator(let id) = query.scope {
            guard WorkshopLinks(id) != nil else { throw SteamWorkshopAPIError.invalidRequest }
            let payload: [String: Any] = [
                "steamid": id, "appid": Self.wallpaperEngineAppID,
                "page": try query.pageNumber(), "numperpage": query.boundedPageSize,
                "filetype": 0, "type": "myfiles", "sortmethod": "lastupdated",
                "requiredtags": query.requiredTags.sorted(), "excludedtags": query.excludedTags.sorted(),
                "return_tags": true, "return_short_description": true, "return_vote_data": true,
            ]
            return try publishedFilesRequest("GetUserFiles", payload: payload, apiKey: rawAPIKey)
        }

        let queryType = query.sort == .trending && query.trendingPeriod == .allTime
            ? SteamWorkshopSort.topRated.queryType
            : query.sort.queryType
        var payload: [String: Any] = [
            "query_type": queryType,
            "page": 1,
            "cursor": query.cursor.isEmpty ? "*" : query.cursor,
            "numperpage": query.boundedPageSize,
            "appid": Self.wallpaperEngineAppID,
            "filetype": query.scope == .collections ? 1 : 18, // MatchingFileType_Collections / Items_ReadyToUse
            "match_all_tags": true,
            "return_tags": true,
            // Keep ordinary wallpaper listings limited to the primary preview.
            "return_short_description": true,
            "cache_max_age_seconds": 120,
        ]

        // Collections can be curated on the Steam website. Only the
        // consumer app must match, regardless of the authoring client.
        if query.scope == .collections {
            payload["return_vote_data"] = true
            payload["return_previews"] = true
        }
        if query.scope != .collections { payload["creator_appid"] = Self.wallpaperEngineAppID }
        if case .bestOf(let year) = query.scope {
            let range = try Self.yearRange(year)
            payload["date_range_created"] = [
                "timestamp_start": range.lowerBound, "timestamp_end": range.upperBound
            ]
        }
        let searchText = query.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !searchText.isEmpty {
            payload["search_text"] = String(searchText.prefix(200))
        }
        if query.sort == .trending, let days = query.trendingPeriod.apiDays {
            payload["days"] = min(max(days, 1), 365)
            payload["include_recent_votes_only"] = false
        }
        if !query.requiredTags.isEmpty {
            payload["requiredtags"] = query.requiredTags.sorted()
        }
        if !query.excludedTags.isEmpty {
            payload["excludedtags"] = query.excludedTags.sorted()
        }

        return try publishedFilesRequest("QueryFiles", payload: payload, apiKey: rawAPIKey)
    }

    private func detailsBatchRequest(ids: [String], includeChildren: Bool, apiKey: String) throws -> URLRequest {
        guard (1...100).contains(ids.count), ids.allSatisfy({ WorkshopLinks($0) != nil }) else {
            throw SteamWorkshopAPIError.invalidRequest
        }
        return try publishedFilesRequest("GetDetails", payload: [
            "publishedfileids": ids, "includetags": true, "short_description": true,
            "includevotes": !includeChildren, "includechildren": includeChildren, "appid": Self.wallpaperEngineAppID,
        ], apiKey: apiKey)
    }

    private func publishedFilesRequest(_ method: String, payload: [String: Any], apiKey: String) throws -> URLRequest {
        let input = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return try authenticatedRequest(path: "IPublishedFileService/\(method)/v1/",
                                        parameter: "input_json", value: String(decoding: input, as: UTF8.self),
                                        apiKey: apiKey)
    }

    private func authenticatedRequest(path: String, parameter: String, value: String, apiKey: String) throws -> URLRequest {
        guard let key = try? SteamWorkshopAPIKeyStore.validatedKey(apiKey) else {
            throw SteamWorkshopAPIError.invalidAPIKey
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.steampowered.com"
        components.path = "/" + path
        components.queryItems = [URLQueryItem(name: parameter, value: value)]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw SteamWorkshopAPIError.invalidRequest }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "x-webapi-key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    func creatorNames(for ids: [String], apiKey: String) async throws -> [String: String] {
        let requested = Set(ids.filter { WorkshopLinks($0) != nil })
        guard !requested.isEmpty else { return [:] }
        guard requested.count <= 100 else { throw SteamWorkshopAPIError.invalidRequest }
        let request = try authenticatedRequest(path: "ISteamUser/GetPlayerSummaries/v2/",
                                               parameter: "steamids", value: requested.sorted().joined(separator: ","),
                                               apiKey: apiKey)
        let data = try await responseData(for: request)
        return try Self.decodeNames(data: data, requested: requested)
    }

    static func decodeNames(data: Data, requested: Set<String>) throws -> [String: String] {
        struct Summaries: Decodable {
            struct Response: Decodable {
                struct Player: Decodable {
                    let steamid: String
                    let personaname: String?
                }
                let players: [Player]
            }
            let response: Response
        }
        guard let result = try? JSONDecoder().decode(Summaries.self, from: data) else {
            throw SteamWorkshopAPIError.invalidResponse
        }
        var names = [String: String]()
        for player in result.response.players where requested.contains(player.steamid) {
            guard let name = player.personaname?.split(whereSeparator: \.isWhitespace).joined(separator: " "),
                  !name.isEmpty else { continue }
            names[player.steamid] = String(name.prefix(80))
        }
        return names
    }

    static func yearRange(_ year: Int) throws -> Range<Int> {
        let calendar = Calendar(identifier: .gregorian)
        guard (2016...currentYear).contains(year),
              let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let end = calendar.date(byAdding: .year, value: 1, to: start) else {
            throw SteamWorkshopAPIError.invalidRequest
        }
        return Int(start.timeIntervalSince1970)..<Int(end.timeIntervalSince1970)
    }

    // Wallpaper Engine 2.9.23 Discover uses these submissions as artwork for
    // calendar-year queries. None of these IDs represents a Steam collection.
    static let yearCovers: [(year: Int, id: String)] = [
        (2026, "3696323523"), (2025, "3441873795"), (2024, "3163333989"),
        (2023, "2944773634"), (2022, "2784382079"), (2021, "2388299037"),
        (2020, "2292710588"), (2019, "1962375063"), (2018, "1339064732"),
        (2017, "932995255"), (2016, "818603284")
    ]

    static var currentYear: Int { Calendar(identifier: .gregorian).component(.year, from: Date()) }

    func recommendedCollections(_ feed: WorkshopRecommendations, apiKey: String?,
                                showsMatureContent: Bool) async throws -> [SteamWorkshopItem] {
        // At most 64 feed IDs + 12 desktop sets + 12 alternate covers + 11 yearly covers.
        let parents = Set(feed.collections + WorkshopSet.catalog.map(\.id)).sorted()
        let covers = WorkshopSet.catalog.map { feed.collectionCovers[$0.id] ?? $0.cover }
        let ids = Set(parents + covers + Self.yearCovers.map(\.id)).sorted()
        let data: Data
        let membership: [String: [String]]?
        if let apiKey {
            data = try await responseData(for: detailsBatchRequest(ids: ids, includeChildren: false, apiKey: apiKey))
            membership = nil
        } else {
            async let details = responseData(for: publicRequest(ids: ids, collections: false))
            async let members = publicMembers(parents)
            (data, membership) = try await (details, members)
        }
        var items = try Self.decodeDeveloperCollections(data: data, featured: feed.collections,
            covers: feed.collectionCovers, membership: membership, showsMatureContent: showsMatureContent)
        // New years can appear before the desktop client ships an official cover.
        if let latest = Self.yearCovers.first?.year, Self.currentYear > latest {
            for year in (latest + 1)...Self.currentYear {
                try Task.checkCancellation()
                let search = SteamWorkshopQuery(sort: .topRated, requiredTags: ["Approved", "Everyone"],
                                                 excludedTags: ["Anime", "MMD", "Unspecified"],
                                                 pageSize: 1, scope: .bestOf(year))
                let page: SteamWorkshopPage?
                if let apiKey { page = try? await query(search, apiKey: apiKey) }
                else { page = try? await communityPage(search) }
                if let cover = page?.items.first,
                   cover.isWorkshopApproved, cover.contentRating == .everyone {
                    items.insert(Self.yearCard(year, cover: cover), at: 0)
                }
            }
        }
        return items
    }

    static func yearCard(_ year: Int, cover: SteamWorkshopItem) -> SteamWorkshopItem {
        SteamWorkshopItem(
            publishedFileID: "best-of-\(year)", title: "Best of \(year)",
            description: "Top-rated Wallpaper Engine wallpapers published in \(year).",
            creatorID: "", consumerAppID: wallpaperEngineAppID, previewURL: cover.previewURL,
            additionalPreviewURLs: [], createdAt: nil, updatedAt: nil,
            subscriptions: 0, lifetimeSubscriptions: 0, favorites: 0, views: 0,
            tags: cover.tags, isCollection: true, collectionYear: year)
    }

    static func decodeDeveloperCollections(data: Data, featured: [String] = [],
                                           covers: [String: String] = [:], membership: [String: [String]]? = nil,
                                           showsMatureContent: Bool = true) throws -> [SteamWorkshopItem] {
        let rows = try queryResponse(data: data).publishedFileDetails ?? []
        let byID = Dictionary(rows.compactMap { row in row.publishedFileID.map { ($0, row) } },
                              uniquingKeysWith: { first, _ in first })
        func artwork(_ id: String) -> SteamWorkshopItem? {
            guard let row = byID[id], row.fileType == nil || row.fileType == 0,
                  let item = row.item, item.consumerAppID == wallpaperEngineAppID,
                  membership == nil || (row.result == 1 && item.wallpaperType != nil) else { return nil }
            return item
        }
        let years = yearCovers.compactMap { year, id in artwork(id).map { yearCard(year, cover: $0) } }
        var seen = Set<String>()
        let collections = (featured + WorkshopSet.catalog.map(\.id)).compactMap { id -> SteamWorkshopItem? in
            guard seen.insert(id).inserted else { return nil }
            let known = WorkshopSet.definition(id)
            let row = byID[id]
            if let known, needsCollectionPage(row, id: id) {
                return artwork(covers[id] ?? known.cover).flatMap { known.shortcut(using: $0) }
            }
            guard var parent = row?.item, parent.consumerAppID == wallpaperEngineAppID,
                  known == nil || known?.creator == parent.creatorID else { return nil }
            if let membership {
                guard row?.result == 1, let members = membership[id], !members.isEmpty,
                      row?.fileType == nil || parent.isCollection else { return nil }
                parent.isCollection = true
                parent.itemCount = members.count
            }
            guard parent.isCollection else { return nil }
            if !showsMatureContent, parent.contentRating == nil, let known,
               let cover = artwork(covers[id] ?? known.cover) {
                return known.shortcut(using: cover)
            }
            return parent
        }
        return collections + years
    }

    func recommendedCreators(_ feed: WorkshopRecommendations, apiKey: String) async throws -> [SteamWorkshopItem] {
        guard !feed.creators.isEmpty else { return [] }
        let ids = feed.creators.map(\.cover)
        let request = try detailsBatchRequest(ids: ids, includeChildren: false, apiKey: apiKey)
        let covers = try Self.orderedMembers(data: await responseData(for: request), ids: ids)
        return feed.creators.compactMap { creator in
            covers.first { !$0.isCollection && $0.id == creator.cover && $0.creatorID == creator.id }
        }
    }

    // Steam's matching-file filter uses 1 for collections, while returned
    // EWorkshopFileType values use 2. Validate both the parent and its members.
    private func resolvedMembers(data: Data, id: String) async throws -> [String] {
        if WorkshopSet.definition(id)?.hasUnlistedPage == true,
           let rows = try Self.queryResponse(data: data).publishedFileDetails,
           Self.needsCollectionPage(rows.first { $0.publishedFileID == id }, id: id) {
            return try await unlistedMembers(id: id)
        }
        return try Self.collectionMembers(data: data, id: id)
    }

    private static func needsCollectionPage(_ row: RawWorkshopItem?, id: String) -> Bool {
        WorkshopSet.definition(id)?.hasUnlistedPage == true && (row == nil || row?.result == 9)
    }

    // Steam reports "file not found" for some desktop sets whose public
    // Workshop pages still list members. Never forward an API key or cookies.
    private func unlistedMembers(id: String) async throws -> [String] {
        guard WorkshopSet.definition(id)?.hasUnlistedPage == true,
              let url = WorkshopLinks(id)?.page else { throw SteamWorkshopAPIError.invalidRequest }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == url else { throw SteamWorkshopAPIError.invalidResponse }
        if http.statusCode == 429 { throw SteamWorkshopAPIError.rateLimited }
        let limit = 1024 * 1024
        guard http.statusCode == 200, http.expectedContentLength <= limit else { throw SteamWorkshopAPIError.itemUnavailable }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw SteamWorkshopAPIError.invalidResponse }
            data.append(byte)
        }
        return try Self.unlistedMembers(data: data, id: id)
    }

    static func unlistedMembers(data: Data, id: String) throws -> [String] {
        guard WorkshopSet.definition(id)?.hasUnlistedPage == true, data.count <= 1024 * 1024,
              let html = String(data: data, encoding: .utf8),
              let author = html.range(of: #"href="https://steamcommunity.com/id/TheRealTimShady/myworkshopfiles/?section=collections&appid=431960""#),
              let start = html[author.upperBound...].range(of: #"<div class="collectionChildren">"#),
              let section = html[start.upperBound...].range(of: "SubscribeCollection( '\(id)', '431960' );")
        else { throw SteamWorkshopAPIError.itemUnavailable }
        var seen = Set<String>()
        let ids = html[section.upperBound...].matches(of: /id="sharedfile_([0-9]{1,20})" class="collectionItem"/)
            .compactMap { match -> String? in
                let child = String(match.1)
                guard child != id, WorkshopLinks(child) != nil, seen.insert(child).inserted else { return nil }
                return child
            }
        guard (1...10_000).contains(ids.count) else { throw SteamWorkshopAPIError.itemUnavailable }
        return ids
    }

    static func collectionMembers(data: Data, id: String) throws -> [String] {
        let entries = try queryResponse(data: data).publishedFileDetails ?? []
        guard let parent = entries.first(where: { $0.publishedFileID == id }),
              let item = parent.item, item.consumerAppID == wallpaperEngineAppID,
              item.isCollection, WorkshopSet.definition(id).map({ $0.creator == item.creatorID }) ?? true
        else { throw SteamWorkshopAPIError.itemUnavailable }
        guard parent.children.count <= 10_000 else { throw SteamWorkshopAPIError.invalidResponse }
        var seen = Set<String>()
        return parent.children.sorted { $0.order < $1.order }.compactMap { child in
            guard let childID = child.id, childID != id, WorkshopLinks(childID) != nil,
                  seen.insert(childID).inserted else { return nil }
            return childID
        }
    }

    static func orderedMembers(data: Data, ids: [String]) throws -> [SteamWorkshopItem] {
        let entries = try queryResponse(data: data).publishedFileDetails ?? []
        var byID = [String: SteamWorkshopItem]()
        for entry in entries where entry.fileType == nil || entry.fileType == 0 || entry.fileType == 2 {
            guard let item = entry.item, item.consumerAppID == wallpaperEngineAppID else { continue }
            byID[item.id] = item
        }
        return ids.compactMap { byID[$0] }
    }

    func makeDetailsRequest(publishedFileID: String) throws -> URLRequest {
        try publicRequest(ids: [publishedFileID], collections: false)
    }

    private func publicRequest(ids: [String], collections: Bool) throws -> URLRequest {
        let method = collections ? "GetCollectionDetails" : "GetPublishedFileDetails"
        guard (1...100).contains(ids.count), ids.allSatisfy({ WorkshopLinks($0) != nil }),
              let url = URL(string: "https://api.steampowered.com/ISteamRemoteStorage/\(method)/v1/") else {
            throw SteamWorkshopAPIError.invalidRequest
        }
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: collections ? "collectioncount" : "itemcount", value: String(ids.count))]
            + ids.enumerated().map { URLQueryItem(name: "publishedfileids[\($0.offset)]", value: $0.element) }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)
        request.setValue(
            "application/x-www-form-urlencoded; charset=utf-8",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func queryResponse(data: Data) throws -> QueryResponse {
        guard let response = try? JSONDecoder().decode(QueryEnvelope.self, from: data).response else {
            throw SteamWorkshopAPIError.invalidResponse
        }
        return response
    }

    static func decodePage(data: Data, collections: Bool = false) throws -> SteamWorkshopPage {
        let response = try queryResponse(data: data)
        let items = (response.publishedFileDetails ?? []).compactMap { entry -> SteamWorkshopItem? in
            guard var item = entry.item,
                  item.consumerAppID == nil || item.consumerAppID == wallpaperEngineAppID else { return nil }
            if collections && entry.fileType == nil { item.isCollection = true }
            return item.isCollection == collections ? item : nil
        }
        return SteamWorkshopPage(
            items: items,
            total: max(response.total ?? items.count, items.count),
            nextCursor: normalizedCursor(response.nextCursor)
        )
    }

    static func decodeDetails(data: Data) throws -> SteamWorkshopItem {
        let envelope: DetailsEnvelope
        do {
            envelope = try JSONDecoder().decode(DetailsEnvelope.self, from: data)
        } catch {
            throw SteamWorkshopAPIError.invalidResponse
        }
        guard envelope.response.result == nil || envelope.response.result == 1,
              let item = envelope.response.publishedFileDetails?.compactMap(\.item).first else {
            throw SteamWorkshopAPIError.itemUnavailable
        }
        return item
    }

    private func responseData(for request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard data.count <= 16 * 1024 * 1024 else { throw SteamWorkshopAPIError.invalidResponse }
        guard let response = response as? HTTPURLResponse,
              response.url?.scheme == "https",
              response.url?.host?.lowercased() == "api.steampowered.com" else {
            throw SteamWorkshopAPIError.invalidResponse
        }

        switch response.statusCode {
        case 200 ... 299:
            return data
        case 401, 403:
            throw SteamWorkshopAPIError.accessDenied
        case 429:
            throw SteamWorkshopAPIError.rateLimited
        default:
            throw SteamWorkshopAPIError.server(statusCode: response.statusCode)
        }
    }

    private static func normalizedCursor(_ cursor: String?) -> String? {
        guard let cursor, !cursor.isEmpty, cursor != "*" else { return nil }
        return cursor
    }
}

private struct QueryEnvelope: Decodable {
    let response: QueryResponse
}

private struct QueryResponse: Decodable {
    let total: Int?
    let publishedFileDetails: [RawWorkshopItem]?
    let nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case total
        case publishedFileDetails = "publishedfiledetails"
        case nextCursor = "next_cursor"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        total = container.decodeFlexibleInt(forKey: .total)
        publishedFileDetails = try? container.decode([RawWorkshopItem].self, forKey: .publishedFileDetails)
        nextCursor = container.decodeFlexibleString(forKey: .nextCursor)
    }
}

private struct DetailsEnvelope: Decodable {
    let response: DetailsResponse
}

private struct DetailsResponse: Decodable {
    let result: Int?
    let publishedFileDetails: [RawWorkshopItem]?

    enum CodingKeys: String, CodingKey {
        case result
        case publishedFileDetails = "publishedfiledetails"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        result = container.decodeFlexibleInt(forKey: .result)
        publishedFileDetails = try? container.decode([RawWorkshopItem].self, forKey: .publishedFileDetails)
    }
}

private struct RawWorkshopItem: Decodable {
    struct Child: Decodable {
        let id: String?
        let order: Int
        let fileType: Int?

        enum CodingKeys: String, CodingKey { case publishedfileid, sortorder, filetype }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = container.decodeFlexibleString(forKey: .publishedfileid)
            fileType = container.decodeFlexibleInt(forKey: .filetype)
            order = container.decodeFlexibleInt(forKey: .sortorder) ?? 0
        }
    }

    let children: [Child]
    let fileType: Int?
    let visibility: Int?
    let banned: Bool
    let result: Int?
    let publishedFileID: String?
    let title: String?
    let description: String?
    let creatorID: String?
    let consumerAppID: Int?
    let previewURLString: String?
    let previews: [RawWorkshopPreview]
    let createdTimestamp: Int?
    let updatedTimestamp: Int?
    let subscriptions: Int?
    let lifetimeSubscriptions: Int?
    let favorites: Int?
    let fileSize: Int64?
    let manifestID: UInt64?
    let itemCount: Int?
    let votes: SteamWorkshopItem.Votes?
    private enum VoteKeys: String, CodingKey {
        case up = "votes_up"
        case down = "votes_down"
    }
    let views: Int?
    let tags: [RawWorkshopTag]

    enum CodingKeys: String, CodingKey {
        case result
        case publishedFileID = "publishedfileid"
        case title
        case description
        case creatorID = "creator"
        case children, visibility, banned
        case fileType = "file_type"
        case shortDescription = "short_description"
        case fileDescription = "file_description"
        case consumerAppID = "consumer_appid"
        case legacyConsumerAppID = "consumer_app_id"
        case previewURLString = "preview_url"
        case previews
        case createdTimestamp = "time_created"
        case updatedTimestamp = "time_updated"
        case subscriptions
        case lifetimeSubscriptions = "lifetime_subscriptions"
        case fileSize = "file_size"
        case manifestID = "hcontent_file"
        case itemCount = "num_children"
        case voteData = "vote_data"
        case favorites = "favorited"
        case views
        case tags
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        result = container.decodeFlexibleInt(forKey: .result)
        publishedFileID = container.decodeFlexibleString(forKey: .publishedFileID)
        children = (try? container.decode([Child].self, forKey: .children)) ?? []
        fileType = container.decodeFlexibleInt(forKey: .fileType)
        visibility = container.decodeFlexibleInt(forKey: .visibility)
        banned = (try? container.decode(Bool.self, forKey: .banned)) ?? (container.decodeFlexibleInt(forKey: .banned) == 1)
        title = try? container.decode(String.self, forKey: .title)
        description = (try? container.decode(String.self, forKey: .description))
            ?? (try? container.decode(String.self, forKey: .shortDescription))
            ?? (try? container.decode(String.self, forKey: .fileDescription))
        creatorID = container.decodeFlexibleString(forKey: .creatorID)
        consumerAppID = container.decodeFlexibleInt(forKey: .consumerAppID)
            ?? container.decodeFlexibleInt(forKey: .legacyConsumerAppID)
        previewURLString = try? container.decode(String.self, forKey: .previewURLString)
        previews = (try? container.decode([RawWorkshopPreview].self, forKey: .previews)) ?? []
        createdTimestamp = container.decodeFlexibleInt(forKey: .createdTimestamp)
        updatedTimestamp = container.decodeFlexibleInt(forKey: .updatedTimestamp)
        manifestID = container.decodeFlexibleString(forKey: .manifestID).flatMap(UInt64.init)
        fileSize = container.decodeFlexibleInt(forKey: .fileSize).flatMap { $0 > 0 ? Int64($0) : nil }
        itemCount = container.decodeFlexibleInt(forKey: .itemCount).flatMap { $0 > 0 ? $0 : nil }
        if let data = try? container.nestedContainer(keyedBy: VoteKeys.self, forKey: .voteData),
           let up = data.decodeFlexibleInt(forKey: .up), let down = data.decodeFlexibleInt(forKey: .down) {
            votes = .init(up: up, down: down)
        } else {
            votes = nil
        }
        subscriptions = container.decodeFlexibleInt(forKey: .subscriptions)
        lifetimeSubscriptions = container.decodeFlexibleInt(forKey: .lifetimeSubscriptions)
        favorites = container.decodeFlexibleInt(forKey: .favorites)
        views = container.decodeFlexibleInt(forKey: .views)
        tags = (try? container.decode([RawWorkshopTag].self, forKey: .tags)) ?? []
    }

    var item: SteamWorkshopItem? {
        guard result == nil || result == 1, !banned,
              visibility == nil || visibility == 0 || visibility == 3,
              let publishedFileID,
              WorkshopLinks(publishedFileID) != nil else { return nil }
        let previewURL = Self.safePreviewURL(previewURLString)
        let additionalPreviewURLs = previews.compactMap { Self.safePreviewURL($0.urlString) }
            .filter { $0 != previewURL }
        return SteamWorkshopItem(
            publishedFileID: publishedFileID,
            title: title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? "Untitled Workshop Item",
            description: description ?? "",
            creatorID: creatorID ?? "",
            consumerAppID: consumerAppID,
            previewURL: previewURL,
            additionalPreviewURLs: additionalPreviewURLs,
            createdAt: createdTimestamp.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            updatedAt: updatedTimestamp.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            subscriptions: max(subscriptions ?? 0, 0),
            lifetimeSubscriptions: max(lifetimeSubscriptions ?? 0, 0),
            favorites: max(favorites ?? 0, 0),
            views: max(views ?? 0, 0),
            tags: tags.map(\.tag).filter { !$0.isEmpty },
            isCollection: fileType == 2,
            itemCount: itemCount,
            votes: votes,
            fileSize: fileSize,
            manifestID: manifestID
        )
    }

    private static func safePreviewURL(_ string: String?) -> URL? {
        guard let string,
              let url = URL(string: string),
              url.scheme?.lowercased() == "https",
              url.host != nil else { return nil }
        return url
    }
}

private struct RawWorkshopPreview: Decodable {
    let urlString: String?

    enum CodingKeys: String, CodingKey {
        case urlString = "url"
    }
}

private struct RawWorkshopTag: Decodable {
    let tag: String
}

private extension KeyedDecodingContainer {
    func decodeFlexibleInt(forKey key: Key) -> Int? {
        if let value = try? decode(Int.self, forKey: key) {
            return value
        }
        if let string = try? decode(String.self, forKey: key) {
            return Int(string)
        }
        return nil
    }

    func decodeFlexibleString(forKey key: Key) -> String? {
        if let value = try? decode(String.self, forKey: key) {
            return value
        }
        if let value = try? decode(UInt64.self, forKey: key) {
            return String(value)
        }
        if let value = try? decode(Int.self, forKey: key) {
            return String(value)
        }
        return nil
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

/// Public metadata only. Membership responses lack app IDs and age ratings,
/// so resolve both the parents and the members independently through Steam.
struct PublicWorkshopCatalog: Sendable {
    var wallpapers: [SteamWorkshopItem] = []
    var collections: [SteamWorkshopItem] = []
    var members: [String: [String]] = [:]
    var resolvedSets = Set<String>()

    func items(in scope: SteamWorkshopScope) -> [SteamWorkshopItem] {
        switch scope {
        case .wallpapers: return wallpapers
        case .collections: return collections
        case .collection(let id):
            let byID = Dictionary(uniqueKeysWithValues: wallpapers.map { ($0.id, $0) })
            return members[id]?.compactMap { byID[$0] } ?? []
        case .creator(let id): return wallpapers.filter { $0.creatorID == id }
        case .bestOf: return []
        }
    }
}

extension SteamWorkshopAPIClient {
    private struct PublicMembership: Decodable {
        struct Response: Decodable {
            let collectiondetails: [RawWorkshopItem]
        }
        let response: Response
    }

    private func publicMembers(_ ids: [String]) async throws -> [String: [String]] {
        guard !ids.isEmpty else { return [:] }
        let data = try await responseData(for: publicRequest(ids: ids, collections: true))
        let rows = try JSONDecoder().decode(PublicMembership.self, from: data).response.collectiondetails
        guard rows.count <= ids.count else { throw SteamWorkshopAPIError.invalidResponse }
        var result: [String: [String]] = [:]
        for row in rows {
            guard row.result == 1, let id = row.publishedFileID, ids.contains(id),
                  row.children.count <= 10_000 else { continue }
            var seen = Set<String>()
            result[id] = row.children.sorted { $0.order < $1.order }.compactMap { child in
                guard child.fileType == 0, let value = child.id, value != id,
                      WorkshopLinks(value) != nil, seen.insert(value).inserted else { return nil }
                return value
            }
        }
        return result
    }

    func publicDetails(_ ids: [String]) async throws -> [SteamWorkshopItem] {
        guard !ids.isEmpty else { return [] }
        let data = try await responseData(for: publicRequest(ids: ids, collections: false))
        let rows = try JSONDecoder().decode(DetailsEnvelope.self, from: data).response.publishedFileDetails
        guard let rows, rows.count <= ids.count else { throw SteamWorkshopAPIError.invalidResponse }
        var byID = [String: SteamWorkshopItem]()
        for row in rows where row.result == 1 {
            guard var item = row.item, item.consumerAppID == Self.wallpaperEngineAppID,
                  ids.contains(item.id) else { continue }
            item.hasFullDetails = true
            byID[item.id] = item
        }
        return ids.compactMap { byID[$0] }
    }

    func publicLookup(id: String) async throws -> SteamWorkshopItem {
        guard var item = try await publicDetails([id]).first else { throw SteamWorkshopAPIError.itemUnavailable }
        // The legacy detail endpoint omits file_type, even for collections.
        if item.wallpaperType == nil || item.isCollection {
            guard let children = try await publicMembers([id])[id] else { throw SteamWorkshopAPIError.itemUnavailable }
            item.isCollection = true
            item.itemCount = children.count
        }
        return item
    }

    func publicCatalog(feed: WorkshopRecommendations, collectionID: String? = nil,
                       showsMatureContent: Bool = true) async throws -> PublicWorkshopCatalog {
        var seen = Set<String>()
        let ids = collectionID.map { [$0] } ?? (WorkshopSet.catalog.filter { !$0.hasUnlistedPage }.map(\.id) + feed.collections)
            .filter { seen.insert($0).inserted }
        let details: [SteamWorkshopItem]
        var members: [String: [String]]
        if let collectionID, let known = WorkshopSet.definition(collectionID) {
            async let metadata = responseData(for: publicRequest(ids: [collectionID, known.cover], collections: false))
            async let children = publicMembers(ids)
            let data = try await metadata
            members = try await children
            guard let rows = try Self.queryResponse(data: data).publishedFileDetails else {
                throw SteamWorkshopAPIError.invalidResponse
            }
            if Self.needsCollectionPage(rows.first { $0.publishedFileID == collectionID }, id: collectionID) {
                members[collectionID] = try await unlistedMembers(id: collectionID)
            }
            details = try Self.decodeDeveloperCollections(data: data, membership: members,
                showsMatureContent: showsMatureContent).filter { $0.id == collectionID }
        } else {
            async let parents = publicDetails(ids)
            async let children = publicMembers(ids)
            (details, members) = try await (parents, children)
        }
        var catalog = PublicWorkshopCatalog()
        for var parent in details {
            guard let files = members[parent.id], !files.isEmpty else { continue }
            if let expected = WorkshopSet.definition(parent.id),
               expected.creator != parent.creatorID { continue }
            parent.isCollection = true
            parent.itemCount = files.count
            catalog.collections.append(parent)
            catalog.members[parent.id] = files
        }

        // Bound background work even if a public set contains thousands of entries.
        // Opening a specific set fetches its full list separately.
        let covers = collectionID == nil ? feed.creators : []
        let samples = collectionID == nil ? Self.yearCovers.map(\.id) : []
        let memberIDs = catalog.collections.flatMap { catalog.members[$0.id] ?? [] }
        let memberSet = Set(memberIDs)
        seen = []
        var files: [String] = []
        let limit = collectionID == nil ? 400 : 10_000
        for id in covers.map(\.cover) + samples + memberIDs where seen.insert(id).inserted {
            files.append(id)
            if files.count == limit { break }
        }
        // Fetch at most four batches concurrently, preserving the curator's order.
        for start in stride(from: 0, to: files.count, by: 400) {
            try Task.checkCancellation()
            let end = min(start + 400, files.count)
            let items = try await withThrowingTaskGroup(of: (Int, [SteamWorkshopItem]).self) { group in
                for offset in stride(from: start, to: end, by: 100) {
                    let batch = Array(files[offset..<min(offset + 100, end)])
                    group.addTask { (offset, try await publicDetails(batch)) }
                }
                var pages: [(Int, [SteamWorkshopItem])] = []
                for try await page in group { pages.append(page) }
                return pages.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
            }
            catalog.wallpapers += items.filter { item in
                guard item.wallpaperType != nil, !item.isCollection else { return false }
                return memberSet.contains(item.id) || samples.contains(item.id) ||
                    covers.contains { $0.cover == item.id && $0.id == item.creatorID }
            }
        }
        // A rejected or removed child is resolved too. Do not fetch it again
        // just because the visible count differs from the original list.
        let requested = Set(files)
        for (id, memberIDs) in catalog.members where memberIDs.allSatisfy(requested.contains) {
            catalog.resolvedSets.insert(id)
        }
        return catalog
    }
}

// The public listing embeds a JSON snapshot. Never run the page's scripts,
// attach credentials or reuse the Steam sign-in browser for these requests.
extension SteamWorkshopAPIClient {
    static func communityRequest(_ query: SteamWorkshopQuery) throws -> URLRequest {
        switch query.scope {
        case .wallpapers, .collections, .bestOf: break
        case .collection, .creator: throw SteamWorkshopAPIError.invalidRequest
        }
        let order: String = switch query.sort {
        case .trending: query.trendingPeriod == .allTime ? "toprated" : "trend"
        case .relevance: "textsearch"
        case .newest: "mostrecent"
        case .recentlyUpdated: "lastupdated"
        case .topRated: "toprated"
        case .mostSubscribed: "totaluniquesubscribers"
        }
        var parts = URLComponents(url: WorkshopLinks.browseURL(search: query.searchText,
            collections: query.scope == .collections, everyoneOnly: false), resolvingAgainstBaseURL: false)!
        var parameters = parts.queryItems ?? []
        parameters.append(.init(name: "p", value: String(try query.pageNumber())))
        parameters.append(.init(name: "browsesort", value: order))
        if case .bestOf(let year) = query.scope {
            let range = try yearRange(year)
            parameters.append(.init(name: "created_date_range_filter_start", value: String(range.lowerBound)))
            parameters.append(.init(name: "created_date_range_filter_end", value: String(range.upperBound - 1)))
        }
        if order == "trend" { parameters.append(.init(name: "days", value: String(query.trendingPeriod.rawValue))) }
        for tag in query.requiredTags.sorted() { parameters.append(.init(name: "requiredtags[]", value: tag)) }
        for tag in query.excludedTags.sorted() { parameters.append(.init(name: "excludedtags[]", value: tag)) }
        parts.queryItems = parameters
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw SteamWorkshopAPIError.invalidRequest }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        return request
    }

    func communityPage(_ query: SteamWorkshopQuery) async throws -> SteamWorkshopPage {
        let request = try Self.communityRequest(query)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url else { throw SteamWorkshopAPIError.invalidResponse }
        if http.statusCode == 429 { throw SteamWorkshopAPIError.rateLimited }
        guard http.statusCode == 200 else { throw SteamWorkshopAPIError.server(statusCode: http.statusCode) }
        try Task.checkCancellation()
        return try Self.decodeCommunity(data, query: query)
    }

    static func decodeCommunity(_ data: Data, query: SteamWorkshopQuery) throws -> SteamWorkshopPage {
        typealias Object = [String: Any]
        let page = try query.pageNumber()
        let collections = query.scope == .collections
        guard data.count <= 4 * 1024 * 1024,
              let html = String(data: data, encoding: .utf8),
              let marker = html.range(of: #"<script type="application/json" id="valve-ssr-data""#),
              let start = html[marker.upperBound...].firstIndex(of: ">"),
              let end = html[start...].range(of: "</script>"),
              let envelope = try? JSONSerialization.jsonObject(with: Data(html[html.index(after: start)..<end.lowerBound].utf8)) as? Object,
              let context = envelope["renderContext"] as? Object,
              let encoded = context["queryData"] as? String,
              let snapshot = try? JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? Object,
              let queries = snapshot["queries"] as? [Object] else { throw SteamWorkshopAPIError.invalidResponse }

        for entry in queries {
            guard let key = entry["queryKey"] as? [Any], key.count >= 2, key[0] as? String == "workshop_browse",
                  let options = key[1] as? Object, options["appid"] as? Int == wallpaperEngineAppID,
                  options["section"] as? String == (collections ? "collections" : "readytouseitems"),
                  let state = entry["state"] as? Object, let value = state["data"] as? Object,
                  value["eresult"] as? Int == 1, value["current_page"] as? Int == page,
                  let pages = value["total_pages"] as? Int, let total = value["total_count"] as? Int,
                  pages >= 0, total >= 0, let rows = value["results"] as? [Object], rows.count <= 100 else { continue }
            var dates: Range<Int>?
            if case .bestOf(let year) = query.scope {
                let range = try yearRange(year)
                guard let applied = options["date_range_created"] as? Object,
                      applied["timestamp_start"] as? Int == range.lowerBound,
                      applied["timestamp_end"] as? Int == range.upperBound - 1 else { continue }
                dates = range
            }
            let raw = try JSONDecoder().decode([RawWorkshopItem].self, from: JSONSerialization.data(withJSONObject: rows))
            let required = Set(query.requiredTags.map { $0.lowercased() })
            let excluded = Set(query.excludedTags.map { $0.lowercased() })
            let items = raw.compactMap { row -> SteamWorkshopItem? in
                guard row.consumerAppID == wallpaperEngineAppID, row.fileType == (collections ? 2 : 0),
                      let item = row.item else { return nil }
                if let dates, !dates.contains(row.createdTimestamp ?? 0) { return nil }
                let tags = Set(item.tags.map { $0.lowercased() })
                guard required.isSubset(of: tags), excluded.isDisjoint(with: tags) else { return nil }
                return item
            }
            return SteamWorkshopPage(items: items, total: total, nextCursor: page < min(100_000, pages) ? String(page + 1) : nil)
        }
        throw SteamWorkshopAPIError.invalidResponse
    }
}
