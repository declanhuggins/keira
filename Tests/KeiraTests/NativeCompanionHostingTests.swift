import CryptoKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import XCTest
@testable import Keira

final class CompanionPairingContractTests: XCTestCase {
    func testPairingURLUsesExactVersionedSingleEncodedContract() throws {
        let baseURL = try XCTUnwrap(URL(string: "http://keira-mac.local:43196"))
        let token = "test-pairing-token-1234567890"
        let url = try CompanionPairingContract.pairingURL(
            baseURL: baseURL,
            token: token,
            displayName: "Studio Mac"
        )

        XCTAssertEqual(
            url.absoluteString,
            "keira://pair?v=1&url=http%3A%2F%2Fkeira-mac.local%3A43196&token=test-pairing-token-1234567890&name=Studio%20Mac"
        )
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "keira")
        XCTAssertEqual(components.host, "pair")
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map {
                ($0.name, $0.value ?? "")
            }),
            [
                "v": "1",
                "url": baseURL.absoluteString,
                "token": token,
                "name": "Studio Mac",
            ]
        )
    }

    func testPairingURLSupportsTailscaleHTTPSHostname() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://laptop.mudpuppy-vega.ts.net"))
        let url = try CompanionPairingContract.pairingURL(
            baseURL: baseURL,
            token: "test-pairing-token-1234567890",
            displayName: "Laptop"
        )

        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let values = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map {
            ($0.name, $0.value ?? "")
        })
        XCTAssertEqual(values["url"], baseURL.absoluteString)
    }

    func testBonjourTXTRecordContainsOnlyPublicDiscoveryMetadata() {
        let record = CompanionPairingContract.bonjourTXTRecord(displayName: "Studio Mac")
        XCTAssertEqual(record, ["v": "1", "appId": "431960", "name": "Studio Mac"])
        XCTAssertNil(record["token"])
        XCTAssertEqual(CompanionPairingContract.bonjourServiceType, "_keira._tcp")
    }

    func testBonjourInstanceNameIsNFCAndBoundedToDNSServiceLimit() {
        let decomposed = String(repeating: "e\u{301}", count: 80)
        let name = CompanionPairingContract.bonjourServiceInstanceName(decomposed)
        XCTAssertLessThanOrEqual(name.utf8.count, 63)
        XCTAssertEqual(name, name.precomposedStringWithCanonicalMapping)
        XCTAssertFalse(name.isEmpty)
    }

    func testGeneratedHostTokenMatchesProtocolBounds() throws {
        let first = try CompanionHostTokenStore.generateToken()
        let second = try CompanionHostTokenStore.generateToken()
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first.utf8.count, 43)
        XCTAssertNoThrow(try CompanionTokenStore.validatedToken(first))
        XCTAssertTrue(first.unicodeScalars.allSatisfy { (0x21 ... 0x7E).contains($0.value) })
    }
}

