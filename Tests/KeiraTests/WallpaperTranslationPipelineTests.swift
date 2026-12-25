import SwiftUI
import XCTest
@testable import Keira

@MainActor
final class WallpaperTranslationPipelineTests: XCTestCase {
    func testPropertyLabelsPreferAuthoredEnglishAndResolveShortOptions() {
        let label = WallpaperTranslationRequest.englishPropertyLabel
        XCTAssertEqual(label("图片设置 / photos setting", "en-US"), "Photos setting")
        XCTAssertEqual(label("透视设置 / x-ray setting", "en"), "X-ray setting")
        XCTAssertEqual(label("On / 打开", "en"), "On")
        XCTAssertEqual(label("无", "en"), "None")
        XCTAssertEqual(label("打开", "en"), "On")
        XCTAssertEqual(label("关闭", "en"), "Off")
        XCTAssertNil(label("无", "zh-Hans"))
        XCTAssertNil(label("打开 / On", "fr"))
        XCTAssertNil(label("Day / Night", "en"))
        XCTAssertNil(label("图片 / 2", "en"))
    }

    func testLibraryTitleCacheSurvivesRestartAndRespectsRevisionAndDisable() async throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = WallpaperTitleCache(directory: directory)
        let configuration = WallpaperTitleIndex.Configuration(target: "en", revision: 1)
        let first = WallpaperTitleIndex()
        await first.update(titles: ["海"], configuration: configuration, cache: cache,
                           translate: { _ in "Ocean" }, onChange: {})?.value
        let second = WallpaperTitleIndex()
        await second.update(titles: ["海", "山"], configuration: configuration, cache: cache,
                            translate: { request in
                                XCTAssertEqual(request.text, "山")
                                return "Mountain"
                            }, onChange: {})?.value
        XCTAssertEqual(second.translations, ["海": "Ocean", "山": "Mountain"])
        XCTAssertEqual(second.checked, 2)
        let refreshed = await cache.restore(["海"], configuration: .init(target: "en", revision: 2))
        XCTAssertTrue(refreshed.isEmpty)
        await second.update(titles: [], configuration: nil, cache: cache,
                            translate: { _ in nil }, onChange: {})?.value
        let cleared = await cache.restore(["海"], configuration: configuration)
        XCTAssertTrue(cleared.isEmpty)
    }

    func testDescriptionKeepsOriginalStructureAndDoesNotTranslateURLsOrCode() async throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/page"))
        let image = WallpaperDescriptionDocument.ImageSource.remote(url)
        let original = WallpaperDescriptionDocument(blocks: [
            .text([.init(text: "  海\n\n森 ", traits: [.heading(1)], link: nil),
                   .init(text: "海", traits: [.bold], link: url),
                   .init(text: "海", traits: [.code], link: nil),
                   .init(text: url.absoluteString, traits: [], link: url)]),
            .divider, .image(image, link: url)
        ])
        let result = await original.translated(target: "en", revision: 0) { request in
            ["海": "Ocean", "森": "Forest"][request.text] ?? "Unexpected"
        }
        let translated = try XCTUnwrap(result)
        XCTAssertEqual(translated.blocks[0], .text([
            .init(text: "  Ocean\n\nForest ", traits: [.heading(1)], link: nil),
            .init(text: "Ocean", traits: [.bold], link: url),
            .init(text: "海", traits: [.code], link: nil),
            .init(text: url.absoluteString, traits: [], link: url)
        ]))
        XCTAssertEqual(original.blocks.dropFirst(), translated.blocks.dropFirst())
    }

    func testVisibleAndBackgroundRequestsShareWorkAndRevisionInvalidatesCache() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires on-device translation") }
        actor Recorder {
            var requests: [WallpaperTranslationRequest] = []
            func record(_ batch: [WallpaperTranslationRequest]) -> [Int: String] {
                requests += batch
                return [0: "Ocean"]
            }
        }
        let recorder = Recorder()
        let translator = WallpaperTranslator { await recorder.record($0) }
        let text = "这是一个美丽的海洋世界。"
        let request = WallpaperTranslationRequest(text: text, target: "en", revision: 0)
        async let indexed = translator.translate(request, visible: false)
        async let visible = translator.translate(request)
        let results = await [indexed, visible]
        XCTAssertEqual(results, ["Ocean", "Ocean"])
        let refreshed = WallpaperTranslationRequest(text: text, target: "en", revision: 1)
        _ = await translator.translate(refreshed)
        let requests = await recorder.requests
        XCTAssertEqual(requests, [request, refreshed])
    }

    func testDescriptionMeasurementDoesNotResizeLiveViewOrReusePreviousHeight() {
        let view = WallpaperDescriptionNativeTextView()
        view.frame = NSRect(x: 0, y: 0, width: 245, height: 80)
        view.string = String(repeating: "A long description with many lines. ", count: 24)
        let frame = view.frame
        let narrow = view.fittingSize(for: 180)
        let wide = view.fittingSize(for: 400)
        XCTAssertEqual(view.frame, frame)
        XCTAssertGreaterThan(narrow.height, wide.height)
        view.string = "Short"
        XCTAssertLessThan(view.fittingSize(for: 180).height, wide.height)
    }

    func testWorkshopPagingKeepsItsSizeWhileLoadingOrRetrying() {
        func size(_ loading: Bool, _ retry: Bool) -> CGSize {
            let control = WorkshopPageControl(loaded: 30, total: 900, loading: loading, retry: retry, preloadBoundary: 500) {}
            return NSHostingView(rootView: control.frame(width: 280)).fittingSize
        }
        XCTAssertEqual(size(false, false), size(true, false))
        XCTAssertEqual(size(false, false), size(false, true))
    }
}
