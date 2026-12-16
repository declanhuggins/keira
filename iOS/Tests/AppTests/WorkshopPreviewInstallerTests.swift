import Foundation
import Testing
@testable import KEIRAiOS

@Suite(.serialized)
struct WorkshopPreviewInstallerTests {
    @Test func atomicallyInstallsAValidatedPublicPreview() async throws {
        let gif = try #require(Data(
            base64Encoded: "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=="
        ))
        PreviewURLProtocol.handler = { request in
            guard let url = request.url,
                  let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "image/gif",
                        "Content-Length": String(gif.count),
                    ]
                  ) else { throw URLError(.badServerResponse) }
            return (response, gif)
        }
        defer { PreviewURLProtocol.handler = nil }

        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: container) }
        let session = Self.stubSession()
        let installer = WorkshopPreviewInstaller(root: container, session: session)
        let metadata = SteamWorkshopMetadata(
            id: try WorkshopIdentifier(parsing: "5678"),
            title: "Standalone Fixture",
            summary: "Public preview",
            previewURL: URL(
                string: "https://images.steamusercontent.com/ugc/example/preview/"
            ),
            consumerAppID: SteamWorkshopClient.wallpaperEngineAppID,
            tags: ["Image", "Everyone"],
            contentRating: .everyone
        )

        let project = try await installer.install(metadata)

        #expect(project.id == "5678")
        #expect(project.title == "Standalone Fixture")
        #expect(project.kind == .image)
        #expect(project.tags.contains("Keira Still Preview"))
        #expect(project.entryURL?.lastPathComponent == "wallpaper.jpg")
        #expect(project.entryURL.map { FileManager.default.fileExists(atPath: $0.path) } == true)
    }

    @Test func rejectsPreviewOriginsOutsideSteamImageHosts() async throws {
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: container) }
        let metadata = SteamWorkshopMetadata(
            id: try WorkshopIdentifier(parsing: "5678"),
            title: "Unsafe Fixture",
            summary: "",
            previewURL: URL(string: "https://example.com/preview.jpg"),
            consumerAppID: SteamWorkshopClient.wallpaperEngineAppID,
            tags: ["Image", "Everyone"],
            contentRating: .everyone
        )

        await #expect(throws: WorkshopPreviewInstallError.unavailable) {
            try await WorkshopPreviewInstaller(root: container).install(metadata)
        }
    }

    private static func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PreviewURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private final class PreviewURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.resourceUnavailable) }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
