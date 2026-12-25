import AppKit
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Keira

final class WallpaperDescriptionParserTests: XCTestCase {
    func testBlockSpacingDoesNotCountAsDescriptionContent() {
        let image = "[img]https://images.example.com/preview.png[/img]"
        let document = WallpaperDescriptionParser().parse(
            " \r\n[i] Quote [/i]\n[url=https://example.com]Author[/url]\n\n\(image)\r\n \(image)\n\n"
        )
        XCTAssertEqual(document.blocks.count, 3)
        guard case let .text(spans) = document.blocks.first else { return XCTFail("Missing quote") }
        XCTAssertEqual(spans.map(\.text).joined(), "Quote \nAuthor")
        XCTAssertTrue(spans.first?.traits.contains(.italic) == true)
        XCTAssertEqual(spans.last?.link?.host, "example.com")
        XCTAssertTrue(WallpaperDescriptionParser().parse(" \n[br]\n ").blocks.isEmpty)
    }

    @MainActor
    func testCollapsedDescriptionEndsAtLastVisibleLineBeforeParagraphBreak() {
        let view = WallpaperDescriptionNativeTextView()
        view.textContainer?.maximumNumberOfLines = WallpaperDescriptionExpansionMetrics.collapsedLineLimit
        view.textContainer?.lineBreakMode = .byTruncatingTail
        let quote = "First\n\nThird\nAuthor"
        view.string = quote
        let preview = view.fittingSize(for: 272)
        view.string = quote + "\n\n \nMore"
        XCTAssertEqual(view.fittingSize(for: 272).height, preview.height, accuracy: 0.5)
        view.textContainer?.maximumNumberOfLines = 0
        view.textContainer?.lineBreakMode = .byWordWrapping
        XCTAssertGreaterThan(view.fittingSize(for: 272).height, preview.height)
        view.string = "First\nThird\nAuthor"
        XCTAssertLessThan(view.fittingSize(for: 272).height, preview.height)
    }

    @MainActor
    func testRichPreviewTrimsBlankLinesBeforeEmojiAndKeepsExpansionAvailable() {
        let quote = "One\nTwo\nThree\n― Author"
        func height(_ body: String, limit: Int?) -> CGFloat {
            let text = NSAttributedString(string: body, attributes: [.font: NSFont.systemFont(ofSize: 12)])
            let view = WallpaperDescriptionText(text: text, lineLimit: limit, alignment: .leading)
            return NSHostingView(rootView: view.fixedSize(horizontal: false, vertical: true)
                .frame(width: 272)).fittingSize.height
        }

        let body = quote + "\n\n\nTitle ⛰️🍂\n\nCredits"
        let limit = WallpaperDescriptionExpansionMetrics.collapsedLineLimit
        XCTAssertEqual(height(body, limit: limit), height(quote, limit: nil), accuracy: 0.5)
        XCTAssertGreaterThan(height(body, limit: nil), height(body, limit: limit))
    }

    func testParsesNestedFormattingHeadingsAndSafeLinks() {
        let document = WallpaperDescriptionParser().parse(
            "[h1]Title[/h1][b]Bold [i]and italic[/i][/b] "
                + "[url=https://steamcommunity.com/sharedfiles/filedetails/?id=1]Workshop[/url] "
                + "https://example.com/help"
        )
        let spans = textSpans(in: document)

        XCTAssertTrue(spans.contains { $0.text == "Title" && $0.traits.contains(.heading(1)) })
        XCTAssertTrue(spans.contains { $0.text == "Bold " && $0.traits.contains(.bold) })
        XCTAssertTrue(spans.contains {
            $0.text == "and italic"
                && $0.traits.contains(.bold)
                && $0.traits.contains(.italic)
        })
        XCTAssertEqual(
            spans.first(where: { $0.text == "Workshop" })?.link?.host,
            "steamcommunity.com"
        )
        XCTAssertEqual(
            spans.first(where: { $0.text == "https://example.com/help" })?.link?.host,
            "example.com"
        )
    }

