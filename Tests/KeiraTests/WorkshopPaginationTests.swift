import AppKit
import SwiftUI
import XCTest
@testable import Keira

private final class WorkshopPaginationFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let input = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value ?? ""
        let payload = try! JSONSerialization.jsonObject(with: Data(input.utf8)) as! [String: Any]
        let cursor = payload["cursor"] as? String ?? ""
        let next: String
        let id: String
        switch cursor {
        case "hidden": (next, id) = ("more", "91")
        case "more": (next, id) = ("last", "92")
        case "last": (next, id) = ("hidden", "93")
        case "7": (next, id) = ("8", "92")
        default: (next, id) = (String((Int(cursor) ?? 0) + 1), "91")
        }
        let data = Data("""
        {"response":{"total":500,"next_cursor":"\(next)","publishedfiledetails":[
          {"publishedfileid":"\(id)","title":"Result","tags":[{"tag":"Approved"},{"tag":"\(id == "91" ? "Mature" : "Everyone")"}]},
          {"publishedfileid":"1","title":"Overlap","tags":[{"tag":"Approved"},{"tag":"Everyone"}]}
        ]}}
        """.utf8)
        let response = HTTPURLResponse(url: url, statusCode: cursor == "fail" ? 429 : 200,
                                       httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private struct TestGrid: View {
    let store: SteamWorkshopDiscoveryStore
    let key: String

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible())], spacing: 0) {
                ForEach(0..<(20 * store.items.count), id: \.self) { _ in Color.gray.frame(height: 50) }
            }
            if let cursor = store.nextCursor {
                WorkshopPageControl(loaded: store.items.count, total: store.total,
                                    loading: store.isLoadingMore, retry: store.errorMessage != nil,
                                    preloadBoundary: 400) {
                    await store.loadMore(apiKey: key)
                }
                .id(cursor)
            }
        }
    }
}

@MainActor
final class WorkshopPaginationTests: XCTestCase {
    private let key = String(repeating: "A", count: 32)

    private func makeStore(cursor: String) async -> SteamWorkshopDiscoveryStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkshopPaginationFixture.self]
        let store = SteamWorkshopDiscoveryStore(client: .init(session: URLSession(configuration: config)))
        store.sort = .newest
        await store.refresh(apiKey: key)
        store.install(.init(items: store.items, total: 500, nextCursor: cursor), for: store.querySignature)
        return store
    }

    func testScrollLoadsPastFilteredPageAndStopsAtRepeatedCursor() async throws {
        let store = await makeStore(cursor: "hidden")
        XCTAssertEqual(store.items.map(\.id), ["1"])
        let host = NSHostingView(rootView: TestGrid(store: store, key: key))
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -15000, y: -15000, width: 360, height: 300),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        func scrollView(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap { scrollView($0) }.first
        }
        let scroll = try XCTUnwrap(scrollView(host))
        let clip = scroll.contentView
        XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).bounds.height, 1000)
        await Task.yield()
        XCTAssertFalse(store.isLoadingMore)
        XCTAssertEqual(store.nextCursor, "hidden")
        func scrollNearEnd(y: CGFloat, from cursor: String) async {
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
            let deadline = ContinuousClock.now + .seconds(3)
            while store.nextCursor == cursor && ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                await Task.yield()
            }
            host.layoutSubtreeIfNeeded()
        }

        // The footer is still just below the 300-point viewport on each scroll.
        await scrollNearEnd(y: 650, from: "hidden")
        XCTAssertEqual(store.items.map(\.id), ["1", "92"])
        XCTAssertEqual(store.nextCursor, "last")
        XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).bounds.height, 2000)
        await scrollNearEnd(y: 1650, from: "last")
        XCTAssertEqual(store.items.map(\.id), ["1", "92", "93"])
        XCTAssertNil(store.nextCursor)
        XCTAssertNil(store.errorMessage)
    }

    func testPagingFailurePreservesResultsAndCursorAndNewSearchCannotReuseIt() async {
        let store = await makeStore(cursor: "fail")
        await store.loadMore(apiKey: key)
        XCTAssertNotNil(store.errorMessage)
        XCTAssertEqual(store.nextCursor, "fail")
        XCTAssertEqual(store.items.map(\.id), ["1"])
        XCTAssertFalse(store.isLoadingMore)
        store.install(.init(items: store.items, total: 500, nextCursor: "more"), for: store.querySignature)
        store.searchText = "different"
        await store.loadMore(apiKey: key)
        XCTAssertEqual(store.items.map(\.id), ["1"])
        XCTAssertEqual(store.nextCursor, "more")
    }

    func testAdvancingEmptyPagesPauseAutomaticRequestsWithoutLosingTheNextCursor() async {
        let store = await makeStore(cursor: "2")
        await store.loadMore(apiKey: key)
        XCTAssertNotNil(store.errorMessage)
        XCTAssertEqual(store.nextCursor, "7")
        await store.loadMore(apiKey: key)
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.nextCursor, "8")
        XCTAssertEqual(store.items.map(\.id), ["1", "92"])
    }
}
