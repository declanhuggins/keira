import XCTest
@testable import KEIRA

final class WallpaperPropertyTextParserTests: XCTestCase {
    func testConvertsWallpaperEngineHTMLFormattingIntoInertDescriptionMarkup() throws {
        let markup = try XCTUnwrap(
            WallpaperPropertyTextParser.formattedMarkup(
                from: "<center><p><h3><b>Important &amp; safe</b></h3></p></center>"
            )
        )
        let document = WallpaperDescriptionParser().parse(markup)
        let spans = textSpans(in: document)

        XCTAssertTrue(spans.contains {
            $0.text == "Important & safe"
                && $0.traits.contains(.center)
                && $0.traits.contains(.heading(3))
                && $0.traits.contains(.bold)
        })
        XCTAssertFalse(spans.map(\.text).joined().contains("<"))
    }

    func testConvertsHTTPImageToPolicyCheckedHTTPSImage() throws {
        let markup = try XCTUnwrap(
            WallpaperPropertyTextParser.formattedMarkup(
                from: #"<br><p><center><img src=http://images.example.com/banner.png></center>"#
            )
        )
        let document = WallpaperDescriptionParser().parse(markup)

        guard case let .image(source, _) = try XCTUnwrap(
            document.blocks.first(where: { if case .image = $0 { true } else { false } })
        ) else {
            return XCTFail("Expected an image block")
        }
        XCTAssertEqual(source.url.absoluteString, "https://images.example.com/banner.png")
    }

    func testDropsActiveAndUnsafeMarkupWithoutLeavingRawTags() throws {
        let source = #"<script>alert(1)</script><b>Safe</b><img src="http://127.0.0.1/a.png">"#
        let markup = try XCTUnwrap(
            WallpaperPropertyTextParser.formattedMarkup(from: source)
        )
        XCTAssertFalse(markup.contains("alert"))
        XCTAssertFalse(markup.contains("127.0.0.1"))
        XCTAssertEqual(WallpaperPropertyTextParser.plainText(from: source), "Safe")
    }

    func testFlattensWallpaperEnginePropertyPresentationTagsToPlainText() {
        XCTAssertEqual(
            WallpaperPropertyTextParser.plainText(from: "<hr>Zoom<hr>"),
            "Zoom"
        )
        XCTAssertEqual(
            WallpaperPropertyTextParser.plainText(
                from: "<hr><span class='ugcDanger'>Bar Visualizer 1 : Disabled</span><hr>"
            ),
            "Bar Visualizer 1 : Disabled"
        )
        XCTAssertEqual(
            WallpaperPropertyTextParser.plainText(
                from: "Audio Smooth Delay<br><small>default: 50ms</small>"
            ),
            "Audio Smooth Delay\ndefault: 50ms"
        )
        XCTAssertEqual(
            WallpaperPropertyTextParser.plainText(
                from: "Select Image<br><sub>(.png for best effect)</sub>"
            ),
            "Select Image\n(.png for best effect)"
        )
    }

    func testFreeScalingIsAvailableForPerWallpaperFraming() {
        XCTAssertTrue(WallpaperScaling.allCases.contains(.free))
        XCTAssertEqual(WallpaperScaling.free.title, "Free")
    }

    private func textSpans(
        in document: WallpaperDescriptionDocument
    ) -> [WallpaperDescriptionDocument.Span] {
        document.blocks.flatMap { block -> [WallpaperDescriptionDocument.Span] in
            guard case let .text(spans) = block else { return [] }
            return spans
        }
    }
}