final class NativeCompanionCatalogTests: XCTestCase {
    func testPreparationReportsRenderingOnlyForAnInstalledProject() async throws {
        try await withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("4321", isDirectory: true)
            try writeJSON(
                [
                    "title": "Installed",
                    "type": "image",
                    "file": "image.jpg",
                    "workshopid": "4321",
                    "contentrating": "everyone",
                ],
                to: projectDirectory.appendingPathComponent("project.json")
            )
            try Data("image".utf8).write(to: projectDirectory.appendingPathComponent("image.jpg"))
            let project = try ProjectParser().parse(directoryURL: projectDirectory)
            let recorder = NativeCompanionPreparationRecorder()
            let catalog = NativeCompanionCatalog(projectProvider: { [project] })

            _ = try await catalog.prepare(itemID: "9999") { phase in
                await recorder.append(phase)
            }
            let missingPhases = await recorder.snapshot()
            XCTAssertTrue(missingPhases.isEmpty)

            _ = try await catalog.prepare(itemID: "4321") { phase in
                await recorder.append(phase)
            }
            let installedPhases = await recorder.snapshot()
            XCTAssertEqual(installedPhases, [.rendering])
        }
    }

    func testMobileCropPreviewUsesSeparateUncroppedProvider() async throws {
        try await withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("9002", isDirectory: true)
            try writeJSON(
                [
                    "title": "Wide source",
                    "type": "image",
                    "file": "wide.jpg",
                    "workshopid": "9002",
                    "contentrating": "everyone",
                ],
                to: projectDirectory.appendingPathComponent("project.json")
            )
            try Data("installed portrait".utf8).write(
                to: projectDirectory.appendingPathComponent("wide.jpg")
            )
            let project = try ProjectParser().parse(directoryURL: projectDirectory)
            let fullScene = Data("complete desktop scene with left and right edges".utf8)
            let catalog = NativeCompanionCatalog(
                projectProvider: { [project] },
                mobilePreviewProvider: { _ in fullScene }
            )

            let preview = try await catalog.mobilePreview(itemID: "9002")
            let missing = try await catalog.mobilePreview(itemID: "9999")
            XCTAssertEqual(preview, fullScene)
            XCTAssertNil(missing)
        }
    }

    func testPreparePublishesOnlyTheInjectedDesktopEngineRendition() async throws {
        try await withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("9001", isDirectory: true)
            try writeJSON(
                [
                    "title": "Rendered Web",
                    "type": "web",
                    "file": "index.html",
                    "preview": "preview.jpg",
                    "workshopid": "9001",
                    "contentrating": "everyone",
                ],
                to: projectDirectory.appendingPathComponent("project.json")
            )
            try Data("<html>original engine source</html>".utf8).write(
                to: projectDirectory.appendingPathComponent("index.html")
            )
            let preview = Data("workshop preview must not ship".utf8)
            try preview.write(to: projectDirectory.appendingPathComponent("preview.jpg"))
            let rendered = Data("desktop engine 1206x2622 output".utf8)
            let renderedURL = temporaryDirectory.appendingPathComponent("engine-rendition.jpg")
            try rendered.write(to: renderedURL)

            let project = try ProjectParser().parse(directoryURL: projectDirectory)
            let catalog = NativeCompanionCatalog(
                projectProvider: { [project] },
                mobileRenditionProvider: { _ in
                    NativeCompanionMobileRendition(mediaURL: renderedURL, kind: .image)
                }
            )
            let snapshot = try await catalog.prepare(itemID: "9001")
            let file = try XCTUnwrap(
                snapshot.itemFilesByDownloadPath["/v1/items/9001/files/wallpaper.jpg"]
            )
            let renderedDigest = SHA256.hash(data: rendered).map {
                String(format: "%02x", $0)
            }.joined()
            let previewDigest = SHA256.hash(data: preview).map {
                String(format: "%02x", $0)
            }.joined()
            XCTAssertEqual(file.sha256, renderedDigest)
            XCTAssertNotEqual(file.sha256, previewDigest)
            XCTAssertTrue(snapshot.availableItemIDs.contains("9001"))
        }
    }

    func testSquareStillIsPreparedAsNativePortraitMobileRendition() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("1234", isDirectory: true)
            try writeJSON(
                [
                    "title": "Square source",
                    "type": "image",
                    "file": "square.png",
                    "preview": "square.png",
                    "workshopid": "1234",
                    "contentrating": "everyone",
                ],
                to: projectDirectory.appendingPathComponent("project.json")
            )
            let sourceURL = projectDirectory.appendingPathComponent("square.png")
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let context = try XCTUnwrap(CGContext(
                data: nil,
                width: 32,
                height: 32,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            context.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.8, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            let sourceImage = try XCTUnwrap(context.makeImage())
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
                sourceURL as CFURL,
                "public.png" as CFString,
                1,
                nil
            ))
            CGImageDestinationAddImage(destination, sourceImage, nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))

            let project = try ProjectParser().parse(directoryURL: projectDirectory)
            let builder = NativeCompanionCatalogBuilder()
            let indexed = try builder.buildIndex(projects: [project], preparedItems: [:])
            let indexObject = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: indexed.manifestData) as? [String: Any]
            )
            let indexedItem = try XCTUnwrap((indexObject["items"] as? [[String: Any]])?.first)
            XCTAssertEqual(indexedItem["mobileOptimized"] as? Bool, false)
            XCTAssertEqual(indexedItem["preview"] as? String, "preview.png")
            XCTAssertEqual(indexedItem["fileCount"] as? Int, 1)
            XCTAssertEqual((indexedItem["files"] as? [Any])?.count, 1)
            XCTAssertTrue(indexed.availableItemIDs.isEmpty, "A thumbnail alone is not a prepared download")
            XCTAssertNotNil(indexed.itemFilesByDownloadPath["/v1/items/1234/files/preview.png"])

            let snapshot = try builder.build(projects: [project])
            let portrait = try XCTUnwrap(
                snapshot.itemFilesByDownloadPath["/v1/items/1234/files/wallpaper.jpg"]?.inlineData
            )
            let imageSource = try XCTUnwrap(CGImageSourceCreateWithData(portrait as CFData, nil))
            let properties = try XCTUnwrap(
                CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any]
            )
            XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 1_206)
            XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 2_622)

            let manifest = try XCTUnwrap(
                snapshot.itemFilesByDownloadPath["/v1/items/1234/files/project.json"]?.inlineData
            )
            let object = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: manifest) as? [String: Any]
            )
            XCTAssertEqual(object["file"] as? String, "wallpaper.jpg")
            XCTAssertEqual(object["preview"] as? String, "wallpaper.jpg")
        }
    }

    func testMobileCatalogFallsBackFromBrokenPreviewToImageEntrypoint() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("1234", isDirectory: true)
            try writeJSON(
                [
                    "title": "Broken authored preview",
                    "type": "image",
                    "file": "wallpaper.png",
                    "preview": "preview.png",
                    "workshopid": "1234",
                    "contentrating": "everyone",
                ],
                to: projectDirectory.appendingPathComponent("project.json")
            )
            try Data("not an image".utf8).write(
                to: projectDirectory.appendingPathComponent("preview.png")
            )
            let png = try XCTUnwrap(Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            ))
            try png.write(to: projectDirectory.appendingPathComponent("wallpaper.png"))

            let project = try ProjectParser().parse(directoryURL: projectDirectory)
            let snapshot = try NativeCompanionCatalogBuilder().buildIndex(
                projects: [project],
                preparedItems: [:]
            )
            let object = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: snapshot.manifestData) as? [String: Any]
            )
            let item = try XCTUnwrap((object["items"] as? [[String: Any]])?.first)
            XCTAssertEqual(item["preview"] as? String, "preview.png")
            let preview = try XCTUnwrap(
                snapshot.itemFilesByDownloadPath["/v1/items/1234/files/preview.png"]
            )
            XCTAssertEqual(preview.components, ["wallpaper.png"])
            XCTAssertEqual(preview.sizeBytes, Int64(png.count))
        }
    }

    func testDigestCachePersistsOnlyForTheExactFileIdentity() throws {
        try withTemporaryDirectory { directory in
            let fileURL = directory.appendingPathComponent("wallpaper.bin")
            try Data("wallpaper".utf8).write(to: fileURL)
            var fileStat = stat()
            XCTAssertEqual(lstat(fileURL.path, &fileStat), 0)
            let fingerprint = NativeCompanionFileFingerprint(stat: fileStat)
            let cacheURL = directory.appendingPathComponent("digests.json")
            let digest = String(repeating: "a", count: 64)

            let first = NativeCompanionDigestCache(storageURL: cacheURL)
            first.insert(digest, for: fingerprint)
            first.persist()

            let restored = NativeCompanionDigestCache(storageURL: cacheURL)
            XCTAssertEqual(restored.value(for: fingerprint), digest)

            try Data("changed".utf8).write(to: fileURL)
            XCTAssertEqual(lstat(fileURL.path, &fileStat), 0)
            XCTAssertNil(restored.value(for: NativeCompanionFileFingerprint(stat: fileStat)))
        }
    }

    func testBuildsDigestVerifiedPortableManifestAndSkipsTransferMarkers() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("1234", isDirectory: true)
            let media = Data("hello wallpaper".utf8)
            try writeJSON(
                [
                    "title": "Aurora",
                    "description": "A test project",
                    "type": "video",
                    "file": "media/video.mp4",
                    "preview": "preview.jpg",
                    "workshopid": "1234",
                    "contentrating": "everyone",
                ],
                to: projectDirectory.appendingPathComponent("project.json")
            )
            try createDirectory(projectDirectory.appendingPathComponent("media", isDirectory: true))
            try media.write(to: projectDirectory.appendingPathComponent("media/video.mp4"))
            try writeUTF8("preview", to: projectDirectory.appendingPathComponent("preview.jpg"))
            try writeUTF8("private marker", to: projectDirectory.appendingPathComponent(".keira-ios-sync.json"))

            let project = try ProjectParser().parse(directoryURL: projectDirectory)
            let snapshot = try NativeCompanionCatalogBuilder().build(projects: [project])
            let json = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: snapshot.manifestData) as? [String: Any]
            )
            XCTAssertEqual(json["protocolVersion"] as? Int, 1)
            XCTAssertEqual(json["appId"] as? String, "431960")
            let items = try XCTUnwrap(json["items"] as? [[String: Any]])
            let item = try XCTUnwrap(items.first)
            XCTAssertEqual(item["id"] as? String, "1234")
            XCTAssertEqual(item["type"] as? String, "video")
            XCTAssertEqual(item["contentRating"] as? String, "everyone")
            XCTAssertNotNil(UInt64(try XCTUnwrap(item["manifestId"] as? String)))
            let files = try XCTUnwrap(item["files"] as? [[String: Any]])
            XCTAssertFalse(files.contains { $0["path"] as? String == ".keira-ios-sync.json" })
            XCTAssertEqual(item["mobileType"] as? String, "video")
            XCTAssertEqual(item["mobileOptimized"] as? Bool, true)
            XCTAssertEqual(files.count, 3, "Only the mobile manifest, media, and preview are transferred")
            let video = try XCTUnwrap(files.first { $0["path"] as? String == "wallpaper.mp4" })
            XCTAssertEqual(video["sizeBytes"] as? Int, media.count)
            XCTAssertEqual(
                video["sha256"] as? String,
                SHA256.hash(data: media).map { String(format: "%02x", $0) }.joined()
            )
            XCTAssertEqual(
                video["downloadPath"] as? String,
                "/v1/items/1234/files/wallpaper.mp4"
            )
            XCTAssertNotNil(snapshot.itemFilesByDownloadPath["/v1/items/1234/files/wallpaper.mp4"])
            let mobileManifest = try XCTUnwrap(
                snapshot.itemFilesByDownloadPath["/v1/items/1234/files/project.json"]?.inlineData
            )
            let mobileObject = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: mobileManifest) as? [String: Any]
            )
            XCTAssertEqual(mobileObject["file"] as? String, "wallpaper.mp4")
            XCTAssertEqual(mobileObject["keiraMobileRendition"] as? Bool, true)
        }
    }

    func testRejectsSymlinkedItemWithoutAdvertisingItsFiles() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("1234", isDirectory: true)
            try writeJSON(
                ["title": "Unsafe", "type": "image", "file": "project.json"],
                to: projectDirectory.appendingPathComponent("project.json")
            )
            let outside = temporaryDirectory.appendingPathComponent("outside.jpg")
            try writeUTF8("secret", to: outside)
            try FileManager.default.createSymbolicLink(
                at: projectDirectory.appendingPathComponent("linked.jpg"),
                withDestinationURL: outside
            )

            let project = try ProjectParser().parse(directoryURL: projectDirectory)
            let snapshot = try NativeCompanionCatalogBuilder().build(projects: [project])
            let json = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: snapshot.manifestData) as? [String: Any]
            )
            XCTAssertEqual((json["items"] as? [Any])?.count, 0)
            XCTAssertEqual((json["warnings"] as? [[String: Any]])?.first?["code"] as? String, "ITEM_REJECTED")
            XCTAssertTrue(snapshot.itemFilesByDownloadPath.isEmpty)
        }
    }

    func testOpenRejectsFileReplacementAfterManifestSnapshot() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("1234", isDirectory: true)
            try writeJSON(
                ["title": "Still", "type": "image", "file": "image.jpg"],
                to: projectDirectory.appendingPathComponent("project.json")
            )
            let imageURL = projectDirectory.appendingPathComponent("image.jpg")
            try writeUTF8("original", to: imageURL)
            let project = try ProjectParser().parse(directoryURL: projectDirectory)
            let snapshot = try NativeCompanionCatalogBuilder().build(projects: [project])
            let file = try XCTUnwrap(snapshot.itemFilesByDownloadPath["/v1/items/1234/files/wallpaper.jpg"])

            try FileManager.default.removeItem(at: imageURL)
            try writeUTF8("replacement", to: imageURL)

            XCTAssertThrowsError(try NativeCompanionFileAccess.openValidatedFile(file))
        }
    }

    func testStreamingEnumerationEnforcesEntryBoundBeforeAdvertisingItem() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("1234", isDirectory: true)
            try writeJSON(
                ["title": "Bounded", "type": "image", "file": "one.jpg"],
                to: projectDirectory.appendingPathComponent("project.json")
            )
            try writeUTF8("one", to: projectDirectory.appendingPathComponent("one.jpg"))
            try writeUTF8("two", to: projectDirectory.appendingPathComponent("two.jpg"))

            let project = try ProjectParser().parse(directoryURL: projectDirectory)
            let snapshot = try NativeCompanionCatalogBuilder(maximumEntryCount: 2)
                .build(projects: [project])
            let json = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: snapshot.manifestData) as? [String: Any]
            )
            XCTAssertEqual((json["items"] as? [Any])?.count, 0)
            XCTAssertEqual(
                (json["warnings"] as? [[String: Any]])?.first?["code"] as? String,
                "ITEM_REJECTED"
            )
            XCTAssertTrue(snapshot.itemFilesByDownloadPath.isEmpty)
        }
    }

    func testDescriptorWalkRejectsDirectoryTreesBeyondDepthBound() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("1234", isDirectory: true)
            try writeJSON(
                ["title": "Deep", "type": "image", "file": "project.json"],
                to: projectDirectory.appendingPathComponent("project.json")
            )
            var directory = projectDirectory
            for index in 0 ... NativeCompanionCatalogBuilder.maximumDirectoryDepth {
                directory.appendPathComponent("d\(index)", isDirectory: true)
                try createDirectory(directory)
            }

            let project = try ProjectParser().parse(directoryURL: projectDirectory)
            let snapshot = try NativeCompanionCatalogBuilder().build(projects: [project])
            let json = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: snapshot.manifestData) as? [String: Any]
            )
            XCTAssertEqual((json["items"] as? [Any])?.count, 0)
            XCTAssertTrue(snapshot.itemFilesByDownloadPath.isEmpty)
        }
    }

    func testConcurrentRefreshesCoalesceAndReuseShortLivedSnapshot() async throws {
        let counter = LockedCounter()
        let snapshot = NativeCompanionCatalogSnapshot(
            generatedAt: "2026-08-14T00:00:00.000Z",
            manifestData: Data("{}\n".utf8),
            itemFilesByDownloadPath: [:],
            availableItemIDs: []
        )
        let catalog = NativeCompanionCatalog(
            projectProvider: { [] },
            snapshotTTL: 60,
            snapshotBuilder: { _, _ in
                counter.increment()
                usleep(100_000)
                return snapshot
            }
        )

        async let first = catalog.refresh()
        async let second = catalog.refresh()
        async let third = catalog.refresh()
        _ = try await (first, second, third)
        _ = try await catalog.refresh()

        XCTAssertEqual(counter.value, 1)
    }

    func testServingSnapshotDoesNotBlockOnExpiredCatalogRebuild() async throws {
        let counter = LockedCounter()
        let rebuildStarted = DispatchSemaphore(value: 0)
        let allowRebuild = DispatchSemaphore(value: 0)
        let snapshot = NativeCompanionCatalogSnapshot(
            generatedAt: "2026-08-14T00:00:00.000Z",
            manifestData: Data("{\"items\":[1]}\n".utf8),
            itemFilesByDownloadPath: [:],
            availableItemIDs: ["1"]
        )
        let catalog = NativeCompanionCatalog(
            projectProvider: { [] },
            snapshotTTL: 0,
            snapshotBuilder: { _, _ in
                counter.increment()
                if counter.value > 1 {
                    rebuildStarted.signal()
                    _ = allowRebuild.wait(timeout: .now() + 2)
                }
                return snapshot
            }
        )

        _ = try await catalog.refresh()
        let served = try await catalog.servingSnapshot()
        XCTAssertEqual(served.manifestData, snapshot.manifestData)
        XCTAssertEqual(rebuildStarted.wait(timeout: .now() + 1), .success)
        allowRebuild.signal()
    }
}

