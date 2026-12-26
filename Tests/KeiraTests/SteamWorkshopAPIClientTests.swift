import Foundation
import XCTest

@testable import Keira

final class SteamWorkshopAPIClientTests: XCTestCase {
    func testMenuLinksRejectInvalidWorkshopIdentifiers() {
        for id in ["", "0", "-1", "123/other", "1&other=2", "18446744073709551616"] {
            XCTAssertNil(WorkshopLinks(id))
        }
    }

    func testAPIKeyStoreRoundTripsInAdHocBuilds() throws {
        let store = SteamWorkshopAPIKeyStore(
            service: "com.keiraengine.tests.steam-web-api.\(UUID().uuidString)",
            account: "round-trip"
        )
        let key = "0123456789ABCDEF0123456789ABCDEF"
        defer { try? store.deleteAPIKey() }

        try store.saveAPIKey(key)
        XCTAssertEqual(try store.readAPIKey(), key)

        try store.deleteAPIKey()
        XCTAssertNil(try store.readAPIKey())
    }

    func testAPIKeyValidationTrimsAndNormalizesHexadecimalKey() throws {
        let key = try SteamWorkshopAPIKeyStore.validatedKey(
            " 0123456789abcdef0123456789abcdef\n"
        )

        XCTAssertEqual(key, "0123456789ABCDEF0123456789ABCDEF")
        XCTAssertThrowsError(try SteamWorkshopAPIKeyStore.validatedKey("too-short"))
        XCTAssertThrowsError(
            try SteamWorkshopAPIKeyStore.validatedKey("Z123456789abcdef0123456789abcdef")
        )
    }

