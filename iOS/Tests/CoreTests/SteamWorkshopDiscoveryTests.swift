import Foundation
import Testing
@testable import KEIRACore

@Suite(.serialized)
struct SteamWorkshopDiscoveryTests {
    @Test func browsesSearchHTMLThenBatchEnrichesInSourceOrder() async throws {
        let recorder = DiscoveryRequestRecorder()
        let html = #"""
        <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=111">one</a>
        <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=111&amp;duplicate=1">duplicate</a>
        <script>"https:\/\/steamcommunity.com\/sharedfiles\/filedetails\/?id=222"</script>
        <a href="https://evil.example/sharedfiles/filedetails/?id=333">wrong host</a>
        <a href="/sharedfiles/filedetails/?id=000444">not canonical</a>
        <a href="/sharedfiles/filedetails/?id=555suffix">not numeric</a>
        """#
        DiscoveryURLProtocol.handler = { request in
            recorder.record(request)
            switch (request.url?.host, request.httpMethod) {
            case ("steamcommunity.com", "GET"):
                return try discoveryResponse(
                    for: request,
                    body: Data(html.utf8),
                    contentType: "text/html; charset=utf-8"
                )
            case ("api.steampowered.com", "POST"):
                return try discoveryResponse(
                    for: request,
                    body: Data(#"{"response":{"publishedfiledetails":[{"publishedfileid":"222","result":1,"consumer_app_id":431960,"visibility":0,"banned":0,"title":"Second","description":"Two","preview_url":"https://images.steamusercontent.com/ugc/222/preview.jpg","content_descriptors":[],"tags":[{"tag":"Everyone"}]},{"publishedfileid":"111","result":1,"consumer_app_id":431960,"visibility":0,"banned":0,"title":"First","description":"One","preview_url":"https://images.steamusercontent.com/ugc/111/preview.jpg","tags":[{"tag":"Scene"}]}]}}"#.utf8)
                )
            default:
                throw URLError(.unsupportedURL)
            }
        }
        defer { DiscoveryURLProtocol.handler = nil }

        let query = SteamWorkshopBrowseQuery(
            searchText: "  neon\ncity  ",
            sort: .mostRecent,
            requiredTags: ["Portrait 1080 x 1920"],
            excludedTags: ["Mature"],
            page: 2
        )
        let page = try await SteamWorkshopClient(session: discoverySession()).browse(query)

        #expect(page.query == query)
        #expect(page.items.map(\.id.rawValue) == ["111", "222"])
        #expect(page.items.map(\.contentRating) == [.mature, .everyone])
        #expect(page.items[1].previewURL?.host == "images.steamusercontent.com")
        #expect(!page.hasMore)
        #expect(page.nextQuery == nil)

        let requests = recorder.requests
        #expect(requests.count == 2)
        let browse = try #require(requests.first)
        #expect(browse.url?.scheme == "https")
        #expect(browse.url?.host == "steamcommunity.com")
        #expect(browse.url?.path == "/workshop/browse")
        let browseURL = try #require(browse.url)
        let browseComponents = try #require(
            URLComponents(url: browseURL, resolvingAgainstBaseURL: false)
        )
        let browseQuery = Dictionary(
            uniqueKeysWithValues: browseComponents
                .queryItems?.compactMap { item in item.value.map { (item.name, $0) } } ?? []
        )
        #expect(browseQuery["appid"] == "431960")
        #expect(browseQuery["browsesort"] == "mostrecent")
        #expect(browseQuery["actualsort"] == "mostrecent")
        #expect(browseQuery["section"] == "readytouseitems")
        #expect(browseQuery["p"] == "2")
        #expect(browseQuery["searchtext"] == "neon city")
        #expect(browseQuery["requiredtags[]"] == "Portrait 1080 x 1920")
        #expect(browseQuery["excludedtags[]"] == "Mature")
        #expect(browseQuery["days"] == nil)

        _ = try #require(requests.last)
        let form = requestForm(recorder.bodies.last ?? nil)
        #expect(form["itemcount"] == "2")
        #expect(form["publishedfileids[0]"] == "111")
        #expect(form["publishedfileids[1]"] == "222")
    }

    @Test func filtersWrongWorkshopAndModeratedItemsAndFailsRatingClosed() async throws {
        let hugeTitle = String(repeating: "🫧", count: SteamWorkshopClient.maximumTitleBytes)
        let html = (1 ... 5).map {
            #"<a href="/sharedfiles/filedetails/?id=\#($0)11">item</a>"#
        }.joined()
        DiscoveryURLProtocol.handler = { request in
            if request.url?.host == "steamcommunity.com" {
                return try discoveryResponse(for: request, body: Data(html.utf8), contentType: "text/html")
            }
            let body = #"{"response":{"publishedfiledetails":[{"publishedfileid":"111","result":1,"consumer_app_id":431960,"visibility":0,"banned":0,"title":"Good","tags":[{"tag":"Everyone"}]},{"publishedfileid":"211","result":1,"consumer_app_id":999,"visibility":0,"banned":0,"title":"Wrong","tags":[{"tag":"Everyone"}]},{"publishedfileid":"311","result":1,"consumer_app_id":431960,"visibility":0,"banned":1,"title":"Banned","tags":[{"tag":"Everyone"}]},{"publishedfileid":"411","result":1,"consumer_app_id":431960,"visibility":1,"banned":0,"title":"Private","tags":[{"tag":"Everyone"}]},{"publishedfileid":"511","result":1,"consumer_app_id":431960,"visibility":0,"banned":0,"title":"\#(hugeTitle)","preview_url":"https://user:pass@images.steamusercontent.com/ugc/511/preview.jpg","content_descriptors":"malformed","tags":[{"tag":"Everyone"}]}]}}"#
            return try discoveryResponse(for: request, body: Data(body.utf8))
        }
        defer { DiscoveryURLProtocol.handler = nil }

        let page = try await SteamWorkshopClient(session: discoverySession()).browse()
        #expect(page.items.map(\.id.rawValue) == ["111", "511"])
        #expect(page.items[0].contentRating == .everyone)
        #expect(page.items[1].contentRating == .mature)
        #expect(page.items[1].title.utf8.count <= SteamWorkshopClient.maximumTitleBytes)
        #expect(page.items[1].previewURL == nil)
    }

    @Test func rejectsUncorrelatedBatchDetails() async throws {
        DiscoveryURLProtocol.handler = { request in
            if request.url?.host == "steamcommunity.com" {
                return try discoveryResponse(
                    for: request,
                    body: Data(#"<a href="/sharedfiles/filedetails/?id=111">item</a>"#.utf8),
                    contentType: "text/html"
                )
            }
            return try discoveryResponse(
                for: request,
                body: Data(#"{"response":{"publishedfiledetails":[{"publishedfileid":"999","result":1,"consumer_app_id":431960,"visibility":0,"banned":0}]}}"#.utf8)
            )
        }
        defer { DiscoveryURLProtocol.handler = nil }

        await #expect(throws: SteamWorkshopError.invalidResponse) {
            try await SteamWorkshopClient(session: discoverySession()).browse()
        }
    }

    @Test func boundsCommunityResponsesBeforeParsing() async throws {
        let requestCount = LockedInteger()
        DiscoveryURLProtocol.handler = { request in
            requestCount.increment()
            return try discoveryResponse(
                for: request,
                body: Data(),
                contentType: "text/html",
                declaredLength: SteamWorkshopClient.maximumBrowseResponseBytes + 1
            )
        }
        defer { DiscoveryURLProtocol.handler = nil }

        await #expect(throws: SteamWorkshopError.invalidResponse) {
            try await SteamWorkshopClient(session: discoverySession()).browse()
        }
        #expect(requestCount.value == 1)
    }

    @Test func rejectsRedirectAndMismatchedResponseHosts() async throws {
        DiscoveryURLProtocol.handler = { request in
            try discoveryResponse(
                for: request,
                status: 302,
                body: Data(),
                contentType: "text/html",
                headers: ["Location": "https://example.com/redirect"]
            )
        }
        await #expect(throws: SteamWorkshopError.invalidResponse) {
            try await SteamWorkshopClient(session: discoverySession()).browse()
        }

        DiscoveryURLProtocol.handler = { request in
            try discoveryResponse(
                for: request,
                body: Data("no results".utf8),
                contentType: "text/html",
                responseURL: try #require(
                    URLComponents(string: "https://example.com/workshop/browse/")?.url
                )
            )
        }
        defer { DiscoveryURLProtocol.handler = nil }
        await #expect(throws: SteamWorkshopError.invalidResponse) {
            try await SteamWorkshopClient(session: discoverySession()).browse()
        }
    }

    @Test func capsDeduplicatedPageAndReturnsStablePaginationInput() async throws {
        let recorder = DiscoveryRequestRecorder()
        let html = (1 ... 35).flatMap { value in
            [
                #"<a href="/sharedfiles/filedetails/?id=\#(value)">item</a>"#,
                #"<a href="/sharedfiles/filedetails/?id=\#(value)">duplicate</a>"#,
            ]
        }.joined()
        let details = (1 ... SteamWorkshopClient.maximumBrowseItemCount).map { value in
            #"{"publishedfileid":"\#(value)","result":1,"consumer_app_id":431960,"visibility":0,"banned":0,"title":"Item \#(value)","tags":[{"tag":"Everyone"}]}"#
        }.joined(separator: ",")
        DiscoveryURLProtocol.handler = { request in
            recorder.record(request)
            if request.url?.host == "steamcommunity.com" {
                return try discoveryResponse(for: request, body: Data(html.utf8), contentType: "text/html")
            }
            return try discoveryResponse(
                for: request,
                body: Data(#"{"response":{"publishedfiledetails":[\#(details)]}}"#.utf8)
            )
        }
        defer { DiscoveryURLProtocol.handler = nil }

        let rawSearch = " \u{0}\(String(repeating: "é", count: 300)) "
        let boundedQuery = SteamWorkshopBrowseQuery(
            searchText: rawSearch,
            sort: .trending,
            page: 3
        )
        #expect(boundedQuery.searchText.utf8.count <= SteamWorkshopBrowseQuery.maximumSearchTextBytes)
        #expect(!boundedQuery.searchText.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains))

        let page = try await SteamWorkshopClient(session: discoverySession()).browse(boundedQuery)
        #expect(page.items.count == SteamWorkshopClient.maximumBrowseItemCount)
        #expect(page.items.first?.id.rawValue == "1")
        #expect(page.items.last?.id.rawValue == "30")
        #expect(page.hasMore)
        #expect(page.nextQuery?.page == 4)
        #expect(page.nextQuery?.searchText == boundedQuery.searchText)
        #expect(page.nextQuery?.sort == boundedQuery.sort)
        #expect(page.nextQuery?.requiredTags == boundedQuery.requiredTags)
        #expect(page.nextQuery?.excludedTags == boundedQuery.excludedTags)

        _ = try #require(recorder.requests.last)
        let form = requestForm(recorder.bodies.last ?? nil)
        #expect(form["itemcount"] == "30")
        #expect(form["publishedfileids[29]"] == "30")
        #expect(form["publishedfileids[30]"] == nil)

        let lastQuery = SteamWorkshopBrowseQuery(page: Int.max)
        #expect(lastQuery.page == SteamWorkshopBrowseQuery.maximumPage)
        #expect(lastQuery.nextPage == nil)
    }
}

private final class DiscoveryURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> DiscoveryStubResponse)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.resourceUnavailable) }
            let stub = try handler(request)
            client?.urlProtocol(self, didReceive: stub.response, cacheStoragePolicy: .notAllowed)
            if !stub.body.isEmpty { client?.urlProtocol(self, didLoad: stub.body) }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private struct DiscoveryStubResponse: @unchecked Sendable {
    let response: HTTPURLResponse
    let body: Data
}

private func discoverySession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [DiscoveryURLProtocol.self]
    return URLSession(configuration: configuration)
}

private func discoveryResponse(
    for request: URLRequest,
    status: Int = 200,
    body: Data,
    contentType: String = "application/json",
    declaredLength: Int? = nil,
    headers additionalHeaders: [String: String] = [:],
    responseURL: URL? = nil
) throws -> DiscoveryStubResponse {
    guard let url = responseURL ?? request.url else { throw URLError(.badURL) }
    var headers = additionalHeaders
    headers["Content-Type"] = contentType
    headers["Content-Length"] = String(declaredLength ?? body.count)
    guard let response = HTTPURLResponse(
        url: url,
        statusCode: status,
        httpVersion: "HTTP/1.1",
        headerFields: headers
    ) else {
        throw URLError(.badServerResponse)
    }
    return DiscoveryStubResponse(response: response, body: body)
}

private func requestForm(_ data: Data?) -> [String: String] {
    guard let data,
          let source = String(data: data, encoding: .utf8),
          let items = URLComponents(string: "?\(source)")?.queryItems else {
        return [:]
    }
    return Dictionary(uniqueKeysWithValues: items.compactMap { item in
        item.value.map { (item.name, $0) }
    })
}

private final class DiscoveryRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedRequests: [URLRequest] = []
    private var storedBodies: [Data?] = []

    var requests: [URLRequest] { lock.withLock { storedRequests } }
    var bodies: [Data?] { lock.withLock { storedBodies } }

    func record(_ request: URLRequest) {
        let body = request.httpBody ?? request.httpBodyStream.flatMap(Self.read)
        lock.withLock {
            storedRequests.append(request)
            storedBodies.append(body)
        }
    }

    private static func read(_ stream: InputStream) -> Data? {
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { return nil }
            if count == 0 { return result }
            result.append(contentsOf: buffer.prefix(count))
        }
    }
}

private final class LockedInteger: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue = 0

    var value: Int { lock.withLock { storedValue } }
    func increment() { lock.withLock { storedValue += 1 } }
}
