import Foundation
import os
import XCTest
@testable import KEIRA

private final class PublicWorkshopFixture: URLProtocol, @unchecked Sendable {
    static let counts = OSAllocatedUnfairLock(initialState: [String: Int]())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        if let token = request.value(forHTTPHeaderField: "X-Fixture-ID") {
            Self.counts.withLock { $0[token, default: 0] += 1 }
        }
        let url = request.url!
        XCTAssertEqual(url.host, "api.steampowered.com")
        let response: String
        if url.path.contains("QueryFiles") {
            XCTAssertNotNil(request.value(forHTTPHeaderField: "x-webapi-key"))
            response = #"{"publishedfiledetails":[{"publishedfileid":"88","title":"Steam","tags":[{"tag":"Everyone"},{"tag":"Approved"}]}]}"#
        } else {
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-webapi-key"))
            XCTAssertNil(url.query)
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while true {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(contentsOf: buffer.prefix(count))
                }
            }
            let form = URLComponents(string: "?" + String(decoding: data, as: UTF8.self))
            let ids = (form?.queryItems ?? []).filter { $0.name.hasPrefix("publishedfileids[") }.compactMap(\.value)
            XCTAssertTrue((1...100).contains(ids.count))
            XCTAssertEqual(Set(ids).count, ids.count)
            if url.path.contains("GetCollectionDetails") {
                response = """
                {"collectiondetails":[{"result":1,"publishedfileid":"2833488043","children":[
                 {"filetype":0,"sortorder":2,"publishedfileid":"10000001"},
                 {"filetype":0,"sortorder":1,"publishedfileid":"10000002"},
                 {"filetype":0,"sortorder":3,"publishedfileid":"10000001"},
                 {"filetype":0,"sortorder":4,"publishedfileid":"10000003"},
                 {"filetype":0,"sortorder":5,"publishedfileid":"10000004"},
                 {"filetype":0,"sortorder":6,"publishedfileid":"10000005"},
                 {"filetype":2,"sortorder":7,"publishedfileid":"10000006"}]}]}
                """
            } else {
                XCTAssertTrue(url.path.contains("GetPublishedFileDetails"))
                let rows = ids.reversed().map { id -> String in
                    let names = ["2833488043": "Set", "10000001": "Ocean", "10000002": "Forest",
                                 "10000003": "Hidden", "10000004": "Different game", "10000005": "Unrated"]
                    guard let title = names[id] else { return #"{"result":9}"# }
                    let rating = id == "10000003" ? "Mature" : id == "10000005" ? "Unknown" : "Everyone"
                    let tags = id == "2833488043" ? "" : #",{"tag":"Scene"},{"tag":"Approved"}"#
                    return """
                    {"result":1,"creator":"76561197980238112","publishedfileid":"\(id)","title":"\(title)",
                     "consumer_app_id":\(id == "10000004" ? 2 : 431960),"tags":[{"tag":"\(rating)"}\(tags)]}
                    """
                }
                response = #"{"publishedfiledetails":[\#(rows.joined(separator: ","))]}"#
            }
        }
        let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"response":\#(response)}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class PublicWorkshopDiscoveryTests: XCTestCase {
    private func makeStore() -> (SteamWorkshopDiscoveryStore, String) {
        let token = UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Fixture-ID": token]
        config.protocolClasses = [PublicWorkshopFixture.self]
        let session = URLSession(configuration: config)
        return (SteamWorkshopDiscoveryStore(client: .init(session: session)), token)
    }