    func testQueryKeepsAPIKeyOutOfURLAndMapsWorkshopFilters() throws {
        let key = "0123456789ABCDEF0123456789ABCDEF"
        let query = SteamWorkshopQuery(
            searchText: "rainy city",
            sort: .trending,
            trendingPeriod: .oneWeek,
            requiredTags: ["Scene", "2560 x 1440"],
            excludedTags: ["Mature"],
            cursor: "*",
            pageSize: 30
        )

        let request = try SteamWorkshopAPIClient().makeQueryRequest(
            query: query,
            apiKey: key
        )

        XCTAssertEqual(request.value(forHTTPHeaderField: "x-webapi-key"), key)
        XCTAssertFalse(try XCTUnwrap(request.url?.absoluteString).contains(key))

        let components = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
        let inputJSON = try XCTUnwrap(
            components.queryItems?.first(where: { $0.name == "input_json" })?.value
        )
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(inputJSON.utf8)) as? [String: Any]
        )

        XCTAssertEqual((object["query_type"] as? NSNumber)?.intValue, 3)
        XCTAssertEqual((object["days"] as? NSNumber)?.intValue, 7)
        XCTAssertEqual((object["creator_appid"] as? NSNumber)?.intValue, 431_960)
        XCTAssertEqual((object["appid"] as? NSNumber)?.intValue, 431_960)
        XCTAssertEqual((object["filetype"] as? NSNumber)?.intValue, 18)
        XCTAssertEqual(object["return_short_description"] as? Bool, true)
        XCTAssertNil(object["return_previews"])
        XCTAssertEqual(object["search_text"] as? String, "rainy city")
        XCTAssertEqual(Set(object["requiredtags"] as? [String] ?? []), ["Scene", "2560 x 1440"])
        XCTAssertEqual(object["excludedtags"] as? [String], ["Mature"])
    }

    func testTrendingPeriodsMapToSteamDayWindowsAndLifetimeRanking() throws {
        let key = "0123456789ABCDEF0123456789ABCDEF"
        let client = SteamWorkshopAPIClient()

        for period in SteamWorkshopTrendingPeriod.allCases where period != .allTime {
            var query = SteamWorkshopQuery()
            query.trendingPeriod = period

            let object = try queryPayload(
                from: client.makeQueryRequest(query: query, apiKey: key)
            )

            XCTAssertEqual((object["query_type"] as? NSNumber)?.intValue, 3)
            XCTAssertEqual(
                (object["days"] as? NSNumber)?.intValue,
                period.apiDays,
                period.title
            )
        }

        var allTimeQuery = SteamWorkshopQuery()
        allTimeQuery.trendingPeriod = .allTime
        let allTimeObject = try queryPayload(
            from: client.makeQueryRequest(query: allTimeQuery, apiKey: key)
        )
        XCTAssertEqual((allTimeObject["query_type"] as? NSNumber)?.intValue, 0)
        XCTAssertNil(allTimeObject["days"])
        XCTAssertNil(allTimeObject["include_recent_votes_only"])
    }

    func testSubscriptionRequestsKeepKeyOutOfURLAndTargetWallpaperEngine() throws {
        let key = "0123456789ABCDEF0123456789ABCDEF"
        let client = SteamWorkshopAPIClient()

        let subscribe = try client.makeSubscriptionRequest(
            publishedFileID: "3766831622",
            isSubscribed: true,
            apiKey: key
        )
        XCTAssertEqual(
            subscribe.url?.absoluteString,
            "https://api.steampowered.com/IPublishedFileService/Subscribe/v1/"
        )
        XCTAssertEqual(subscribe.httpMethod, "POST")
        XCTAssertEqual(subscribe.value(forHTTPHeaderField: "x-webapi-key"), key)
        XCTAssertFalse(try XCTUnwrap(subscribe.url?.absoluteString).contains(key))
        XCTAssertEqual(
            try formValues(from: subscribe),
            [
                "publishedfileid": "3766831622",
                "list_type": "1",
                "appid": "431960",
                "notify_client": "1",
                "include_dependencies": "1",
            ]
        )

        let unsubscribe = try client.makeSubscriptionRequest(
            publishedFileID: "3766831622",
            isSubscribed: false,
            apiKey: key
        )
        XCTAssertEqual(
            unsubscribe.url?.absoluteString,
            "https://api.steampowered.com/IPublishedFileService/Unsubscribe/v1/"
        )
        XCTAssertNil(try formValues(from: unsubscribe)["include_dependencies"])
        XCTAssertThrowsError(
            try client.makeSubscriptionRequest(
                publishedFileID: "not-an-id",
                isSubscribed: true,
                apiKey: key
            )
        )
    }

    func testQueryResponseDecodesWallpaperMetadataWithoutFilePayloadURL() throws {
        let data = Data(
            #"""
            {
              "response": {
                "total": 128,
                "next_cursor": "AoIIPw",
                "publishedfiledetails": [
                  {
                    "publishedfileid": "3766831622",
                    "title": "Rainy Night",
                    "description": "[b]A live scene[/b]",
                    "creator": "76561198000000000",
                    "consumer_appid": 431960,
                    "preview_url": "https://images.steamusercontent.com/ugc/example/preview.jpg",
                    "file_url": "https://steamusercontent.example/wallpaper-payload.pkg",
                    "time_created": 1710000000,
                    "time_updated": "1720000000",
                    "subscriptions": 123,
                    "lifetime_subscriptions": "456",
                    "favorited": 78,
                    "views": 900,
                    "tags": [
                      {"tag": "Scene"},
                      {"tag": "Audio responsive"},
                      {"tag": "anime"},
                      {"tag": "2560 x 1440"},
                      {"tag": "Mature"}
                    ],
                    "previews": [
                      {"url": "https://images.steamusercontent.com/ugc/example/second.jpg"}
                    ]
                  }
                ]
              }
            }
            """#.utf8
        )

        let page = try SteamWorkshopAPIClient.decodePage(data: data)
        let item = try XCTUnwrap(page.items.first)

        XCTAssertEqual(page.total, 128)
        XCTAssertEqual(page.nextCursor, "AoIIPw")
        XCTAssertEqual(item.id, "3766831622")
        XCTAssertEqual(item.consumerAppID, 431_960)
        XCTAssertEqual(item.title, "Rainy Night")
        XCTAssertEqual(item.wallpaperType, "Scene")
        XCTAssertEqual(item.resolution, "2560 x 1440")
        XCTAssertEqual(item.contentRating, .mature)
        XCTAssertEqual(item.relatedGenres, ["Anime"])
        XCTAssertEqual(WorkshopLinks(item.id)?.steam.absoluteString, "steam://url/CommunityFilePage/3766831622")
        XCTAssertEqual(item.lifetimeSubscriptions, 456)
        XCTAssertEqual(item.additionalPreviewURLs.count, 1)
        XCTAssertEqual(
            try XCTUnwrap(WorkshopLinks(item.id)).page.absoluteString,
            "https://steamcommunity.com/sharedfiles/filedetails/?id=3766831622"
        )
    }

    func testInspectorSummaryUsesWallpaperResolutionAndFileSize() throws {
        let data = Data(#"""
        {"response":{"publishedfiledetails":[
            {"publishedfileid":"11","file_size":"23000000","tags":[{"tag":"Scene"},{"tag":"2560 x 1440"}]},
            {"publishedfileid":"12","file_size":0,"tags":[{"tag":"Video"}]},
            {"publishedfileid":"13","file_size":42000000,"tags":[{"tag":"Dynamic Resolution"},{"tag":"3840×2160"}]}
        ]}}
        """#.utf8)
        let items = try SteamWorkshopAPIClient.decodePage(data: data).items
        let scene = try XCTUnwrap(items.first)
        let size = ByteCountFormatter.string(fromByteCount: 23_000_000, countStyle: .file)
        XCTAssertEqual(scene.inspectorSummary(), "Scene · 2560 × 1440 · " + size)
        XCTAssertEqual(items.dropFirst().first?.inspectorSummary(), "Video")
        XCTAssertEqual(items.last?.fileSize, 42_000_000)
        XCTAssertEqual(items.last?.displayResolution, "3840 × 2160")
        XCTAssertNil(SteamWorkshopItem.displayResolution(in: ["Anime", "Approved"]))
    }

    func testPublicDetailsResponseDecodesWithoutAnAPIKey() throws {
        let data = Data(
            #"""
            {
              "response": {
                "result": 1,
                "resultcount": 1,
                "publishedfiledetails": [
                  {
                    "publishedfileid": "3766831622",
                    "title": "Workshop Item",
                    "description": "Details",
                    "consumer_app_id": "431960",
                    "preview_url": "https://images.steamusercontent.com/preview.jpg",
                    "tags": [{"tag": "Video"}]
                  }
                ]
              }
            }
            """#.utf8
        )

        let item = try SteamWorkshopAPIClient.decodeDetails(data: data)

        XCTAssertEqual(item.id, "3766831622")
        XCTAssertEqual(item.consumerAppID, 431_960)
        XCTAssertEqual(item.wallpaperType, "Video")
        XCTAssertNil(item.contentRating)
    }

    func testScopedRequestsUseSteamFiltersAndRejectUntrustedIDs() throws {
        let key = "0123456789ABCDEF0123456789ABCDEF"
        let client = SteamWorkshopAPIClient()
        var query = SteamWorkshopQuery(requiredTags: ["Scene"], excludedTags: ["Mature"],
                                       cursor: "2", pageSize: 500, scope: .creator("123"))
        let request = try client.makeQueryRequest(query: query, apiKey: key)
        XCTAssertEqual(request.url?.path, "/IPublishedFileService/GetUserFiles/v1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-webapi-key"), key)
        XCTAssertFalse(try XCTUnwrap(request.url?.absoluteString).contains(key))
        let creator = try queryPayload(from: request)
        XCTAssertEqual(creator["steamid"] as? String, "123")
        XCTAssertEqual(creator["page"] as? Int, 2)
        XCTAssertEqual(creator["numperpage"] as? Int, 100)
        XCTAssertEqual(creator["excludedtags"] as? [String], ["Mature"])
        XCTAssertEqual(creator["requiredtags"] as? [String], ["Scene"])
        query.cursor = "*"
        query.scope = .collections
        let listing = try queryPayload(from: client.makeQueryRequest(query: query, apiKey: key))
        XCTAssertEqual(listing["filetype"] as? Int, 1)
        XCTAssertEqual(listing["appid"] as? Int, 431960)
        XCTAssertNil(listing["creator_appid"])
        XCTAssertEqual(listing["requiredtags"] as? [String], ["Scene"])
        XCTAssertEqual(listing["excludedtags"] as? [String], ["Mature"])
        XCTAssertEqual(listing["return_vote_data"] as? Bool, true)
        XCTAssertEqual(listing["return_previews"] as? Bool, true)
        query.scope = .collection("789")
        let collectionRequest = try client.makeQueryRequest(query: query, apiKey: key)
        XCTAssertEqual(collectionRequest.url?.path, "/IPublishedFileService/GetDetails/v1")
        let detail = try queryPayload(from: collectionRequest)
        XCTAssertEqual(detail["includechildren"] as? Bool, true)
        XCTAssertEqual(detail["publishedfileids"] as? [String], ["789"])
        for scope in [SteamWorkshopScope.creator("0"), .collection("-12"), .creator("123&appid=42")] {
            query.scope = scope
            XCTAssertThrowsError(try client.makeQueryRequest(query: query, apiKey: key))
        }
    }

    @MainActor
    func testBestOfYearsUseWallpaperQueriesAndSeparateCoverIdentity() throws {
        let covers = SteamWorkshopAPIClient.yearCovers
        XCTAssertEqual(covers.map(\.year), Array((2016...2026).reversed()))
        let details = covers.map { cover in
            ["publishedfileid": cover.id, "consumer_appid": 431960, "file_type": 0,
             "tags": [["tag": cover.year == 2016 ? "Mature" : "Everyone"]]] as [String: Any]
        }
        let data = try JSONSerialization.data(withJSONObject: ["response": ["publishedfiledetails": details]])
        let years = try SteamWorkshopAPIClient.decodeDeveloperCollections(data: data)
        XCTAssertEqual(years.compactMap(\.collectionYear), covers.map(\.year))
        let store = SteamWorkshopDiscoveryStore()
        store.openCollections()
        store.install(.init(items: years, total: years.count, nextCursor: nil), for: store.querySignature)
        XCTAssertEqual(store.items.count, 10)
        let card = try XCTUnwrap(store.items.first { $0.title == "Best of 2023" })
        XCTAssertNil(WorkshopLinks(card.id))
        store.selectedItem = card
        store.openCollection(card)
        XCTAssertEqual(store.scope, .bestOf(2023))
        XCTAssertEqual(store.sort, .topRated)
        XCTAssertEqual(store.excludedTags, ["Anime", "MMD", "Unspecified"])
        store.setFilterState(.included, for: "Scene")
        let query = SteamWorkshopQuery(sort: store.sort, requiredTags: store.requiredTags,
                                       excludedTags: store.excludedTags, cursor: "second", scope: store.scope)
        let request = try SteamWorkshopAPIClient().makeQueryRequest(
            query: query, apiKey: "0123456789ABCDEF0123456789ABCDEF")
        let payload = try queryPayload(from: request)
        XCTAssertEqual(payload["filetype"] as? Int, 18)
        XCTAssertEqual(payload["query_type"] as? Int, 0)
        XCTAssertEqual(payload["cursor"] as? String, "second")
        XCTAssertEqual(payload["requiredtags"] as? [String], ["Everyone", "Scene"])
        let range = try XCTUnwrap(payload["date_range_created"] as? [String: Int])
        let calendar = Calendar(identifier: .gregorian)
        for (key, year) in [("timestamp_start", 2023), ("timestamp_end", 2024)] {
            let date = try XCTUnwrap(calendar.date(from: .init(year: year, month: 1, day: 1)))
            XCTAssertEqual(range[key], Int(date.timeIntervalSince1970))
        }
        store.goBack()
        XCTAssertEqual(store.selectedItem, card)
        store.goForward()
        XCTAssertEqual(store.scope, .bestOf(2023))
        store.clearFilters()
        XCTAssertEqual(store.scope, .bestOf(2023))
        XCTAssertEqual(store.requiredTags, ["Everyone"])
    }

    func testDeveloperCollectionsCheckCreatorAppAndFileType() throws {
        let data = Data(#"""
        {"response":{"publishedfiledetails":[
            {"publishedfileid":"2852303026","creator":"76561197980238112","consumer_appid":431960,"file_type":2},
            {"publishedfileid":"845902785","creator":"42","consumer_appid":431960,"file_type":2},
            {"publishedfileid":"2840422685","creator":"76561197980238112","consumer_appid":42,"file_type":2},
            {"publishedfileid":"2366342505","creator":"76561197980238112","consumer_appid":431960,"file_type":0},
            {"publishedfileid":"42","creator":"76561197980238112","consumer_appid":431960,"file_type":2}
        ]}}
        """#.utf8)
        XCTAssertEqual(try SteamWorkshopAPIClient.decodeDeveloperCollections(data: data).map(\.id), ["2852303026"])
    }

    func testCollectionCoverUsesParentArtworkAndFallsBackToItsOwnPreview() throws {
        let data = Data(#"""
        {"response":{"publishedfiledetails":[
          {"publishedfileid":"100","consumer_appid":431960,"file_type":2,
           "preview_url":"https://images.steamusercontent.com/ugc/100/wide.jpg",
           "children":[{"publishedfileid":"101","preview_url":"https://images.steamusercontent.com/member.jpg"}],
           "previews":[{"url":"https://images.steamusercontent.com/alternate.jpg"}]},
          {"publishedfileid":"102","consumer_appid":431960,"file_type":2,
           "previews":[{"url":"https://images.steamusercontent.com/portrait.jpg"}]}
        ]}}
        """#.utf8)
        let items = try SteamWorkshopAPIClient.decodePage(data: data, collections: true).items
        let cover = SteamWorkshopPreviewImages.coverURLs(for: try XCTUnwrap(items.first))
        XCTAssertEqual(cover.first?.absoluteString, "https://images.steamusercontent.com/ugc/100/wide.jpg")
        XCTAssertEqual(cover.last?.lastPathComponent, "alternate.jpg")
        XCTAssertFalse(cover.contains { $0.lastPathComponent == "member.jpg" })
        let fallback = SteamWorkshopPreviewImages.coverURLs(for: try XCTUnwrap(items.last))
        XCTAssertEqual(fallback.first?.lastPathComponent, "portrait.jpg")
    }

    func testCollectionMetadataOnlyShowsValidVotes() throws {
        let data = Data(#"""
        {"response":{"publishedfiledetails":[
            {"publishedfileid":"100","consumer_appid":431960,"file_type":2,"num_children":"12",
             "time_created":100,"time_updated":"101","vote_data":{"votes_up":"9","votes_down":1}},
            {"publishedfileid":"101","consumer_appid":431960,"file_type":2,"vote_data":{"votes_up":0,"votes_down":0}},
            {"publishedfileid":"102","consumer_appid":431960,"file_type":2,"vote_data":{"votes_up":-1,"votes_down":5}}
        ]}}
        """#.utf8)
        let items = try SteamWorkshopAPIClient.decodePage(data: data, collections: true).items
        let first = try XCTUnwrap(items.first)
        XCTAssertEqual(first.itemCount, 12)
        XCTAssertEqual(first.createdAt, Date(timeIntervalSince1970: 100))
        XCTAssertEqual(first.updatedAt, Date(timeIntervalSince1970: 101))
        XCTAssertEqual(first.votes?.positiveFraction, 0.9)
        XCTAssertEqual(first.votes?.total, 10)
        XCTAssertEqual(items.count, 3)
        XCTAssertTrue(items.dropFirst().allSatisfy { $0.votes == nil })
    }

    func testCollectionPagingPreservesOrderAndSkipsUnavailableOrForeignMembers() throws {
        let data = Data(#"""
        {"response":{"publishedfiledetails":[
            {"publishedfileid":"100","consumer_appid":431960,"file_type":2,"children":[
                {"publishedfileid":"101","sortorder":2},
                {"publishedfileid":102,"sortorder":1},
                {"publishedfileid":"103","sortorder":3},
                {"publishedfileid":"104","sortorder":4},
                {"publishedfileid":"101","sortorder":5},
                {"publishedfileid":"100"},{"publishedfileid":"malformed"}
            ]}
        ]}}
        """#.utf8)
        let collections = try SteamWorkshopAPIClient.decodePage(data: data, collections: true)
        XCTAssertEqual(collections.items.first?.isCollection, true)
        XCTAssertTrue(try SteamWorkshopAPIClient.decodePage(data: data).items.isEmpty)
        let ids = try SteamWorkshopAPIClient.collectionMembers(data: data, id: "100")
        XCTAssertEqual(ids, ["102", "101", "103", "104"])
        XCTAssertThrowsError(try SteamWorkshopAPIClient.collectionMembers(data: data, id: "199"))
        let members = Data(#"""
        {"response":{"publishedfiledetails":[
            {"publishedfileid":"101","consumer_appid":431960,"tags":[{"tag":"Mature"}]},
            {"publishedfileid":"102","consumer_appid":431960,"short_description":"Hello"},
            {"publishedfileid":"103","consumer_appid":22},
            {"publishedfileid":"104","consumer_appid":431960,"result":9},
            {"publishedfileid":"105","consumer_appid":431960}
        ]}}
        """#.utf8)
        let items = try SteamWorkshopAPIClient.orderedMembers(data: members, ids: ids)
        XCTAssertEqual(items.map(\.id), ["102", "101"])
        XCTAssertEqual(items.first?.description, "Hello")
        XCTAssertEqual(items.last?.contentRating, .mature)
    }

    func testCreatorNamesOnlyIncludeRequestedNonemptyDisplayNames() throws {
        let data = Data(#"""
        {"response":{"players":[
            {"steamid":"11","personaname":" Artist\n Custom "},
            {"steamid":"12","personaname":"  "},
            {"steamid":"13","personaname":"Other"}
        ]}}
        """#.utf8)
        XCTAssertEqual(try SteamWorkshopAPIClient.decodeNames(data: data, requested: ["11", "12"]),
                       ["11": "Artist Custom"])
    }

    private func queryPayload(from request: URLRequest) throws -> [String: Any] {
        let components = try XCTUnwrap(
            URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
        )
        let inputJSON = try XCTUnwrap(
            components.queryItems?.first(where: { $0.name == "input_json" })?.value
        )
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(inputJSON.utf8)) as? [String: Any]
        )
    }

    private func formValues(from request: URLRequest) throws -> [String: String] {
        let body = try XCTUnwrap(request.httpBody)
        let source = try XCTUnwrap(String(data: body, encoding: .utf8))
        let components = try XCTUnwrap(URLComponents(string: "https://example.invalid/?\(source)"))
        return Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
    }
}
