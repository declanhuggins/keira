import Foundation
import os
import XCTest
@testable import Keira

private final class CreatorFixture: URLProtocol, @unchecked Sendable {
    struct State {
        var summaries: [Set<String>] = []
        var details = 0
        var pages = 0
        var holdFirstPage = false
        var holdDetails = false
        var pending: CreatorFixture?
    }

    static let sessions = OSAllocatedUnfairLock(initialState: [String: State]())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let token = request.value(forHTTPHeaderField: "X-Fixture-ID")!
        let url = request.url!
        XCTAssertEqual(url.host, "api.steampowered.com")
        let input = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value ?? ""
        if url.path.contains("GetPublishedFileDetails") {
            XCTAssertNil(request.value(forHTTPHeaderField: "x-webapi-key"))
            let hold = Self.sessions.withLock { sessions -> Bool in
                sessions[token, default: State()].details += 1
                guard sessions[token]?.holdDetails == true, sessions[token]?.details == 1 else { return false }
                sessions[token]?.pending = self
                return true
            }
            if !hold { finishDetails() }
        } else if url.path.contains("GetPlayerSummaries") {
            XCTAssertNotNil(request.value(forHTTPHeaderField: "x-webapi-key"))
            let ids = Set(input.components(separatedBy: ","))
            Self.sessions.withLock { $0[token, default: State()].summaries.append(ids) }
            respond("""
            {"players":[{"steamid":"42","personaname":"Studio"}, {"steamid":"43","personaname":"River"},
                        {"steamid":"88","personaname":"Other"}]}
            """)
        } else if url.path.contains("GetUserFiles") {
            XCTAssertNotNil(request.value(forHTTPHeaderField: "x-webapi-key"))
            let hold = Self.sessions.withLock { sessions -> Bool in
                sessions[token, default: State()].pages += 1
                guard sessions[token]?.holdFirstPage == true, sessions[token]?.pages == 1 else { return false }
                sessions[token]?.pending = self
                return true
            }
            if !hold { finishPage() }
        } else {
            XCTFail("Unexpected request for \(url.path)")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
        }
    }

    func finishDetails() {
        respond("""
        {"publishedfiledetails":[
          {"result":1,"publishedfileid":"3","creator":"88","consumer_app_id":9},
          {"result":1,"publishedfileid":"2","creator":"43","consumer_app_id":431960},
          {"result":1,"publishedfileid":"1","creator":"42","consumer_app_id":431960,"tags":[{"tag":"1920x1080"}]}
        ]}
        """)
    }

    func finishPage() {
        respond("""
        {"total":31,"publishedfiledetails":[
          {"publishedfileid":"1","creator":"42","consumer_appid":431960,"tags":[{"tag":"Everyone"}]},
          {"publishedfileid":"2","creator":"42","consumer_appid":431960,"tags":[{"tag":"Mature"}]},
          {"publishedfileid":"3","creator":"43","consumer_appid":431960,"tags":[{"tag":"Everyone"}]}
        ]}
        """)
    }

    private func respond(_ body: String) {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"response\":\(body)}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class WorkshopCreatorLoadingTests: XCTestCase {
    private let key = String(repeating: "A", count: 32)
    private let token = UUID().uuidString

    private var requests: CreatorFixture.State {
        CreatorFixture.sessions.withLock { [token] in $0[token] ?? .init() }
    }

    private func makeStore() -> SteamWorkshopDiscoveryStore {
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Fixture-ID": token]
        config.protocolClasses = [CreatorFixture.self]
        let session = URLSession(configuration: config)
        addTeardownBlock { [token] in
            session.invalidateAndCancel()
            CreatorFixture.sessions.withLock { $0[token] = nil }
        }
        return SteamWorkshopDiscoveryStore(client: .init(session: session))
    }

    func testVisibleTilesBatchNamesAndReuseAcrossFilesAndInspectors() async {
        let store = makeStore()
        let directory = store.creators
        for id in ["42", "43", "0", "42", "invalid", "44"] {
            directory.enqueue(id, apiKey: key)
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while directory.creator(for: "1", creatorID: "42") == nil && ContinuousClock.now < deadline {
            await Task.yield()
        }
        XCTAssertEqual(directory.creator(for: "99", creatorID: "42")?.name, "Studio")
        XCTAssertEqual(directory.creator(for: "1", creatorID: "43")?.name, "River")
        XCTAssertNil(directory.creator(for: "1", creatorID: "88"))
        XCTAssertNil(directory.creator(for: "1", creatorID: "44"))
        await directory.loadNames(["42", "43", "44"], apiKey: key)
        XCTAssertEqual(requests.summaries, [["42", "43", "44"]])
        XCTAssertEqual(requests.details, 0)
        XCTAssertEqual(requests.pages, 0)
    }

    func testLibraryNeighborsResolveTogetherAndKeepTheirOwnResolution() async {
        let directory = makeStore().creators
        await directory.resolveLibraryFile("1", neighbors: ["2", "3"], apiKey: key)
        XCTAssertEqual(directory.resolution(for: "1"), "1920 × 1080")
        XCTAssertEqual(directory.creator(for: "1", creatorID: nil)?.name, "Studio")
        XCTAssertEqual(directory.creator(for: "2", creatorID: nil)?.name, "River")
        XCTAssertNil(directory.creator(for: "3", creatorID: nil))
        await directory.resolveLibraryFile("2", neighbors: ["1"], apiKey: key)
        XCTAssertNil(directory.resolution(for: "2"))
        XCTAssertEqual(requests.details, 1)
        XCTAssertEqual(requests.summaries, [["42", "43"]])
    }

    func testArrowKeySelectionJoinsNeighborLookupEvenWhenWindowMoves() async throws {
        let directory = makeStore().creators
        CreatorFixture.sessions.withLock { [token] in $0[token, default: .init()].holdDetails = true }
        let first = Task { await directory.resolveLibraryFile("1", neighbors: ["2", "3"], apiKey: key) }
        let deadline = ContinuousClock.now + .seconds(3)
        while requests.pending == nil && ContinuousClock.now < deadline { await Task.yield() }
        let pending = try XCTUnwrap(requests.pending)
        first.cancel()
        Task { pending.finishDetails() }
        await directory.resolveLibraryFile("2", neighbors: ["1", "3", "4"], apiKey: key)
        await first.value
        XCTAssertEqual(directory.creator(for: "2", creatorID: nil)?.name, "River")
        XCTAssertEqual(requests.details, 1)
        XCTAssertEqual(requests.summaries, [["42", "43"]])
    }

    func testPreparedProfileAppearsSynchronouslyWithRatingAndPaginationIntact() async {
        let store = makeStore()
        let preview = await store.prepareCreator(id: "42", apiKey: key)
        XCTAssertEqual(preview.map(\.id), ["1"])
        XCTAssertTrue(store.items.isEmpty)
        store.openCreator(id: "42", name: "Studio")
        XCTAssertFalse(store.showsInitialProgress)
        XCTAssertEqual(store.items.map(\.id), ["1"])
        XCTAssertEqual(store.nextCursor, "2")
        await store.refresh(apiKey: key)
        store.goBack()
        store.goForward()
        XCTAssertEqual(store.items.map(\.id), ["1"])
        await store.refresh(apiKey: key)
        XCTAssertEqual(requests.pages, 1)
        await store.refresh(apiKey: key, force: true)
        XCTAssertEqual(requests.pages, 2)
    }

    func testClickDuringPreparationJoinsPendingPage() async throws {
        let store = makeStore()
        CreatorFixture.sessions.withLock { [token] in $0[token, default: .init()].holdFirstPage = true }
        let task = Task { await store.prepareCreator(id: "42", apiKey: key) }
        let deadline = ContinuousClock.now + .seconds(3)
        while requests.pending == nil && ContinuousClock.now < deadline { await Task.yield() }
        let pending = try XCTUnwrap(requests.pending)
        store.openCreator(id: "42", name: "Studio")
        // The main actor runs this release once refresh suspends.
        Task { pending.finishPage() }
        await store.refresh(apiKey: key)
        _ = await task.value
        XCTAssertEqual(store.items.map(\.id), ["1"])
        XCTAssertEqual(requests.pages, 1)
        XCTAssertNil(store.errorMessage)
    }

    func testChangingCredentialsCancelsInFlightPreview() async {
        let store = makeStore()
        store.updateCredentialRevision(1)
        CreatorFixture.sessions.withLock { [token] in $0[token, default: .init()].holdFirstPage = true }
        let task = Task { await store.prepareCreator(id: "42", apiKey: key) }
        let deadline = ContinuousClock.now + .seconds(3)
        while requests.pending == nil && ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertNotNil(requests.pending)
        store.updateCredentialRevision(2)
        let stale = await task.value
        XCTAssertTrue(stale.isEmpty)
        store.openCreator(id: "42", name: "Studio")
        XCTAssertTrue(store.items.isEmpty)
        await store.refresh(apiKey: key)
        XCTAssertEqual(requests.pages, 2)
        XCTAssertEqual(store.items.map(\.id), ["1"])
    }

    func testCredentialAndRatingChangesInvalidatePreparedResults() async {
        let store = makeStore()
        store.updateCredentialRevision(1)
        await store.creators.loadNames(["42"], apiKey: key)
        _ = await store.prepareCreator(id: "42", apiKey: key)
        store.updateCredentialRevision(2)
        XCTAssertNil(store.creators.creator(for: "1", creatorID: "42"))
        store.openCreator(id: "42", name: "Studio")
        XCTAssertTrue(store.showsInitialProgress)
        store.goBack()
        store.setShowsMatureContent(true)
        let unrestricted = await store.prepareCreator(id: "42", apiKey: key)
        XCTAssertEqual(unrestricted.map(\.id), ["1", "2"])
        store.setShowsMatureContent(false)
        store.openCreator(id: "42", name: "Studio")
        XCTAssertTrue(store.items.isEmpty)
        await store.refresh(apiKey: key)
        XCTAssertEqual(store.items.map(\.id), ["1"])
        XCTAssertEqual(requests.pages, 3)
    }
}