private actor NativeCompanionPreparationRecorder {
    private var values: [NativeCompanionPreparationPhase] = []

    func append(_ phase: NativeCompanionPreparationPhase) {
        values.append(phase)
    }

    func snapshot() -> [NativeCompanionPreparationPhase] {
        values
    }
}

#if DEBUG
final class NativeCompanionHTTPTests: XCTestCase {
    func testParserBoundsBodyAndRejectsDuplicateSecurityHeaders() throws {
        let partial = Data("POST /v1/requests HTTP/1.1\r\nContent-Length: 17\r\n\r\n{\"itemId\":\"1".utf8)
        XCTAssertNil(try NativeHTTPRequest.parse(partial))

        let complete = Data("POST /v1/requests HTTP/1.1\r\nContent-Length: 14\r\nContent-Type: application/json\r\n\r\n{\"itemId\":\"1\"}".utf8)
        let request = try XCTUnwrap(NativeHTTPRequest.parse(complete))
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.target, "/v1/requests")

        let duplicate = Data("GET /v1/health HTTP/1.1\r\nAuthorization: Bearer one\r\nAuthorization: Bearer two\r\n\r\n".utf8)
        XCTAssertThrowsError(try NativeHTTPRequest.parse(duplicate))

        let controlCharacter = Data(
            [UInt8]("GET /v1/health HTTP/1.1\r\nX-Test: safe".utf8)
                + [0x01]
                + [UInt8]("value\r\n\r\n".utf8)
        )
        XCTAssertThrowsError(try NativeHTTPRequest.parse(controlCharacter))