    func testParsesHTTPSAndContainedLocalImagesAsSeparateBlocks() {
        let baseURL = URL(fileURLWithPath: "/tmp/Keira Workshop Project", isDirectory: true)
        let document = WallpaperDescriptionParser(baseDirectoryURL: baseURL).parse(
            "Before[img]https://images.example.com/preview.png[/img]"
                + "[img]assets/banner.jpg[/img]After"
        )

        XCTAssertEqual(document.blocks.count, 4)
        guard case let .image(remote, remoteLink) = document.blocks[1],
              case let .image(local, localLink) = document.blocks[2] else {
            return XCTFail("Expected adjacent remote and local image blocks")
        }
        XCTAssertEqual(remote, .remote(URL(string: "https://images.example.com/preview.png")!))
        XCTAssertNil(remoteLink)
        XCTAssertEqual(
            local,
            .local(baseURL.appendingPathComponent("assets/banner.jpg").standardizedFileURL)
        )
        XCTAssertNil(localLink)
    }

    func testUnsafeLinksImagesAndHTMLRemainInertLiteralText() {
        let document = WallpaperDescriptionParser(
            baseDirectoryURL: URL(fileURLWithPath: "/tmp/safe", isDirectory: true)
        ).parse(
            "[url=javascript:alert(1)]bad[/url] "
                + "[img]http://example.com/not-secure.png[/img] "
                + "[img]https://127.0.0.1/private.png[/img] "
                + "[img]../outside.png[/img] <script>alert('no')</script>"
        )
        let spans = textSpans(in: document)
        let combinedText = spans.map(\.text).joined()

        XCTAssertFalse(spans.contains { $0.link != nil })
        XCTAssertFalse(document.blocks.contains {
            if case .image = $0 { true } else { false }
        })
        XCTAssertTrue(combinedText.contains("[url=javascript:alert(1)]bad[/url]"))
        XCTAssertTrue(combinedText.contains("[img]http://example.com/not-secure.png[/img]"))
        XCTAssertTrue(combinedText.contains("[img]https://127.0.0.1/private.png[/img]"))
        XCTAssertTrue(combinedText.contains("[img]../outside.png[/img]"))
        XCTAssertTrue(combinedText.contains("<script>alert('no')</script>"))
    }

    func testRemoteImagePolicyRejectsLoopbackAndPrivateLiteralHosts() {
        let rejectedTargets = [
            "https://localhost/a.png",
            "https://localhost./a.png",
            "https://printer.local/a.png",
            "https://127.0.0.1/a.png",
            "https://127.1/a.png",
            "https://2130706433/a.png",
            "https://0x7f000001/a.png",
            "https://10.0.0.4/a.png",
            "https://192.168.1.4/a.png",
            "https://[::1]/a.png",
            "https://[::ffff:127.0.0.1]/a.png",
            "https://[fc00::1]/a.png",
            "https://[fe80::1]/a.png",
        ]
        for target in rejectedTargets {
            XCTAssertFalse(
                WallpaperDescriptionRemoteImagePolicy.allows(URL(string: target)!),
                "Expected policy to reject \(target)"
            )
        }
        XCTAssertTrue(WallpaperDescriptionRemoteImagePolicy.allows(URL(string: "https://images.example.com/a.png")!))
        XCTAssertTrue(WallpaperDescriptionRemoteImagePolicy.allows(URL(string: "https://8.8.8.8/a.png")!))
        XCTAssertTrue(WallpaperDescriptionRemoteImagePolicy.allows(URL(string: "https://[2001:4860:4860::8888]/a.png")!))
    }

    func testRedirectDelegateRejectsPrivateDestinationBeforeFollowingIt() {
        let delegate = WallpaperDescriptionImageSessionDelegate()
        let privateTargets = [
            "https://127.1/redirected.png",
            "https://2130706433/redirected.png",
            "https://[::ffff:127.0.0.1]/redirected.png",
        ]

        for target in privateTargets {
            let request = URLRequest(url: URL(string: target)!)
            XCTAssertNil(
                delegate.validatedRedirectRequest(request),
                "Expected redirect delegate to reject \(target)"
            )
        }
    }

