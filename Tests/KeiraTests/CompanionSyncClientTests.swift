import Foundation
import XCTest
import Keira

final class CompanionSyncClientTests: XCTestCase {
    private let token = "test-pairing-token-1234567890"

    func testEndpointPolicyAllowsPrivateHTTPAndPublicHTTPS() throws {
        XCTAssertNoThrow(try makeClient(baseURL: "http://127.0.0.1:43196"))
        XCTAssertNoThrow(try makeClient(baseURL: "http://192.168.50.10:43196"))
        XCTAssertNoThrow(try makeClient(baseURL: "http://100.100.50.25:43196"))
        XCTAssertNoThrow(try makeClient(baseURL: "http://desktop.local:43196"))
        XCTAssertNoThrow(try makeClient(baseURL: "http://[::1]:43196"))
        XCTAssertNoThrow(try makeClient(baseURL: "https://companion.example.com"))

        XCTAssertThrowsError(try makeClient(baseURL: "http://203.0.113.10:43196")) { error in
            guard case CompanionSyncError.invalidEndpoint = error else {
                return XCTFail("Expected invalidEndpoint, got \(error)")
            }
        }
        XCTAssertThrowsError(try makeClient(baseURL: "ftp://192.168.1.2"))
        XCTAssertThrowsError(try makeClient(baseURL: "http://192.168.1.2/path"))
        XCTAssertThrowsError(try makeClient(baseURL: "http://user:password@192.168.1.2"))
    }

    func testSyncDownloadsReplacesAtomicallyAndRetainsAbsentItems() async throws {
        try await withTemporaryDirectoryAsync { temporaryDirectory in
            let projectData = Data("{\"title\":\"Synced\",\"type\":\"scene\",\"file\":\"scene.pkg\"}".utf8)
            let sceneData = Data([0x50, 0x4B, 0x47, 0x56])
            let item = manifestItem(
                id: "1234",
                manifestID: "9001",
                files: [
                    ("project.json", projectData),
                    ("assets/scene.pkg", sceneData),
                ]
            )
            let manifest = try manifestData(items: [item], warnings: [[
                "code": "CONTENT_MISSING",
                "itemId": "9999",
                "message": "An unrelated item is not ready.",
            ]])
            let expectedToken = token
            let router = MockHTTPRouter { request in
                XCTAssertEqual(
                    request.value(forHTTPHeaderField: "Authorization"),
                    "Bearer \(expectedToken)"
                )
                switch request.url?.path {
                case "/v1/manifest":
                    return .json(manifest)
                case "/v1/items/1234/files/project.json":
                    return .file(projectData)
                case "/v1/items/1234/files/assets/scene.pkg":
                    return .file(sceneData)
                default:
                    return .status(404)
                }
            }
            let session = makeMockSession(router: router)
            defer { session.invalidateAndCancel() }

            let destinationRoot = temporaryDirectory.appendingPathComponent("Workshop", isDirectory: true)
            let oldItem = destinationRoot.appendingPathComponent("1234", isDirectory: true)
            let absentItem = destinationRoot.appendingPathComponent("7777", isDirectory: true)
            try writeUTF8("old", to: oldItem.appendingPathComponent("old.txt"))
            try writeUTF8("keep", to: absentItem.appendingPathComponent("cached.txt"))

            let client = try CompanionSyncClient(
                baseURL: XCTUnwrap(URL(string: "http://127.0.0.1:43196")),
                token: token,
                destinationRoot: destinationRoot,
                session: session
            )
            let report = try await client.sync()

            XCTAssertEqual(report.installedItemIDs, ["1234"])
            XCTAssertEqual(report.unchangedItemIDs, [])
            XCTAssertEqual(report.manifest.warnings.first?.code, "CONTENT_MISSING")
            XCTAssertEqual(
                try Data(contentsOf: oldItem.appendingPathComponent("project.json")),
                projectData
            )
            XCTAssertEqual(
                try Data(contentsOf: oldItem.appendingPathComponent("assets/scene.pkg")),
                sceneData
            )
            XCTAssertFalse(FileManager.default.fileExists(atPath: oldItem.appendingPathComponent("old.txt").path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: absentItem.appendingPathComponent("cached.txt").path))
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: oldItem.appendingPathComponent(CompanionSyncClient.markerFileName).path
            ))