        let transferEncoded = Data(
            "POST /v1/requests HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8
        )
        XCTAssertThrowsError(try NativeHTTPRequest.parse(transferEncoded))

        let oversized = Data("POST /v1/requests HTTP/1.1\r\nContent-Length: 2048\r\n\r\n".utf8)
        XCTAssertThrowsError(try NativeHTTPRequest.parse(oversized)) { error in
            guard case NativeHTTPParseError.bodyTooLarge = error else {
                return XCTFail("Expected bodyTooLarge, got \(error)")
            }
        }
    }

    @MainActor
    func testLiveServiceOwnsLifecycleRequiresAuthAndSupportsRange() async throws {
        try await withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("1234", isDirectory: true)
            let imageData = Data("0123456789".utf8)
            try writeJSON(
                ["title": "Still", "type": "image", "file": "image.jpg"],
                to: projectDirectory.appendingPathComponent("project.json")
            )
            try imageData.write(to: projectDirectory.appendingPathComponent("image.jpg"))
            let project = try ProjectParser().parse(directoryURL: projectDirectory)
            let provider = ProjectProviderProbe(projects: [project])
            let ready = expectation(description: "native companion listener ready")
            let transferReported = expectation(description: "desktop reports aggregate transfer progress")
            var port: UInt16?
            let service = NativeCompanionService(
                token: "test-pairing-token-1234567890",
                displayName: "Test Mac",
                preferredPort: 0,
                projectProvider: { provider.load() },
                requestStore: CompanionHostRequestStore(
                    fileURL: temporaryDirectory.appendingPathComponent("requests.json")
                ),
                advertisesBonjour: false,
                requestEventHandler: { event in
                    if case .transferProgress("1234", let completed, let total) = event,
                       completed == total - 4,
                       total > Int64(imageData.count) {
                        transferReported.fulfill()
                    }
                }
            ) { state in
                if case .ready(let value) = state {
                    port = value
                    ready.fulfill()
                }
            }
            service.start()
            defer { service.stop() }
            await fulfillment(of: [ready], timeout: 5)
            let resolvedPort = try XCTUnwrap(port)
            let baseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(resolvedPort)"))
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }

            let unauthorized = try await session.data(from: baseURL.appendingPathComponent("v1/health"))
            XCTAssertEqual((unauthorized.1 as? HTTPURLResponse)?.statusCode, 401)

            var malformedRequest = URLRequest(
                url: baseURL.appendingPathComponent("v1/requests")
            )
            malformedRequest.httpMethod = "POST"
            malformedRequest.httpBody = Data("{\"itemId\":\"999\"}".utf8)
            malformedRequest.setValue(
                "Bearer test-pairing-token-1234567890",
                forHTTPHeaderField: "Authorization"
            )
            let (_, malformedResponse) = try await session.data(for: malformedRequest)
            XCTAssertEqual((malformedResponse as? HTTPURLResponse)?.statusCode, 415)
            XCTAssertEqual(provider.loadCount, 0, "request preflight must not hash the library")

            var manifestRequest = URLRequest(url: baseURL.appendingPathComponent("v1/manifest"))
            manifestRequest.setValue(
                "Bearer test-pairing-token-1234567890",
                forHTTPHeaderField: "Authorization"
            )
            let (manifestData, manifestResponse) = try await session.data(for: manifestRequest)
            XCTAssertEqual((manifestResponse as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertEqual(provider.loadCount, 1)
            let manifest = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: manifestData) as? [String: Any]
            )
            let indexedItem = try XCTUnwrap((manifest["items"] as? [[String: Any]])?.first)
            XCTAssertEqual(indexedItem["mobileOptimized"] as? Bool, false)
            XCTAssertEqual((indexedItem["files"] as? [Any])?.count, 0)

            var prepareRequest = URLRequest(url: baseURL.appendingPathComponent("v1/requests"))
            prepareRequest.httpMethod = "POST"
            prepareRequest.httpBody = Data("{\"itemId\":\"1234\"}".utf8)
            prepareRequest.setValue(
                "Bearer test-pairing-token-1234567890",
                forHTTPHeaderField: "Authorization"
            )
            prepareRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let (prepareData, prepareResponse) = try await session.data(for: prepareRequest)
            XCTAssertTrue([200, 201].contains((prepareResponse as? HTTPURLResponse)?.statusCode ?? 0))
            let prepareObject = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: prepareData) as? [String: Any]
            )
            XCTAssertEqual(
                (prepareObject["request"] as? [String: Any])?["available"] as? Bool,
                true
            )

            let (preparedManifestData, _) = try await session.data(for: manifestRequest)
            let preparedManifest = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: preparedManifestData) as? [String: Any]
            )
            let item = try XCTUnwrap((preparedManifest["items"] as? [[String: Any]])?.first)
            XCTAssertEqual(item["mobileOptimized"] as? Bool, true)
            let file = try XCTUnwrap(
                (item["files"] as? [[String: Any]])?.first { $0["path"] as? String == "wallpaper.jpg" }
            )
            let downloadPath = try XCTUnwrap(file["downloadPath"] as? String)
            let projectFile = try XCTUnwrap(
                (item["files"] as? [[String: Any]])?.first { $0["path"] as? String == "project.json" }
            )
            var projectRequest = URLRequest(
                url: try XCTUnwrap(URL(string: try XCTUnwrap(projectFile["downloadPath"] as? String), relativeTo: baseURL))
            )
            projectRequest.setValue(
                "Bearer test-pairing-token-1234567890",
                forHTTPHeaderField: "Authorization"
            )
            let (projectData, projectResponse) = try await session.data(for: projectRequest)
            XCTAssertEqual((projectResponse as? HTTPURLResponse)?.statusCode, 200)
            let mobileProject = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: projectData) as? [String: Any]
            )
            XCTAssertEqual(mobileProject["file"] as? String, "wallpaper.jpg")
            XCTAssertEqual(mobileProject["keiraMobileRendition"] as? Bool, true)
            var rangeRequest = URLRequest(url: try XCTUnwrap(URL(string: downloadPath, relativeTo: baseURL)))
            rangeRequest.setValue(
                "Bearer test-pairing-token-1234567890",
                forHTTPHeaderField: "Authorization"
            )
            rangeRequest.setValue("bytes=2-5", forHTTPHeaderField: "Range")
            rangeRequest.setValue("import", forHTTPHeaderField: "X-Keira-Transfer")
            let (rangeData, rangeResponse) = try await session.data(for: rangeRequest)
            XCTAssertEqual((rangeResponse as? HTTPURLResponse)?.statusCode, 206)
            XCTAssertEqual(String(decoding: rangeData, as: UTF8.self), "2345")
            XCTAssertEqual(
                (rangeResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range"),
                "bytes 2-5/10"
            )
            await fulfillment(of: [transferReported], timeout: 2)
        }
    }

    @MainActor
    func testQueuedStopRunsAfterOwnerReleasesService() async {
        let ready = expectation(description: "listener ready")
        let stopped = expectation(description: "listener stopped")
        var reachedReady = false
        var service: NativeCompanionService? = NativeCompanionService(
            token: "test-pairing-token-1234567890",
            displayName: "Lifecycle Test",
            preferredPort: 0,
            projectProvider: { [] },
            advertisesBonjour: false
        ) { state in
            switch state {
            case .ready:
                reachedReady = true
                ready.fulfill()
            case .stopped where reachedReady:
                stopped.fulfill()
            default:
                break
            }
        }
        service?.start()
        await fulfillment(of: [ready], timeout: 5)
        service?.stop()
        service = nil
        await fulfillment(of: [stopped], timeout: 5)
    }
}

