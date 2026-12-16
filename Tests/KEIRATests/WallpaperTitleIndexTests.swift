import XCTest
@testable import KEIRA

@MainActor
final class WallpaperTitleIndexTests: XCTestCase {
    private let english = WallpaperTitleIndex.Configuration(target: "en", revision: 0)

    func testOriginalAndTranslatedQueriesFindUnseenTitlesWithoutLosingFilters() async {
        let index = WallpaperTitleIndex()
        let originals = ["海", "森", "海", "Sunset", String(repeating: "a", count: 8193)]
        var matchesWhileSearching: [String] = []
        let job = index.update(titles: originals, configuration: english, translate: { request in
            ["海": "Ocean", "森": "Green Forest"][request.text]
        }, onChange: { [weak index] in
            guard let index else { return }
            matchesWhileSearching = originals.filter { index.matches($0, query: "FOREST") }
        })
        await job?.value
        XCTAssertEqual(matchesWhileSearching, ["森"])
        XCTAssertTrue(index.matches("森", query: "森"))
        XCTAssertTrue(index.matches("海", query: "oce"))
        XCTAssertTrue(index.matches("Sunset", query: "sun"))
        XCTAssertFalse(index.matches("Sunset", query: "forest"))
        XCTAssertEqual(index.total, 3)
        XCTAssertEqual(index.checked, 3)
        XCTAssertEqual(index.translations.count, 2)
        XCTAssertFalse(index.isIndexing)

        let projects = ["海", "森", "Sunset"].map { title in
            WallpaperProject(id: title, directoryURL: URL(fileURLWithPath: "/fixture"),
                             title: title, kind: .image, contentRating: .everyone)
        }
        let sorted = LibraryQuery().apply(to: projects, translatedTitles: index.translations)
        XCTAssertEqual(sorted.map(\.title), ["森", "海", "Sunset"])
        let favorites = LibraryQuery(favoritesOnly: true, sortDirection: .descending)
        XCTAssertEqual(favorites.apply(to: projects, translatedTitles: index.translations,
                                       favoriteProjectIDs: ["海", "森"]).map(\.title), ["海", "森"])
    }

    func testSwitchingLanguageAndDisablingRejectLateTranslations() async {
        let index = WallpaperTitleIndex()
        let source = ["海"]
        let old = index.update(titles: source, configuration: english,
                               translate: { _ in "Ocean" }, onChange: {})
        let new = index.update(titles: source, configuration: .init(target: "fr", revision: 0),
                               translate: { _ in "Océan bleu" }, onChange: {})
        await old?.value
        await new?.value
        index.record("Sea", for: .init(text: "海", target: "en", revision: 0))
        XCTAssertEqual(index.translations, ["海": "Océan bleu"])
        XCTAssertTrue(index.matches("海", query: "ocean bleu"))
        index.update(titles: source, configuration: nil, translate: { _ in "Unexpected" }, onChange: {})
        index.record("Océan", for: .init(text: "海", target: "fr", revision: 0))
        XCTAssertTrue(index.translations.isEmpty)
        XCTAssertTrue(index.matches("海", query: "海"))
        XCTAssertFalse(index.matches("海", query: "bleu"))
    }

    func testNewLanguagePackRetriesMissingNamesAndDropsRemovedTitles() async {
        let index = WallpaperTitleIndex()
        await index.update(titles: ["海", "森"], configuration: english,
                           translate: { $0.text == "海" ? "Ocean" : nil }, onChange: {})?.value
        XCTAssertNil(index.translations["森"])
        let job = index.update(titles: ["森"], configuration: .init(target: "en", revision: 1),
                               translate: { _ in "Woods" }, onChange: {})
        index.record("Old result", for: .init(text: "森", target: "en", revision: 0))
        index.record("Forest", for: .init(text: "森", target: "en", revision: 1))
        XCTAssertTrue(index.matches("森", query: "forest"))
        await job?.value
        XCTAssertEqual(index.translations, ["森": "Forest"])
    }
}
