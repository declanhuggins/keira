import CryptoKit
import Foundation
import Testing
@testable import KeiraCore

@Suite(.serialized)
struct CompanionClientContractTests {
    private let token = "test-pairing-token-at-least-twenty-characters"

    @Test func requestsAuthenticatedFullSceneCropPreview() async throws {
        let recorder = RequestRecorder()
        let fullScene = Data("jpeg full desktop scene".utf8)
        StubURLProtocol.handler = { request in
            recorder.record(request)
            return try response(
                for: request,
                body: fullScene,
                contentType: "image/jpeg"
            )
        }
        defer { StubURLProtocol.handler = nil }

        let client = try makeClient()
        let data = try await client.cropPreviewData(
            for: WorkshopIdentifier(parsing: "5678")
        )
        #expect(data == fullScene)
        let request = try #require(recorder.request)
        #expect(request.url?.path == "/v1/renditions/preview")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")
        #expect(request.value(forHTTPHeaderField: "Accept") == "image/jpeg")
        #expect(recorder.body == Data(#"{"itemId":"5678"}"#.utf8))
    }

    @Test func submitsAndCorrelatesWorkshopRequests() async throws {
        let recorder = RequestRecorder()
        StubURLProtocol.handler = { request in
            recorder.record(request)
            return try response(
                for: request,
                status: 201,
                body: Data(#"{"protocolVersion":1,"appId":"431960","created":true,"request":{"itemId":"5678","available":false,"workshopURL":"https://steamcommunity.com/sharedfiles/filedetails/?id=5678"}}"#.utf8)
            )
        }
        defer { StubURLProtocol.handler = nil }

        let client = try makeClient()
        let acquisition = try await client.requestAcquisition(
            WorkshopIdentifier(parsing: "5678")
        )
        #expect(acquisition.itemID.rawValue == "5678")
        #expect(acquisition.state == .queued)
        #expect(acquisition.workshopURL.absoluteString
            == "https://steamcommunity.com/sharedfiles/filedetails/?id=5678")
        let request = try #require(recorder.request)
        #expect(request.url?.path == "/v1/requests")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization")
            == "Bearer test-pairing-token-at-least-twenty-characters")
        #expect(request.value(forHTTPHeaderField: "Content-Type")
            == "application/json; charset=utf-8")
        #expect(recorder.body == Data(#"{"itemId":"5678"}"#.utf8))
    }

    @Test func rejectsUncorrelatedWorkshopResponses() async throws {
        StubURLProtocol.handler = { request in
            try response(
                for: request,
                body: Data(#"{"protocolVersion":1,"appId":"431960","created":true,"request":{"itemId":"9999","available":false,"workshopURL":"https://steamcommunity.com/sharedfiles/filedetails/?id=9999"}}"#.utf8)
            )
        }
        defer { StubURLProtocol.handler = nil }

        let client = try makeClient()
        await #expect(throws: CompanionClientError.invalidResponse) {
            try await client.requestAcquisition(WorkshopIdentifier(parsing: "5678"))
        }
    }

    @Test func pollsQueuedDesktopRequestUntilItBecomesAvailable() async throws {
        StubURLProtocol.handler = { request in
            try response(
                for: request,
                body: Data(#"{"protocolVersion":1,"appId":"431960","generatedAt":"2026-08-14T00:00:00Z","requestCount":1,"requests":[{"itemId":"5678","available":true,"workshopURL":"https://steamcommunity.com/sharedfiles/filedetails/?id=5678"}]}"#.utf8)
            )
        }
        defer { StubURLProtocol.handler = nil }

        let client = try makeClient()
        let acquisition = try await client.acquisitionStatus(
            WorkshopIdentifier(parsing: "5678")
        )
        #expect(acquisition.state == .available)
    }

    @Test func reportsLegacyHostsThatCannotQueueWorkshopRequests() async throws {
        StubURLProtocol.handler = { request in
            try response(for: request, status: 404, body: Data())
        }
        defer { StubURLProtocol.handler = nil }

        let client = try makeClient()
        let acquisition = try await client.requestAcquisition(
            WorkshopIdentifier(parsing: "5678")
        )
        #expect(acquisition.state == .unsupported)
    }

    @Test func syncsPercentSensitivePathsAndVerifiesDigests() async throws {
        let projectData = Data(#"{"title":"Contract Fixture","type":"image","file":"preview image#.jpg","contentrating":"everyone"}"#.utf8)
        let imageData = Data("fixture image bytes".utf8)
        let itemID = "5678"
        let files: [(path: String, data: Data, encodedPath: String)] = [
            ("preview image#.jpg", imageData, "preview%20image%23.jpg"),
            ("project.json", projectData, "project.json"),
        ]
        let manifestFiles = files.map { file in
            CompanionManifestFile(
                path: file.path,
                sizeBytes: Int64(file.data.count),
                modifiedAtMs: 1_710_000_000_000,
                sha256: Self.digest(file.data),
                downloadPath: "/v1/items/\(itemID)/files/\(file.encodedPath)"
            )
        }
        let item = CompanionManifestItem(
            id: itemID,
            title: "Contract Fixture",
            type: "image",
            entrypoint: "preview image#.jpg",
            manifestId: "9007199254740997",
            timeUpdated: "1710000000",
            fileCount: manifestFiles.count,
            sizeBytes: manifestFiles.reduce(0) { $0 + $1.sizeBytes },
            files: manifestFiles
        )
        let manifest = CompanionManifest(
            protocolVersion: 1,
            appId: "431960",
            generatedAt: "2026-08-13T00:00:00Z",
            items: [item],
            warnings: []
        )
        let manifestData = try JSONEncoder().encode(manifest)
        let payloads = Dictionary(uniqueKeysWithValues: files.map {
            ("/v1/items/\(itemID)/files/\($0.path)", $0.data)
        })

        StubURLProtocol.handler = { request in
            guard request.value(forHTTPHeaderField: "Authorization")
                    == "Bearer test-pairing-token-at-least-twenty-characters" else {
                throw URLError(.userAuthenticationRequired)
            }
            if request.url?.path == "/v1/manifest" {
                return try response(for: request, body: manifestData)
            }
            guard let path = request.url?.path, let data = payloads[path] else {
                return try response(for: request, status: 404, body: Data())
            }
            return try response(for: request, body: data, contentType: "application/octet-stream")
        }
        defer { StubURLProtocol.handler = nil }

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: destination) }
        let staleSession = destination
            .appendingPathComponent(".staging", isDirectory: true)
            .appendingPathComponent(".session-00000000-0000-0000-0000-000000000001", isDirectory: true)
            .appendingPathComponent("orphan", isDirectory: true)
        try FileManager.default.createDirectory(at: staleSession, withIntermediateDirectories: true)
        try Data("partial".utf8).write(to: staleSession.appendingPathComponent("partial.bin"))
        let client = try makeClient(destination: destination)
        let project = try await client.sync(itemID: WorkshopIdentifier(parsing: itemID))

        #expect(project.title == "Contract Fixture")
        #expect(project.entryURL?.lastPathComponent == "preview image#.jpg")
        #expect(try project.entryURL.map { try Data(contentsOf: $0) } == imageData)
        #expect(!FileManager.default.fileExists(
            atPath: staleSession.deletingLastPathComponent().path
        ))
    }

    @Test func loadsOnlyManifestVerifiedDesktopArtwork() async throws {
        let imageData = Data("bounded preview bytes".utf8)
        let file = CompanionManifestFile(
            path: "preview.jpg",
            sizeBytes: Int64(imageData.count),
            modifiedAtMs: 1,
            sha256: Self.digest(imageData),
            downloadPath: "/v1/items/5678/files/preview.jpg"
        )
        let item = CompanionManifestItem(
            id: "5678",
            title: "Desktop Artwork",
            type: "scene",
            contentRating: "everyone",
            entrypoint: "wallpaper.png",
            preview: "preview.jpg",
            mobileType: "image",
            mobileOptimized: true,
            manifestId: "1",
            timeUpdated: "1",
            fileCount: 1,
            sizeBytes: Int64(imageData.count),
            files: [file]
        )
        StubURLProtocol.handler = { request in
            #expect(request.url?.path == "/v1/items/5678/files/preview.jpg")
            #expect(request.value(forHTTPHeaderField: "Authorization")
                == "Bearer test-pairing-token-at-least-twenty-characters")
            return try response(for: request, body: imageData, contentType: "image/jpeg")
        }
        defer { StubURLProtocol.handler = nil }

        let data = try await makeClient().previewData(for: item)
        #expect(data == imageData)
    }

    @Test func boundsJSONBeforeDecoding() async throws {
        StubURLProtocol.handler = { request in
            try response(
                for: request,
                body: Data(repeating: 0x20, count: 65 * 1_024)
            )
        }
        defer { StubURLProtocol.handler = nil }

        let client = try makeClient()
        await #expect(throws: CompanionClientError.invalidResponse) {
            try await client.requestAcquisition(WorkshopIdentifier(parsing: "5678"))
        }
    }

    @Test func boundsJSONWhenTheServerUnderreportsItsBodySize() async throws {
        StubURLProtocol.handler = { request in
            try response(
                for: request,
                body: Data(repeating: 0x20, count: 65 * 1_024),
                reportedContentLength: 1
            )
        }
        defer { StubURLProtocol.handler = nil }

        let client = try makeClient()
        await #expect(throws: CompanionClientError.invalidResponse) {
            try await client.requestAcquisition(WorkshopIdentifier(parsing: "5678"))
        }
    }

    @Test func rejectsOversizedRemoteDisplayMetadata() async throws {
        let item = CompanionManifestItem(
            id: "5678",
            title: String(repeating: "x", count: ProjectParser.maximumTitleBytes + 1),
            type: "image",
            contentRating: "everyone",
            manifestId: "1",
            timeUpdated: "1",
            fileCount: 0,
            sizeBytes: 0,
            files: []
        )
        let body = try JSONEncoder().encode(CompanionManifest(
            protocolVersion: 1,
            appId: "431960",
            generatedAt: "2026-08-13T00:00:00Z",
            items: [item],
            warnings: []
        ))
        StubURLProtocol.handler = { request in
            try response(for: request, body: body)
        }
        defer { StubURLProtocol.handler = nil }

        let client = try makeClient()
        await #expect(throws: CompanionClientError.self) {
            try await client.fetchManifest()
        }
    }

    @Test func pairingVerificationRequiresAuthenticatedV1WallpaperEngineManifest() async throws {
        let recorder = RequestRecorder()
        StubURLProtocol.handler = { request in
            recorder.record(request)
            return try response(
                for: request,
                body: Data(#"{"protocolVersion":1,"appId":"999","generatedAt":"2026-08-14T00:00:00Z","items":[],"warnings":[]}"#.utf8)
            )
        }
        defer { StubURLProtocol.handler = nil }

        let client = try makeClient()
        await #expect(throws: CompanionClientError.self) {
            try await client.fetchManifest()
        }
        let request = try #require(recorder.request)
        #expect(request.url?.path == "/v1/manifest")
        #expect(request.value(forHTTPHeaderField: "Authorization")
            == "Bearer test-pairing-token-at-least-twenty-characters")
    }

    @Test func validatesSteamWorkshopOwnershipAndModeration() async throws {
        let body = Data(#"{"response":{"result":1,"resultcount":1,"publishedfiledetails":[{"publishedfileid":"5678","result":1,"consumer_app_id":431960,"visibility":0,"banned":0,"title":"Fixture","description":"A bounded fixture","preview_url":"https://images.steamusercontent.com/ugc/example/preview/","tags":[{"tag":"Image"},{"tag":"Everyone"}]}]}}"#.utf8)
        StubURLProtocol.handler = { request in
            try response(for: request, body: body)
        }
        defer { StubURLProtocol.handler = nil }

        let client = SteamWorkshopClient(session: stubSession())
        let metadata = try await client.details(for: WorkshopIdentifier(parsing: "5678"))
        #expect(metadata.title == "Fixture")
        #expect(metadata.contentRating == .everyone)
        #expect(metadata.previewURL?.host == "images.steamusercontent.com")
    }

    @Test func rejectsBannedAndWrongAppSteamItems() async throws {
        let client = SteamWorkshopClient(session: stubSession())
        StubURLProtocol.handler = { request in
            try response(
                for: request,
                body: Data(#"{"response":{"publishedfiledetails":[{"publishedfileid":"5678","result":1,"consumer_app_id":999,"visibility":0,"banned":0,"tags":[{"tag":"Everyone"}]}]}}"#.utf8)
            )
        }
        await #expect(throws: SteamWorkshopError.wrongWorkshop) {
            try await client.details(for: WorkshopIdentifier(parsing: "5678"))
        }

        StubURLProtocol.handler = { request in
            try response(
                for: request,
                body: Data(#"{"response":{"publishedfiledetails":[{"publishedfileid":"5678","result":1,"consumer_app_id":431960,"visibility":0,"banned":1,"tags":[{"tag":"Everyone"}]}]}}"#.utf8)
            )
        }
        defer { StubURLProtocol.handler = nil }
        await #expect(throws: SteamWorkshopError.itemUnavailable) {
            try await client.details(for: WorkshopIdentifier(parsing: "5678"))
        }
    }

    private func makeClient(destination: URL? = nil) throws -> CompanionClient {
        return try CompanionClient(
            baseURL: #require(URL(string: "http://127.0.0.1:43196")),
            token: token,
            destinationRoot: destination ?? FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true),
            session: stubSession()
        )
    }

    private func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> StubResponse)?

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

private struct StubResponse: @unchecked Sendable {
    let response: HTTPURLResponse
    let body: Data
}

private final class RequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedRequest: URLRequest?
    private var storedBody: Data?

    var request: URLRequest? { lock.withLock { storedRequest } }
    var body: Data? { lock.withLock { storedBody } }

    func record(_ request: URLRequest) {
        let body = request.httpBody ?? request.httpBodyStream.flatMap(Self.read)
        lock.withLock {
            storedRequest = request
            storedBody = body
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

private func response(
    for request: URLRequest,
    status: Int = 200,
    body: Data,
    contentType: String = "application/json",
    reportedContentLength: Int? = nil
) throws -> StubResponse {
    guard let url = request.url,
          let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": contentType,
                "Content-Length": String(reportedContentLength ?? body.count),
            ]
          ) else {
        throw URLError(.badServerResponse)
    }
    return StubResponse(response: response, body: body)
}