#endif

final class CompanionHostRequestStoreTests: XCTestCase {
    func testPersistsBoundedPrivateRequestQueue() async throws {
        try await withTemporaryDirectory { temporaryDirectory in
            let fileURL = temporaryDirectory.appendingPathComponent("state/requests.json")
            let store = CompanionHostRequestStore(fileURL: fileURL)
            let created = try await store.add("1234", availableItemIDs: [])
            let duplicateCreated = try await store.add("1234", availableItemIDs: [])
            let values = try await store.list()
            XCTAssertTrue(created)
            XCTAssertFalse(duplicateCreated)
            XCTAssertEqual(values, ["1234"])
            XCTAssertEqual(
                (try FileManager.default.attributesOfItem(atPath: fileURL.path)[.posixPermissions] as? NSNumber)?.intValue,
                0o600
            )
        }
    }

    func testRejectsLinkedQueueState() async throws {
        try await withTemporaryDirectory { temporaryDirectory in
            let target = temporaryDirectory.appendingPathComponent("target.json")
            try writeUTF8("{\"version\":1,\"itemIds\":[]}", to: target)
            let linked = temporaryDirectory.appendingPathComponent("requests.json")
            try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: target)
            let store = CompanionHostRequestStore(fileURL: linked)
            do {
                _ = try await store.list()
                XCTFail("Expected linked state to be rejected")
            } catch CompanionHostRequestStoreError.unsafeState {
                // Expected.
            }
        }
    }

    func testRejectsLinkedQueueParentDirectory() async throws {
        try await withTemporaryDirectory { temporaryDirectory in
            let realParent = temporaryDirectory.appendingPathComponent("real", isDirectory: true)
            try createDirectory(realParent)
            let linkedParent = temporaryDirectory.appendingPathComponent("linked", isDirectory: true)
            try FileManager.default.createSymbolicLink(
                at: linkedParent,
                withDestinationURL: realParent
            )
            let store = CompanionHostRequestStore(
                fileURL: linkedParent.appendingPathComponent("requests.json")
            )
            do {
                _ = try await store.add("1234", availableItemIDs: [])
                XCTFail("Expected linked parent to be rejected")
            } catch CompanionHostRequestStoreError.unsafeState {
                XCTAssertFalse(
                    FileManager.default.fileExists(
                        atPath: realParent.appendingPathComponent("requests.json").path
                    )
                )
            }
        }
    }
}