    func testPublicGridUsesSafeOrderedMembersAndLocalSearch() async {
        let (store, token) = makeStore()
        await store.refresh(apiKey: nil)
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.items.map(\.title), ["Forest", "Ocean"])
        XCTAssertTrue(store.items.allSatisfy(\.hasFullDetails))
        XCTAssertFalse(store.usesTrendingPeriod)
        XCTAssertFalse(store.availableSorts.contains(.topRated))
        store.searchText = "Scene"
        await store.refresh(apiKey: nil)
        XCTAssertEqual(store.items.count, 2)
        store.searchText = ""
        let count = PublicWorkshopFixture.counts.withLock { $0[token, default: 0] }
        XCTAssertGreaterThan(count, 0)
        store.openCollections()
        await store.refresh(apiKey: nil)
        guard let set = store.items.first else { return XCTFail("Missing collection") }
        XCTAssertTrue(set.isCollection)
        store.openCollection(set)
        await store.refresh(apiKey: nil)
        XCTAssertEqual(store.items.map(\.title), ["Forest", "Ocean"])
        store.goBack()
        store.goBack()
        store.searchText = "oce"
        await store.refresh(apiKey: nil)
        XCTAssertEqual(store.items.map(\.title), ["Ocean"])
        store.setFilterState(.excluded, for: "Scene")
        await store.refresh(apiKey: nil)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(count, PublicWorkshopFixture.counts.withLock { $0[token] })
    }

    func testDirectLookupWorksWithAndWithoutKeyAndRejectsOtherGames() async {
        let (store, _) = makeStore()
        store.searchText = "https://steamcommunity.com/sharedfiles/filedetails/?id=10000001&foo=1"
        await store.refresh(apiKey: nil)
        XCTAssertEqual(store.items.map(\.title), ["Ocean"])
        store.searchText = "10000002"
        await store.refresh(apiKey: String(repeating: "A", count: 32))
        XCTAssertEqual(store.items.map(\.title), ["Forest"])
        store.searchText = "10000003"
        await store.refresh(apiKey: nil)
        XCTAssertTrue(store.items.isEmpty)
        store.searchText = "10000004"
        await store.refresh(apiKey: nil)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertNotNil(store.errorMessage)
    }

    func testSetLinkOpensIndependentlyOfHomeApprovedFilter() async {
        let (store, _) = makeStore()
        store.searchText = "https://steamcommunity.com/sharedfiles/filedetails/?id=2833488043"
        await store.refresh(apiKey: nil)
        guard let set = store.items.first else { return XCTFail("Missing linked set") }
        XCTAssertTrue(set.isCollection)
        XCTAssertTrue(store.inspectableItems.isEmpty)
        store.openCollection(set)
        await store.refresh(apiKey: nil)
        XCTAssertEqual(store.items.map(\.title), ["Forest", "Ocean"])
        store.setShowsMatureContent(true)
        await store.refresh(apiKey: nil)
        XCTAssertEqual(store.items.map(\.title), ["Forest", "Ocean", "Hidden", "Unrated"])
        store.setShowsMatureContent(false)
        XCTAssertEqual(store.items.map(\.title), ["Forest", "Ocean"])
    }

    func testKeyedSearchCacheReusesOnlySameCredentialAndQuery() async {
        let (store, token) = makeStore()
        store.updateCredentialRevision(1)
        let key = String(repeating: "B", count: 32)
        store.searchText = "test"
        await store.refresh(apiKey: key)
        XCTAssertEqual(store.items.map(\.title), ["Steam"])
        let count = PublicWorkshopFixture.counts.withLock { $0[token, default: 0] }
        XCTAssertGreaterThan(count, 0)
        await store.refresh(apiKey: key)
        XCTAssertEqual(store.items.map(\.title), ["Steam"])
        XCTAssertEqual(count, PublicWorkshopFixture.counts.withLock { $0[token] })
        store.updateCredentialRevision(2)
        XCTAssertTrue(store.items.isEmpty)
        await store.refresh(apiKey: key)
        XCTAssertEqual(count + 1, PublicWorkshopFixture.counts.withLock { $0[token] })
    }

    func testOnlyCanonicalSteamLinksOrLongIDsUseDirectLookup() {
        XCTAssertEqual(WorkshopLinks.lookupID("https://steamcommunity.com/workshop/filedetails?id=12345678"), "12345678")
        for text in ["2024", "0000001", "https://example.com/sharedfiles/filedetails/?id=12345678",
                     "https://steamcommunity.com/sharedfiles/filedetails/?id=1&id=2",
                     "https://steamcommunity.com@invalid.com/sharedfiles/filedetails/?id=12345678"] {
            XCTAssertNil(WorkshopLinks.lookupID(text))
        }
        let url = WorkshopLinks.browseURL(search: "flowers & sky", collections: false, everyoneOnly: true)
        XCTAssertEqual(url.host, "steamcommunity.com")
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(fields?.first { $0.name == "searchtext" }?.value, "flowers & sky")
        XCTAssertEqual(fields?.first { $0.name == "requiredtags[]" }?.value, "Everyone")
    }
}
