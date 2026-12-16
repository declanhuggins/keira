import Foundation
import XCTest
@testable import KEIRA

final class SteamWorkshopAccessTests: XCTestCase {
    func testModeMigrationAndExplicitGuestOverride() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(WorkshopAccess.selected(in: defaults, hasKey: false), .guest)
        XCTAssertEqual(WorkshopAccess.selected(in: defaults, hasKey: true), .apiKey)
        for choice in WorkshopAccess.allCases {
            defaults.set(choice.rawValue, forKey: WorkshopAccess.preference)
            XCTAssertEqual(WorkshopAccess.selected(in: defaults, hasKey: true), choice)
        }
    }

    @MainActor func testGuestPausesBothSavedSessionsAndDisconnectPersists() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(WorkshopAccess.guest.rawValue, forKey: WorkshopAccess.preference)
        let account = SteamWorkshopCredentials(defaults: defaults)
        let session = WorkshopDownloadSession(name: "example", id: UUID())
        account.setCommunityConnected(true)
        try account.remember(session)
        XCTAssertTrue(account.usesCommunity)
        XCTAssertEqual(account.activeDownload, session)
        XCTAssertTrue(account.beginDownload())
        XCTAssertFalse(account.beginDownload())
        account.finishDownload()
        account.select(.guest)
        let restored = SteamWorkshopCredentials(defaults: defaults)
        XCTAssertNil(restored.apiKey)
        XCTAssertNil(restored.activeDownload)
        XCTAssertFalse(restored.usesCommunity)
        restored.select(.steam)
        XCTAssertTrue(restored.usesCommunity)
        XCTAssertEqual(restored.activeDownload, session)
        try withTemporaryDirectory { root in
            try restored.disconnectDownload(paths: .init(homeDirectory: root.resolvingSymlinksInPath()))
        }
        restored.setCommunityConnected(false)
        let disconnected = SteamWorkshopCredentials(defaults: defaults)
        XCTAssertEqual(disconnected.access, .guest)
        XCTAssertNil(disconnected.downloadSession)
        XCTAssertFalse(disconnected.communityConnected)
    }

    func testSteamBrowserDestinationRestrictions() throws {
        XCTAssertNil(SteamSubscriptionControl.script(id: "1'); bad()", inline: true))
        XCTAssertTrue(SteamCommunitySite.permits(SteamCommunitySite.profile))
        XCTAssertTrue(SteamCommunitySite.isProfile(URL(string: "https://steamcommunity.com/id/name/")!))
        XCTAssertFalse(SteamCommunitySite.isProfile(URL(string: "https://steamcommunity.com/login/home/")!))
        for url in ["http://steamcommunity.com/my/", "https://steamcommunity.com.example.org/",
                    "https://user@steamcommunity.com/", "steam://open/main", "https://steamcommunity.com:9000/"] {
            XCTAssertFalse(SteamCommunitySite.permits(try XCTUnwrap(URL(string: url))))
        }
    }

    func testOnlyExplicitSetupCanAskForQRApproval() throws {
        let setup = try WorkshopDownload.Operation.authorize.arguments(root: "/tmp/test")
        XCTAssertTrue(setup.contains("-qr"))
        XCTAssertTrue(setup.contains("-manifest-only"))
        XCTAssertFalse(setup.contains("-pubfile"))
        let verify = try WorkshopDownload.Operation.verify("user_82").arguments(root: "/tmp/test")
        let first = try WorkshopDownload.Operation.download("user_82", "123").arguments(root: "/tmp/test")
        let second = try WorkshopDownload.Operation.download("user_82", "456").arguments(root: "/tmp/test")
        for args in [verify, first, second] {
            XCTAssertTrue(args.contains("-remember-password"))
            XCTAssertTrue(args.contains("-username"))
            XCTAssertFalse(args.contains("-password"))
            XCTAssertFalse(args.contains("-qr"))
        }
        XCTAssertTrue(verify.contains("-manifest-only"))
        XCTAssertTrue(first.contains("/tmp/test/123"))
        XCTAssertTrue(second.contains("/tmp/test/456"))
        XCTAssertThrowsError(try WorkshopDownload.Operation.download("-qr", "123").arguments(root: "/tmp/test"))
        XCTAssertThrowsError(try WorkshopDownload.Operation.download("example", "../123").arguments(root: "/tmp/test"))
    }

    func testDisconnectOnlyRemovesSelectedSession() throws {
        try withTemporaryDirectory { root in
            let paths = KEIRAFileSystemPaths(homeDirectory: root.resolvingSymlinksInPath())
            let one = WorkshopDownloadSession(name: "user_1", id: UUID())
            let two = WorkshopDownloadSession(name: "user_2", id: UUID())
            try WorkshopDownload.prepareDirectory(one.home(in: paths))
            try WorkshopDownload.prepareDirectory(two.home(in: paths))
            try one.remove(in: paths)
            XCTAssertFalse(FileManager.default.fileExists(atPath: one.home(in: paths).path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: two.home(in: paths).path))
            try FileManager.default.createSymbolicLink(at: one.home(in: paths), withDestinationURL: two.home(in: paths))
            XCTAssertThrowsError(try one.remove(in: paths))
            XCTAssertTrue(FileManager.default.fileExists(atPath: two.home(in: paths).path))
        }
    }

    func testPublicListingHasNoCredentialAndRejectsMismatchedItems() throws {
        let query = SteamWorkshopQuery(searchText: "C++ & tea", sort: .mostSubscribed, requiredTags: ["Everyone"],
                                       excludedTags: ["Anime"], cursor: "2")
        let request = try SteamWorkshopAPIClient.communityRequest(query)
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.host, "steamcommunity.com")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertNil(request.value(forHTTPHeaderField: "x-webapi-key"))
        XCTAssertTrue(url.absoluteString.contains("C%2B%2B%20%26%20tea"))
        XCTAssertTrue(url.absoluteString.contains("browsesort=totaluniquesubscribers"))
        let html = try CommunityFixture.page(number: 2)
        let page = try SteamWorkshopAPIClient.decodeCommunity(html, query: query)
        XCTAssertEqual(page.items.map(\.id), ["102"])
        XCTAssertEqual(page.nextCursor, "3")
        XCTAssertThrowsError(try SteamWorkshopAPIClient.decodeCommunity(html, query: .init()))
        XCTAssertThrowsError(try SteamWorkshopAPIClient.decodeCommunity(Data("login".utf8), query: query))
    }

    @MainActor func testSteamLoginKeepsLaterPageSelection() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CommunityFixture.self]
        let store = SteamWorkshopDiscoveryStore(client: .init(session: URLSession(configuration: config)))
        store.updateCredentialRevision(1)
        store.clearFilters()
        store.searchText = "rain"
        await store.refresh(apiKey: nil, communityPages: true)
        await store.loadMore(apiKey: nil)
        store.selectedItem = store.items.first { $0.id == "102" }
        store.updateCredentialRevision(2, stayingPublic: true)
        await store.refresh(apiKey: nil, communityPages: true)
        XCTAssertEqual(store.selectedItem?.id, "102")
        XCTAssertEqual(store.searchText, "rain")
    }

    @MainActor func testGuestScrollingAndFirstPageCache() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CommunityFixture.self]
        let store = SteamWorkshopDiscoveryStore(client: .init(session: URLSession(configuration: config)))
        store.clearFilters()
        store.setFilterState(.excluded, for: "Anime")
        await store.refresh(apiKey: nil, communityPages: true)
        XCTAssertTrue(store.usesTrendingPeriod)
        XCTAssertFalse(store.showingFeaturedFallback)
        XCTAssertEqual(store.items.map(\.id), ["101"])
        await store.loadMore(apiKey: nil)
        await store.loadMore(apiKey: nil)
        XCTAssertEqual(store.items.map(\.id), ["101", "102", "103"])
        XCTAssertNil(store.nextCursor)
        await store.refresh(apiKey: nil, communityPages: true)
        XCTAssertEqual(store.items.map(\.id), ["101"])
        XCTAssertEqual(store.nextCursor, "2")
    }
}