    func testCodeAndNoparseDoNotInterpretNestedTagsOrLinks() {
        let document = WallpaperDescriptionParser().parse(
            "[code][b]literal[/b] https://example.com[/code]"
                + "[noparse][i]also literal[/i][/noparse]"
        )
        let spans = textSpans(in: document)

        XCTAssertTrue(spans.contains {
            $0.text == "[b]literal[/b] https://example.com"
                && $0.traits.contains(.code)
                && $0.link == nil
        })
        XCTAssertTrue(spans.contains {
            $0.text == "[i]also literal[/i]"
                && !$0.traits.contains(.italic)
                && $0.link == nil
        })
    }

    func testListsQuotesLineBreaksDividerAndTextTraits() {
        let document = WallpaperDescriptionParser().parse(
            "[quote]Quoted[/quote][list][*]One[*][u]Two[/u][/list][br]"
                + "[strike]Old[/strike][hr]New"
        )
        let spans = textSpans(in: document)
        let combinedText = spans.map(\.text).joined()

        XCTAssertTrue(combinedText.contains("▎ Quoted"))
        XCTAssertTrue(combinedText.contains("• One"))
        XCTAssertTrue(combinedText.contains("• Two"))
        XCTAssertTrue(spans.contains { $0.text == "Two" && $0.traits.contains(.underline) })
        XCTAssertTrue(spans.contains { $0.text == "Old" && $0.traits.contains(.strikethrough) })
        XCTAssertTrue(document.blocks.contains { $0 == .divider })
    }

    func testMismatchedCloseTagStaysVisibleInsteadOfChangingTheStack() {
        let document = WallpaperDescriptionParser().parse("[b][i]Text[/b][/i]")
        let spans = textSpans(in: document)
        let combinedText = spans.map(\.text).joined()

        XCTAssertEqual(combinedText, "Text[/b]")
        XCTAssertTrue(spans.first?.traits.contains(.bold) == true)
        XCTAssertTrue(spans.first?.traits.contains(.italic) == true)
    }

    func testSchemelessSteamLinkAndLinkedImageKeepTheirDestinations() {
        let linkDocument = WallpaperDescriptionParser().parse(
            "[url=store.steampowered.com/app/431960]Wallpaper Engine[/url]"
        )
        let link = textSpans(in: linkDocument).first?.link
        XCTAssertEqual(link?.scheme, "https")
        XCTAssertEqual(link?.host, "store.steampowered.com")

        let imageDocument = WallpaperDescriptionParser().parse(
            "[url=https://ko-fi.com/example][img]https://i.imgur.com/banner.png[/img][/url]"
        )
        guard case let .image(source, imageLink) = imageDocument.blocks.first else {
            return XCTFail("Expected a linked image block")
        }
        XCTAssertEqual(source, .remote(URL(string: "https://i.imgur.com/banner.png")!))
        XCTAssertEqual(imageLink?.host, "ko-fi.com")
    }

    func testSteamFormattingSupportsPairedDividerSpoilerOrderedListQuoteAndTable() {
        let document = WallpaperDescriptionParser().parse(
            "[hr][/hr][spoiler]secret[/spoiler]"
                + "[olist][*]One[*]Two[/olist]"
                + "[quote=Alice]Hi[/quote]"
                + "[table noborder=1][tr][th]Name[/th][th]Age[/th][/tr]"
                + "[tr][td]Sam[/td][td]42[/td][/tr][/table]"
        )
        let spans = textSpans(in: document)
        let combinedText = spans.map(\.text).joined()
        let dividerCount = document.blocks.filter { block in
            if case .divider = block { return true }
            return false
        }.count

        XCTAssertEqual(dividerCount, 1)
        XCTAssertTrue(spans.contains { $0.text.contains("secret") && $0.traits.contains(.spoiler) })
        XCTAssertTrue(combinedText.contains("1. One"))
        XCTAssertTrue(combinedText.contains("2. Two"))
        XCTAssertTrue(combinedText.contains("Alice wrote:\n▎ Hi"))
        XCTAssertTrue(combinedText.contains("Name\tAge"))
        XCTAssertTrue(combinedText.contains("Sam\t42"))
        XCTAssertFalse(combinedText.contains("[/hr]"))
        XCTAssertFalse(combinedText.contains("[table"))
    }