final class CompanionWorkshopRequestProcessorTests: XCTestCase {
    func testSavedKeyAutomationValidatesWallpaperEngineBeforeSubscribing() async throws {
        let submissions = LockedCounter()
        let wrongWorkshop = makeWorkshopItem(itemID: "1234", consumerAppID: 999)
        let rejected = await CompanionWorkshopRequestProcessor(
            apiKeyProvider: { "0123456789ABCDEF0123456789ABCDEF" },
            detailsProvider: { _ in wrongWorkshop },
            subscriptionSubmitter: { _, _ in submissions.increment() }
        ).process(itemID: "1234")
        XCTAssertEqual(rejected, .rejected)
        XCTAssertEqual(submissions.value, 0)

        let wallpaperEngineItem = makeWorkshopItem(itemID: "1234", consumerAppID: 431_960)
        let submitted = await CompanionWorkshopRequestProcessor(
            apiKeyProvider: { "0123456789ABCDEF0123456789ABCDEF" },
            detailsProvider: { _ in wallpaperEngineItem },
            subscriptionSubmitter: { item, _ in
                XCTAssertEqual(item.publishedFileID, "1234")
                submissions.increment()
            }
        ).process(itemID: "1234")
        XCTAssertEqual(submitted, .submittedToSteam)
        XCTAssertEqual(submissions.value, 1)
    }