            let secondReport = try await client.sync()
            XCTAssertEqual(secondReport.installedItemIDs, [])
            XCTAssertEqual(secondReport.unchangedItemIDs, ["1234"])
            XCTAssertEqual(router.requestCount(forPath: "/v1/items/1234/files/project.json"), 1)
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: oldItem.appendingPathComponent(CompanionSyncClient.markerFileName).path
            ))
        }
    }

    func testRejectsOffOriginDownloadPathBeforeRequestingIt() async throws {
        try await withTemporaryDirectoryAsync { temporaryDirectory in
            let contents = Data("x".utf8)
            var item = manifestItem(id: "1234", manifestID: "1", files: [("project.json", contents)])
            item["files"] = [[
                "path": "project.json",
                "sizeBytes": contents.count,
                "modifiedAtMs": 1,
                "downloadPath": "https://evil.example/project.json",
            ]]
            let manifest = try manifestData(items: [item])
            let router = MockHTTPRouter { request in
                request.url?.path == "/v1/manifest" ? .json(manifest) : .status(500)
            }
            let session = makeMockSession(router: router)
            defer { session.invalidateAndCancel() }
            let client = try CompanionSyncClient(
                baseURL: XCTUnwrap(URL(string: "http://127.0.0.1:43196")),
                token: token,
                destinationRoot: temporaryDirectory,
                session: session
            )

            do {
                _ = try await client.fetchManifest()
                XCTFail("Expected the off-origin URL to be rejected")
            } catch CompanionSyncError.invalidManifest {
                // Expected.
            }
            XCTAssertEqual(router.totalRequestCount, 1)
        }
    }

    func testRejectsUnsafeRelativeFilePath() async throws {
        try await withTemporaryDirectoryAsync { temporaryDirectory in
            let contents = Data("secret".utf8)
            let item: [String: Any] = [
                "id": "1234",
                "manifestId": "1",
                "timeUpdated": "1",
                "fileCount": 1,
                "sizeBytes": contents.count,
                "files": [[
                    "path": "../secret",
                    "sizeBytes": contents.count,
                    "modifiedAtMs": 1,
                    "downloadPath": "/v1/items/1234/files/../secret",
                ]],
            ]
            let manifest = try manifestData(items: [item])
            let router = MockHTTPRouter { _ in .json(manifest) }
            let session = makeMockSession(router: router)
            defer { session.invalidateAndCancel() }
            let client = try CompanionSyncClient(
                baseURL: XCTUnwrap(URL(string: "http://127.0.0.1:43196")),
                token: token,
                destinationRoot: temporaryDirectory,
                session: session
            )

            do {
                _ = try await client.fetchManifest()
                XCTFail("Expected traversal to be rejected")
            } catch CompanionSyncError.unsafeFilePath("../secret") {
                // Expected.
            }
        }
    }

    func testChangedSnapshotDoesNotReplaceExistingItem() async throws {
        try await withTemporaryDirectoryAsync { temporaryDirectory in
            let fileData = Data("new wallpaper".utf8)
            let initialItem = manifestItem(id: "1234", manifestID: "7", files: [("project.json", fileData)])
            var changedItem = initialItem
            changedItem["timeUpdated"] = "2"
            let initialManifest = try manifestData(items: [initialItem])
            let changedManifest = try manifestData(items: [changedItem])
            let manifestCalls = LockedBox(0)
            let router = MockHTTPRouter { request in
                switch request.url?.path {
                case "/v1/manifest":
                    let call = manifestCalls.withValue { value -> Int in
                        value += 1
                        return value
                    }
                    return .json(call == 1 ? initialManifest : changedManifest)
                case "/v1/items/1234/files/project.json":
                    return .file(fileData)
                default:
                    return .status(404)
                }
            }
            let session = makeMockSession(router: router)
            defer { session.invalidateAndCancel() }

            let destinationRoot = temporaryDirectory.appendingPathComponent("Workshop", isDirectory: true)
            let existingFile = destinationRoot
                .appendingPathComponent("1234", isDirectory: true)
                .appendingPathComponent("existing.txt")
            try writeUTF8("untouched", to: existingFile)
            let client = try CompanionSyncClient(
                baseURL: XCTUnwrap(URL(string: "http://127.0.0.1:43196")),
                token: token,
                destinationRoot: destinationRoot,
                session: session
            )

            do {
                _ = try await client.sync()
                XCTFail("Expected source mutation to abort the install")
            } catch CompanionSyncError.changedDuringSync(itemID: "1234") {
                // Expected.
            }
            XCTAssertEqual(try String(contentsOf: existingFile, encoding: .utf8), "untouched")
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: existingFile.deletingLastPathComponent().appendingPathComponent("project.json").path
            ))
        }
    }

    func testRejectsDownloadedFileWithWrongSize() async throws {
        try await withTemporaryDirectoryAsync { temporaryDirectory in
            let advertised = Data("expected".utf8)
            let actual = Data("short".utf8)
            let item = manifestItem(id: "1234", manifestID: "1", files: [("project.json", advertised)])
            let manifest = try manifestData(items: [item])
            let router = MockHTTPRouter { request in
                request.url?.path == "/v1/manifest" ? .json(manifest) : .file(actual)
            }
            let session = makeMockSession(router: router)
            defer { session.invalidateAndCancel() }
            let client = try CompanionSyncClient(
                baseURL: XCTUnwrap(URL(string: "http://127.0.0.1:43196")),
                token: token,
                destinationRoot: temporaryDirectory,
                session: session
            )

            do {
                _ = try await client.sync()
                XCTFail("Expected a file-size mismatch")
            } catch CompanionSyncError.fileSizeMismatch(
                path: "project.json",
                expected: Int64(advertised.count),
                actual: Int64(actual.count)
            ) {
                // Expected.
            }
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: temporaryDirectory.appendingPathComponent("1234").path
            ))
        }
    }

    private func makeClient(baseURL: String) throws -> CompanionSyncClient {
        try CompanionSyncClient(
            baseURL: XCTUnwrap(URL(string: baseURL)),
            token: token,
            destinationRoot: FileManager.default.temporaryDirectory
        )
    }

    private func manifestItem(
        id: String,
        manifestID: String,
        files: [(String, Data)]
    ) -> [String: Any] {
        let manifestFiles: [[String: Any]] = files.map { path, data in
            [
                "path": path,
                "sizeBytes": data.count,
                "modifiedAtMs": 1_700_000_000_000 as Int64,
                "downloadPath": "/v1/items/\(id)/files/\(encodedProtocolPath(path))",
            ]
        }
        return [
            "id": id,
            "title": "Fixture \(id)",
            "type": "scene",
            "entrypoint": "scene.pkg",
            "manifestId": manifestID,
            "timeUpdated": "1",
            "fileCount": files.count,
            "sizeBytes": files.reduce(0) { $0 + $1.1.count },
            "files": manifestFiles,
        ]
    }

    private func manifestData(
        items: [[String: Any]],
        warnings: [[String: Any]] = []
    ) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "protocolVersion": 1,
            "appId": "431960",
            "generatedAt": "2026-07-14T12:00:00.000Z",
            "items": items,
            "warnings": warnings,
        ], options: [.sortedKeys])
    }

    private func encodedProtocolPath(_ path: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.!~*'()"))
        return path.split(separator: "/", omittingEmptySubsequences: false)
            .map { String($0).addingPercentEncoding(withAllowedCharacters: allowed)! }
            .joined(separator: "/")
    }

    private func makeMockSession(router: MockHTTPRouter) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        configuration.httpAdditionalHeaders = [MockURLProtocol.routerHeader: router.identifier]
        MockURLProtocol.register(router)
        return URLSession(configuration: configuration)
    }
}