    func testParserBoundsSourceLengthAndNumberOfImageBlocks() {
        let oversizedText = String(
            repeating: "x",
            count: WallpaperDescriptionParser.maximumSourceCharacters + 100
        )
        let boundedDocument = WallpaperDescriptionParser().parse(oversizedText)
        let boundedText = textSpans(in: boundedDocument).map(\.text).joined()
        XCTAssertLessThanOrEqual(
            boundedText.count,
            WallpaperDescriptionParser.maximumSourceCharacters + 2
        )
        XCTAssertTrue(boundedText.hasSuffix("…"))

        let imageMarkup = (0 ... WallpaperDescriptionParser.maximumImageBlocks)
            .map { "[img]https://images.example.com/\($0).png[/img]" }
            .joined()
        let imageDocument = WallpaperDescriptionParser().parse(imageMarkup)
        let imageCount = imageDocument.blocks.filter { block in
            if case .image = block { return true }
            return false
        }.count
        XCTAssertEqual(imageCount, WallpaperDescriptionParser.maximumImageBlocks)
        XCTAssertTrue(textSpans(in: imageDocument).map(\.text).joined().contains("[Additional image omitted]"))
    }

    func testLocalImageLoaderEnforcesByteLimit() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Keira-description-image-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let pngData = Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        )!
        let imageURL = directory.appendingPathComponent("pixel.png")
        try pngData.write(to: imageURL)
        let source = WallpaperDescriptionDocument.ImageSource.local(imageURL)

        let acceptedLoader = WallpaperDescriptionImageLoader(maximumDownloadBytes: pngData.count)
        let acceptedImage = await acceptedLoader.image(for: source)
        XCTAssertNotNil(acceptedImage)

        let rejectedLoader = WallpaperDescriptionImageLoader(maximumDownloadBytes: pngData.count - 1)
        let rejectedImage = await rejectedLoader.image(for: source)
        XCTAssertNil(rejectedImage)
    }

    func testLocalImageLoaderPreservesAnimatedGIFData() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Keira-description-gif-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let imageURL = directory.appendingPathComponent("animation.gif")
        try makeAnimatedGIF().write(to: imageURL)
        let content = await WallpaperDescriptionImageLoader().content(
            for: .local(imageURL)
        )

        XCTAssertNotNil(content?.stillImage)
        XCTAssertTrue(content?.isAnimated == true)
        XCTAssertNotNil(content?.animationData)
    }

    @MainActor
    func testDescriptionAnimatedImageViewPlaysAndRemainsLinkTransparent() throws {
        let imageView = WallpaperDescriptionAnimatedImageView()
        imageView.setImageData(try makeAnimatedGIF())

        XCTAssertNotNil(imageView.image)
        XCTAssertTrue(imageView.animates)
        XCTAssertNil(imageView.hitTest(.zero))

        imageView.setPlaybackPaused(true)
        XCTAssertFalse(imageView.animates)
    }

    @MainActor
    func testReopeningAboutUsesCachedGIFSizeOnFirstLayout() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("badge.gif")
        try makeAnimatedGIF(width: 96, height: 16).write(to: url)
        let source = WallpaperDescriptionDocument.ImageSource.local(url)
        let loader = WallpaperDescriptionImageLoader()
        let link = try XCTUnwrap(URL(string: "https://example.com"))

        func row(height: CGFloat) -> NSHostingView<some View> {
            NSHostingView(rootView: WallpaperDescriptionImageView(
                source: source, link: link, maximumHeight: height, loader: loader
            ).frame(width: 240, alignment: .leading))
        }

        // No network or run-loop delay. Inspect the very first layout, before
        // the row's asynchronous task can replace a placeholder.
        let pending = row(height: 150).fittingSize.height
        XCTAssertGreaterThan(pending, 0)
        XCTAssertLessThan(pending, 32)
        let loaded = await loader.content(for: source)
        XCTAssertTrue(loaded?.isAnimated == true)
        try FileManager.default.removeItem(at: url)
        for limit: CGFloat in [150, 280, 150, 280] {
            let host = row(height: limit)
            XCTAssertEqual(host.fittingSize.height, 16, accuracy: 1)
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            XCTAssertNotNil(firstDescendant(of: WallpaperDescriptionAnimatedImageView.self, in: host))
            XCTAssertNotNil(firstDescendant(of: PointingHandCursorRegionView.self, in: host))
        }
    }

    @MainActor
    func testLinkedDescriptionImagesFitTheInspectorWithoutOverlappingText() throws {
        let link = try XCTUnwrap(URL(string: "https://example.com"))
        for (width, height, limit, expected) in [
            (960, 120, 150, CGSize(width: 240, height: 30)),
            (400, 800, 150, CGSize(width: 75, height: 150)),
            (400, 800, 280, CGSize(width: 140, height: 280)),
            (96, 24, 150, CGSize(width: 96, height: 24))
        ] {
            let still = try makeImage(color: .systemBlue, width: width, height: height)
            let gif = try makeAnimatedGIF(width: width, height: height)
            for animation in [nil, gif] {
                let content = WallpaperDescriptionLoadedImage(stillImage: still, animationData: animation)
                let host = NSHostingView(rootView: VStack(alignment: .leading, spacing: 10) {
                    Color.clear.frame(height: 20)
                    WallpaperDescriptionMedia(content: content, destination: link, maximumHeight: CGFloat(limit))
                    Color.clear.frame(height: 20)
                }.frame(width: 240))
                let size = host.fittingSize
                XCTAssertEqual(size.height, expected.height + 60, accuracy: 1)
                host.frame = CGRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                let cursor = try XCTUnwrap(firstDescendant(of: PointingHandCursorRegionView.self, in: host))
                XCTAssertEqual(cursor.bounds.width, expected.width, accuracy: 1)
                XCTAssertEqual(cursor.bounds.height, expected.height, accuracy: 1)
                if animation != nil {
                    let view = try XCTUnwrap(firstDescendant(of: WallpaperDescriptionAnimatedImageView.self, in: host))
                    let rect = view.convert(view.bounds, to: host)
                    XCTAssertEqual(rect.width, expected.width, accuracy: 1)
                    XCTAssertEqual(rect.height, expected.height, accuracy: 1)
                    XCTAssertEqual(rect.minY, 30, accuracy: 1)
                    XCTAssertGreaterThanOrEqual(rect.minX, 0)
                    XCTAssertLessThanOrEqual(rect.maxX, 240)
                }
            }
        }
    }

    func testTextBeforeImageRemainsInTheSameAuthoredBlockOrder() {
        let document = WallpaperDescriptionParser().parse(
            "There are times when old hopes should be forgotten and new ones created.\n\n"
                + "Friedrich Schiller (1759-1805)\n\n\n🖼️ Hope [4K] "
                + "[img]https://i.imgur.com/xZBYmTY.gif[/img]\n\nAnimated by "
                + "[url=https://example.com]Artist[/url]"
        )

        guard document.blocks.count == 3,
              case let .text(beforeImage) = document.blocks[0],
              case .image = document.blocks[1],
              case .text = document.blocks[2] else {
            return XCTFail("Expected text, image, then text")
        }
        XCTAssertTrue(beforeImage.map(\.text).joined().contains("Hope [4K]"))
    }

    @MainActor
    func testPointingHandCursorRegionDoesNotInterceptClicks() {
        let cursorRegion = PointingHandCursorRegionView()
        XCTAssertNil(cursorRegion.hitTest(.zero))
    }

    @MainActor
    func testNativeDescriptionTextPreservesClickableLinkAttributes() throws {
        var text = AttributedString("Plain Link")
        let linkRange = try XCTUnwrap(text.range(of: "Link"))
        text[linkRange].link = URL(string: "https://example.com")!
        text.font = .callout

        let hostingView = NSHostingView(rootView: WallpaperDescriptionText(
            text: NSAttributedString(text),
            lineLimit: nil,
            alignment: .leading
        ))
        hostingView.frame = NSRect(x: 0, y: 0, width: 240, height: 80)
        hostingView.layoutSubtreeIfNeeded()

        let textView = try XCTUnwrap(
            firstDescendant(of: WallpaperDescriptionNativeTextView.self, in: hostingView)
        )
        XCTAssertTrue(textView.isSelectable)
        XCTAssertFalse(textView.isEditable)
        XCTAssertEqual(
            textView.textStorage?.attribute(.link, at: 6, effectiveRange: nil) as? URL,
            URL(string: "https://example.com")!
        )
        XCTAssertEqual(
            textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
            NSColor.secondaryLabelColor
        )
        XCTAssertEqual(
            textView.textStorage?.attribute(.foregroundColor, at: 6, effectiveRange: nil) as? NSColor,
            NSColor.linkColor
        )
    }

    private func makeAnimatedGIF(width: Int = 2, height: Int = 2) throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            data,
            UTType.gif.identifier as CFString,
            2,
            nil
        ))
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)
        for color in [NSColor.systemBlue, NSColor.systemPink] {
            let image = try makeImage(color: color, width: width, height: height)
            CGImageDestinationAddImage(destination, image, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]
            ] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func makeImage(color: NSColor, width: Int = 2, height: Int = 2) throws -> CGImage {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    @MainActor
    private func firstDescendant<ViewType: NSView>(
        of type: ViewType.Type,
        in root: NSView
    ) -> ViewType? {
        if let match = root as? ViewType { return match }
        for subview in root.subviews {
            if let match = firstDescendant(of: type, in: subview) { return match }
        }
        return nil
    }

    private func textSpans(
        in document: WallpaperDescriptionDocument
    ) -> [WallpaperDescriptionDocument.Span] {
        document.blocks.flatMap { block -> [WallpaperDescriptionDocument.Span] in
            if case let .text(spans) = block {
                return spans
            }
            return []
        }
    }
}

