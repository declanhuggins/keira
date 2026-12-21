import XCTest
@testable import Keira

@MainActor
final class WorkshopSetsTests: XCTestCase {
    private func set(_ id: String) -> SteamWorkshopItem {
        .init(publishedFileID: id, title: id, description: "", creatorID: "", consumerAppID: 431960,
              previewURL: nil, additionalPreviewURLs: [], createdAt: nil, updatedAt: nil, subscriptions: 0,
              lifetimeSubscriptions: 0, favorites: 0, views: 0, tags: ["Everyone"], isCollection: true)
    }

    func testMixSpreadsYearsAndDesktopSetsAcrossRankedResults() throws {
        let date = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: .init(year: 2026, month: 1, day: 31)))
        let desktop = WorkshopSet.catalog.map { set($0.id) }
        let years = (2016...2026).reversed().map { SteamWorkshopAPIClient.yearCard($0, cover: set("77")) }
        let community = (1...30).map { set(String($0)) }
        let listing = SteamWorkshopPage(items: [desktop[4]] + community, total: 100, nextCursor: "2")
        let picks = years + desktop + [desktop[0]]
        let page = WorkshopSet.mixed(picks, into: listing, on: date)
        XCTAssertEqual(page, WorkshopSet.mixed(picks, into: listing, on: date))
        XCTAssertEqual(page.items.first?.id, "1884258271")
        XCTAssertEqual(page.items.filter(community.contains), community)
        XCTAssertEqual(page.items.compactMap(\.collectionYear), Array((2016...2026).reversed()))
        XCTAssertEqual(page.items.count, 53)
        XCTAssertEqual(Set(page.items.map(\.id)).count, 53)
        for i in stride(from: 0, to: 50, by: 5) {
            XCTAssertTrue(page.items[i..<i+5].contains(where: community.contains))
            XCTAssertTrue(page.items[i..<i+5].contains { !community.contains($0) })
        }
        XCTAssertEqual(page.nextCursor, "2")
        XCTAssertEqual(page.total, 111)
        XCTAssertNil(WorkshopSet.active(on: date.addingTimeInterval(86400)))
        XCTAssertEqual(WorkshopSet.mixed([], into: listing).items, listing.items)
    }

    func testSeasonalPageOnlyAcceptsKnownAuthorAppAndCollection() throws {
        let html = """
        <a href="https://steamcommunity.com/id/TheRealTimShady/myworkshopfiles/?section=collections&appid=431960">
        <div id="sharedfile_11" class="collectionItem">
        <div class="collectionChildren">
        <a onclick="SubscribeCollection( '1884258271', '431960' );">
        <div id="sharedfile_71" class="collectionItem">
        <div id="sharedfile_72" class="collectionItem">
        <div id="sharedfile_71" class="collectionItem">
        <div id="sharedfile_1884258271" class="collectionItem">
        <div id="sharedfile_0001" class="collectionItem">
        """
        func members(_ text: String, id: String = "1884258271") throws -> [String] {
            try SteamWorkshopAPIClient.unlistedMembers(data: Data(text.utf8), id: id)
        }
        XCTAssertEqual(try members(html), ["71", "72"])
        XCTAssertThrowsError(try members(html, id: "1873353144"))
        for token in ["TheRealTimShady", "431960", "collectionChildren", "SubscribeCollection"] {
            XCTAssertThrowsError(try members(html.replacingOccurrences(of: token, with: "invalid")))
        }
        XCTAssertThrowsError(try members(html.replacingOccurrences(of: "1884258271", with: "42"), id: "42"))
    }

    func testDesktopShortcutUsesVerifiedCoverAndNoUnratedParentMetadata() throws {
        let feed = try WorkshopRecommendations.decode(Data(#"""
        {"response":{"items":[{"category":"collection","itemid":"2852303026","coversubmission":"777"},
                              {"category":"collection","itemid":"282","coversubmission":"https://example.org/"}]}}
        """#.utf8))
        XCTAssertEqual(feed.collectionCovers, ["2852303026": "777"])
        let json = #"""
        {"response":{"publishedfiledetails":[
          {"publishedfileid":"2852303026","creator":"76561197980238112","consumer_app_id":431960,"result":1,
           "title":"Unknown rating","preview_url":"https://example.org/parent.jpg"},
          {"publishedfileid":"1884258271","result":9},
          {"publishedfileid":"1275921440","consumer_app_id":431960,"result":1,"preview_url":"https://example.org/winter.jpg",
           "tags":[{"tag":"Everyone"},{"tag":"Scene"}]},
          {"publishedfileid":"777","consumer_app_id":431960,"result":1,"preview_url":"https://example.org/safe.jpg",
           "tags":[{"tag":"Everyone"},{"tag":"Video"}]}
        ]}}
        """#
        func cards(_ json: String, mature: Bool = false) throws -> [SteamWorkshopItem] {
            try SteamWorkshopAPIClient.decodeDeveloperCollections(data: Data(json.utf8), featured: feed.collections,
                covers: feed.collectionCovers, membership: ["2852303026": ["71"]], showsMatureContent: mature)
        }
        let result = try cards(json)
        XCTAssertEqual(result.map(\.title), ["Day / Night Cycle Wallpapers", "Winter Wallpapers"])
        XCTAssertEqual(result.compactMap { $0.previewURL?.lastPathComponent }, ["safe.jpg", "winter.jpg"])
        XCTAssertEqual(try cards(json, mature: true).first?.previewURL?.lastPathComponent, "parent.jpg")
        for old in ["Everyone", "431960"] {
            XCTAssertTrue(try cards(json.replacingOccurrences(of: old, with: old == "431960" ? "42" : "Mature"))
                .filter { $0.isVisible(showsMatureContent: false) }.isEmpty)
        }
        let banned = json.replacingOccurrences(of: #""result":9"#, with: #""result":15"#)
        XCTAssertEqual(try cards(banned).map(\.id), ["2852303026"])
        let spoof = json.replacingOccurrences(of: "76561197980238112", with: "42")
        XCTAssertEqual(try cards(spoof).map(\.id), ["1884258271"])
    }

    func testGuestBestOfRequiresAppliedRangeAndMatchingDates() throws {
        let query = SteamWorkshopQuery(sort: .topRated, requiredTags: ["Everyone"], excludedTags: ["Anime"],
                                       cursor: "2", scope: .bestOf(2023))
        let range = try SteamWorkshopAPIClient.yearRange(2023)
        let request = try SteamWorkshopAPIClient.communityRequest(query)
        let url = try XCTUnwrap(request.url)
        XCTAssertTrue(url.absoluteString.contains("created_date_range_filter_start=\(range.lowerBound)"))
        XCTAssertTrue(url.absoluteString.contains("created_date_range_filter_end=\(range.upperBound - 1)"))
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertThrowsError(try SteamWorkshopAPIClient.communityRequest(.init(scope: .bestOf(2015))))
        func snapshot(_ end: Int) throws -> Data {
            let rows = [range.lowerBound - 1, range.lowerBound, range.upperBound - 1, range.upperBound].map {
                #"{"publishedfileid":"\#($0)","consumer_appid":431960,"file_type":0,"time_created":\#($0),"tags":[{"tag":"Everyone"}]}"#
            }
            let json = """
            {"queries":[{"queryKey":["workshop_browse",{"appid":431960,"section":"readytouseitems",
             "date_range_created":{"timestamp_start":\(range.lowerBound),"timestamp_end":\(end)}}],
             "state":{"data":{"eresult":1,"current_page":2,"total_pages":3,"total_count":42,
             "results":[\(rows.joined(separator: ","))]}}}]}
            """
            let data = try JSONSerialization.data(withJSONObject: ["renderContext": ["queryData": json]])
            return Data(#"<script type="application/json" id="valve-ssr-data">"#.utf8) + data + Data("</script>".utf8)
        }
        let page = try SteamWorkshopAPIClient.decodeCommunity(snapshot(range.upperBound - 1), query: query)
        XCTAssertEqual(page.items.map(\.id), [String(range.lowerBound), String(range.upperBound - 1)])
        XCTAssertEqual(page.nextCursor, "3")
        XCTAssertThrowsError(try SteamWorkshopAPIClient.decodeCommunity(snapshot(range.upperBound), query: query))
    }
}