private struct MockHTTPResponse: Sendable {
    let statusCode: Int
    let headers: [String: String]
    let body: Data

    static func json(_ data: Data) -> MockHTTPResponse {
        MockHTTPResponse(
            statusCode: 200,
            headers: ["Content-Type": "application/json"],
            body: data
        )
    }

    static func file(_ data: Data) -> MockHTTPResponse {
        MockHTTPResponse(
            statusCode: 200,
            headers: ["Content-Type": "application/octet-stream"],
            body: data
        )
    }

    static func status(_ code: Int) -> MockHTTPResponse {
        MockHTTPResponse(statusCode: code, headers: [:], body: Data())
    }
}

private final class MockHTTPRouter: @unchecked Sendable {
    let identifier = UUID().uuidString
    private let handler: @Sendable (URLRequest) throws -> MockHTTPResponse
    private let requests = LockedBox<[URLRequest]>([])

    init(handler: @escaping @Sendable (URLRequest) throws -> MockHTTPResponse) {
        self.handler = handler
    }

    func response(for request: URLRequest) throws -> MockHTTPResponse {
        requests.withValue { $0.append(request) }
        return try handler(request)
    }

    var totalRequestCount: Int {
        requests.withValue(\.count)
    }

    func requestCount(forPath path: String) -> Int {
        requests.withValue { requests in
            requests.filter { $0.url?.path == path }.count
        }
    }
}

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    static let routerHeader = "X-Keira-Test-Router"
    nonisolated(unsafe) private static var routers: [String: MockHTTPRouter] = [:]
    private static let routersLock = NSLock()

    static func register(_ router: MockHTTPRouter) {
        routersLock.withLock { routers[router.identifier] = router }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: routerHeader) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let identifier = request.value(forHTTPHeaderField: Self.routerHeader),
              let router = Self.routersLock.withLock({ Self.routers[identifier] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let result = try router.response(for: request)
            guard let url = request.url,
                  let response = HTTPURLResponse(
                    url: url,
                    statusCode: result.statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: result.headers.merging(
                        ["Content-Length": String(result.body.count)],
                        uniquingKeysWith: { current, _ in current }
                    )
                  ) else {
                throw URLError(.badServerResponse)
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !result.body.isEmpty {
                client?.urlProtocol(self, didLoad: result.body)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withValue<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        try lock.withLock { try body(&value) }
    }
}

private func withTemporaryDirectoryAsync<T>(
    _ body: (URL) async throws -> T
) async throws -> T {
    let directoryURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("KeiraTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directoryURL) }
    return try await body(directoryURL)
}