private final class WorkshopImageFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let mime = url.lastPathComponent == "text" ? "text/plain" : "image/gif"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": mime])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // First GIF frame followed by a second frame and a trailer.
        var frame = Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==")!
        frame.removeLast()
        let repeatFrame = Data(frame.dropFirst(19))
        for _ in 0..<1200 { frame.append(repeatFrame) }
        client?.urlProtocol(self, didLoad: frame)
        client?.urlProtocol(self, didLoad: Data([0x3b]))
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension WallpaperDescriptionParserTests {
    func testWorkshopImageTransfersEnforceStreamingBoundsAndStopAfterFirstFrame() async throws {
        let delegate = WallpaperDescriptionImageSessionDelegate()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WorkshopImageFixture.self]
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        // The protocol intercepts all requests. A numeric public address skips DNS.
        let url = try XCTUnwrap(URL(string: "https://8.8.8.8/tile"))
        let request = URLRequest(url: url)
        let full = await delegate.data(for: request, session: session, limit: 65536)
        let tile = await delegate.data(for: request, session: session, limit: 65536, firstFrameOnly: true)
        let bytes = try XCTUnwrap(tile)
        XCTAssertLessThan(bytes.count, try XCTUnwrap(full).count)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        XCTAssertNotNil(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let overflow = await delegate.data(for: request, session: session, limit: bytes.count)
        XCTAssertNil(overflow)
        let invalid = await delegate.data(for: URLRequest(url: url.deletingLastPathComponent().appendingPathComponent("text")),
                                          session: session, limit: 65536)
        XCTAssertNil(invalid)
    }
}