private final class CommunityFixture: URLProtocol, @unchecked Sendable {
    static func page(number: Int) throws -> Data {
        let rows = [
            #"{"publishedfileid":"10\#(number)","consumer_appid":431960,"file_type":0,"tags":[{"tag":"Everyone"}]}"#,
            #"{"publishedfileid":"200","consumer_appid":1,"file_type":0,"tags":[{"tag":"Everyone"}]}"#,
            #"{"publishedfileid":"201","consumer_appid":431960,"file_type":0,"tags":[{"tag":"Mature"}]}"#,
            #"{"publishedfileid":"202","consumer_appid":431960,"file_type":0,"tags":[{"tag":"Everyone"},{"tag":"Anime"}]}"#,
            #"{"publishedfileid":"203","consumer_appid":431960,"file_type":2,"tags":[{"tag":"Everyone"}]}"#
        ]
        let json = """
        {"queries":[{"queryKey":["workshop_browse",{"appid":431960,"section":"readytouseitems"},1],
        "state":{"data":{"eresult":1,"current_page":\(number),"total_pages":3,"total_count":15,
        "results":[\(rows.joined(separator: ","))]}}}]}
        """
        let payload = try JSONSerialization.data(withJSONObject: ["renderContext": ["queryData": json]])
        return Data(#"<script type="application/json" id="valve-ssr-data" nonce="abc">"#.utf8)
            + payload + Data("</script>".utf8)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let number = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "p" })?.value.flatMap(Int.init)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! Self.page(number: number ?? 0))
        client?.urlProtocolDidFinishLoading(self)
    }
}
