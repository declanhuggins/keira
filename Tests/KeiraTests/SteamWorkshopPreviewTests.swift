import AppKit
import SwiftUI
import CoreGraphics
import Foundation
import XCTest
@testable import Keira

final class SteamWorkshopPreviewTests: XCTestCase {
    func testInspectorUsesMatchingTileWhileRequestingOriginal() throws {
        let original = try XCTUnwrap(URL(string: "https://images.steamusercontent.com/ugc/123/abc/"))
        let tile = SteamWorkshopPreviewImages.tileURL(original)
        let grid = SteamWorkshopPreviewRequest(url: original, isTile: true)
        let inspector = SteamWorkshopPreviewRequest(url: original, isTile: false)
        XCTAssertEqual(grid.sources, [tile, original])
        XCTAssertNil(grid.interimTile)
        XCTAssertEqual(inspector.sources, [original])
        XCTAssertEqual(inspector.interimTile, tile)
        XCTAssertEqual(inspector.loadOrder, [original, tile])
        XCTAssertEqual(grid.loadOrder, [tile, original])
        let signed = try XCTUnwrap(URL(string: original.absoluteString + "?signature=abc"))
        XCTAssertNil(SteamWorkshopPreviewRequest(url: signed, isTile: false).interimTile)
        XCTAssertEqual(SteamWorkshopPreviewRequest(url: signed, isTile: true).sources, [signed])
    }

    func testBlackGIFOpeningIsSkippedOnlyForStaticPreviews() async throws {
        let url = try XCTUnwrap(URL(string: "https://8.8.8.8/black-opening"))
        let loader = WallpaperDescriptionImageLoader(retainsAnimation: false, protocolClasses: [PreviewFixture.self])
        let descriptions = WallpaperDescriptionImageLoader(protocolClasses: [PreviewFixture.self])
        let preview = await loader.content(for: .remote(url))
        let description = await descriptions.content(for: .remote(url))
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        context.draw(try XCTUnwrap(preview?.stillImage), in: rect)
        XCTAssertEqual(context.data?.load(as: UInt8.self), 255)
        XCTAssertNil(preview?.animationData)
        XCTAssertEqual(preview?.hasGIFPreview, true)
        XCTAssertEqual(loader.cachedContent(for: url)?.hasGIFPreview, true)
        context.draw(try XCTUnwrap(description?.stillImage), in: rect)
        XCTAssertEqual(context.data?.load(as: UInt8.self), 0)
        XCTAssertNotNil(description?.animationData)
    }