    func testMissingKeyDoesNotPerformNetworkWork() async {
        let detailCalls = LockedCounter()
        let result = await CompanionWorkshopRequestProcessor(
            apiKeyProvider: { nil },
            detailsProvider: { _ in
                detailCalls.increment()
                return makeWorkshopItem(itemID: "1234", consumerAppID: 431_960)
            },
            subscriptionSubmitter: { _, _ in }
        ).process(itemID: "1234")
        XCTAssertEqual(result, .noAPIKey)
        XCTAssertEqual(detailCalls.value, 0)
    }
}

final class CompanionHostPackagingTests: XCTestCase {
    func testDebugInfoPlistDeclaresBonjourAndAccurateLocalNetworkPurpose() throws {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(
            contentsOf: repositoryRoot.appendingPathComponent("script/lib/Keira-Info.plist")
        )
        let plist = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        XCTAssertEqual(plist["NSBonjourServices"] as? [String], ["_keira._tcp"])
        let purpose = try XCTUnwrap(plist["NSLocalNetworkUsageDescription"] as? String)
        XCTAssertTrue(purpose.contains("iPhone"))
        XCTAssertTrue(purpose.contains("iPad"))
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.withLock { storage }
    }

    func increment() {
        lock.withLock { storage += 1 }
    }
}

@MainActor
private final class ProjectProviderProbe {
    private let projects: [WallpaperProject]
    private(set) var loadCount = 0

    init(projects: [WallpaperProject]) {
        self.projects = projects
    }

    func load() -> [WallpaperProject] {
        loadCount += 1
        return projects
    }
}

private func makeWorkshopItem(itemID: String, consumerAppID: Int?) -> SteamWorkshopItem {
    SteamWorkshopItem(
        publishedFileID: itemID,
        title: "Test",
        description: "",
        creatorID: "1",
        consumerAppID: consumerAppID,
        previewURL: nil,
        additionalPreviewURLs: [],
        createdAt: nil,
        updatedAt: nil,
        subscriptions: 0,
        lifetimeSubscriptions: 0,
        favorites: 0,
        views: 0,
        tags: ["Image"]
    )
}