    @MainActor
    func testDiscoverMountsPausesAndRemovesGIFWithLibraryPolicy() async throws {
        let url = try XCTUnwrap(URL(string: "https://8.8.8.8/black-opening"))
        let stills = WallpaperDescriptionImageLoader(retainsAnimation: false, protocolClasses: [PreviewFixture.self])
        let gifs = WallpaperDescriptionImageLoader(protocolClasses: [PreviewFixture.self])
        _ = await stills.content(for: .remote(url))
        _ = await gifs.content(for: .remote(url))
        func preview(hovered: Bool, scrolling: Bool = false) -> SteamWorkshopPreviewImage {
            let plays = MotionPreferenceResolver.allowsPreviewMotion(
                normalMode: .still, hoverMode: .animated, isHovered: hovered,
                respectsSystemReduceMotion: true, systemReduceMotionEnabled: false)
            return SteamWorkshopPreviewImage(
                request: .init(url: url, isTile: true), playsAnimation: plays,
                policy: .inspector(isLayoutTransitioning: scrolling), loader: stills, animationLoader: gifs)
        }
        let host = NSHostingView(rootView: preview(hovered: false))
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 200)
        func player(in view: NSView) -> WallpaperDescriptionAnimatedImageView? {
            if let image = view as? WallpaperDescriptionAnimatedImageView { return image }
            for child in view.subviews {
                if let image = player(in: child) { return image }
            }
            return nil
        }
        host.layoutSubtreeIfNeeded()
        XCTAssertNil(player(in: host))
        host.rootView = preview(hovered: true)
        let deadline = ContinuousClock.now + .seconds(2)
        while player(in: host) == nil && ContinuousClock.now < deadline {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
        }
        let mounted = try XCTUnwrap(player(in: host))
        XCTAssertTrue(mounted.animates)
        XCTAssertEqual(mounted.bounds.width, 200, accuracy: 1)
        host.rootView = preview(hovered: true, scrolling: true)
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(mounted.animates)
        host.rootView = preview(hovered: true)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(mounted.animates)
        host.rootView = preview(hovered: false)
        host.layoutSubtreeIfNeeded()
        XCTAssertNil(player(in: host))
    }

    func testLookaheadOnlyConsidersTwoAdjacentResizedTiles() throws {
        let root = "https://images.steamusercontent.com/ugc/123/"
        let page = try SteamWorkshopAPIClient.decodePage(data: Data("""
        {"response":{"publishedfiledetails":[
          {"publishedfileid":"1","preview_url":"\(root)a/"},
          {"publishedfileid":"2","preview_url":"\(root)b/"},
          {"publishedfileid":"3","preview_url":"\(root)c/?signature=s"},
          {"publishedfileid":"4","preview_url":"\(root)d/"}
        ]}}
        """.utf8))
        let urls = SteamWorkshopPreviewImages.lookahead(page.items, after: 1)
        XCTAssertEqual(urls, [SteamWorkshopPreviewImages.tileURL(try XCTUnwrap(URL(string: root + "b/")))])
        XCTAssertTrue(SteamWorkshopPreviewImages.lookahead(page.items, after: 4).isEmpty)
    }

    func testConcurrentCardsShareOneDecodedImageAndRevisitPaintsSynchronously() async throws {
        let loader = WallpaperDescriptionImageLoader(
            retainsAnimation: false, protocolClasses: [PreviewFixture.self]
        )
        // Numeric public addresses skip DNS. The protocol handles every request locally.
        let url = try XCTUnwrap(URL(string: "https://8.8.8.8/\(UUID().uuidString)"))
        let card = SteamWorkshopPreviewRequest(url: url, isTile: true)
        XCTAssertNil(card.cachedImage(in: loader))
        let absent = await loader.cachedOrLoadingImage(for: url)
        XCTAssertNil(absent)
        let images = await withTaskGroup(of: WallpaperDescriptionLoadedImage?.self) { group in
            for _ in 0..<24 {
                group.addTask { await loader.content(for: .remote(url)) }
            }
            var result: [CGImage] = []
            for await image in group {
                if let image { result.append(image.stillImage) }
            }
            return result
        }
        XCTAssertEqual(images.count, 24)
        let hit = try XCTUnwrap(card.cachedImage(in: loader))
        XCTAssertEqual(loader.cachedContent(for: url)?.hasGIFPreview, false)
        XCTAssertTrue(images.allSatisfy { $0 === hit })
        XCTAssertNil(loader.cachedImage(for: url.appendingPathComponent("different")))
    }

    func testCancelledLastCardStopsItsTransfer() async throws {
        let loader = WallpaperDescriptionImageLoader(
            retainsAnimation: false, protocolClasses: [PreviewFixture.self]
        )
        let url = try XCTUnwrap(URL(string: "https://8.8.8.8/pending"))
        let card = Task { await loader.content(for: .remote(url)) }
        await fulfillment(of: [PreviewFixture.started], timeout: 3)
        card.cancel()
        let result = await card.value
        XCTAssertNil(result)
        await fulfillment(of: [PreviewFixture.stopped], timeout: 3)
        XCTAssertNil(loader.cachedImage(for: url))
    }
}

private final class PreviewFixture: URLProtocol, @unchecked Sendable {
    static let started = XCTestExpectation(description: "Transfer started")
    static let stopped = XCTestExpectation(description: "Transfer cancelled")
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {
        if request.url?.path == "/pending" { Self.stopped.fulfill() }
    }
    override func startLoading() {
        let url = request.url!
        if url.path == "/pending" {
            Self.started.fulfill()
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "image/gif"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if url.path == "/black-opening" {
            // Black, white, white. GIF comment blocks push the second frame's
            // pixels past the first 16 KiB streaming probe.
            var gif = Data("GIF89a".utf8)
            gif.append(contentsOf: [1, 0, 1, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255])
            let descriptor: [UInt8] = [0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0]
            gif.append(contentsOf: descriptor + [2, 2, 0x44, 1, 0])
            func pad(to size: Int) {
                gif.append(contentsOf: [0x21, 0xfe])
                while gif.count + 1 < size {
                    let length = min(255, size - gif.count - 2)
                    gif.append(UInt8(length))
                    gif.append(Data(repeating: 65, count: length))
                }
                gif.append(0)
            }
            pad(to: 16384 - descriptor.count - 2)
            let white = descriptor + [2, 2, 0x4c, 1, 0]
            gif.append(contentsOf: white)
            gif.append(contentsOf: white)
            pad(to: 33000)
            gif.append(0x3b)
            client?.urlProtocol(self, didLoad: gif)
        } else {
            client?.urlProtocol(self, didLoad: Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==")!)
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}
