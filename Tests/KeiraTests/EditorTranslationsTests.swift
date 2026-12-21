import XCTest
@testable import Keira

final class EditorTranslationsTests: XCTestCase {
    func testSceneTranslationsSurviveReopenAndCanBeRemoved() throws {
        try withTemporaryDirectory { temporary in
            let root = temporary.resolvingSymlinksInPath()
            let copy = try EditorSceneCopy(title: "Test", width: 640, height: 360, background: 0)
            var label = copy.scene.newLayer(id: 1, objectID: 2)
            label.controls.labels[.text] = "Caption"
            label.controls.translations[.text] = ["es-es":"Título"]
            let item = try copy.publish(copy.scene.layers + [label], title: "A", into: root)
            let file = try String(contentsOf: item.directoryURL.appendingPathComponent("project.json"), encoding: .utf8)
            let table = try EditorTranslations(file)
            let entry = try XCTUnwrap(table.entries.first)
            XCTAssertEqual(table.value(for: entry, language: "es-es"), "Título")
            XCTAssertEqual(table.value(for: entry, language: "en-us"), "Caption")
            let next = try EditorSceneCopy(item)
            var layers = next.scene.layers
            XCTAssertEqual(layers[1].controls.translations, label.controls.translations)
            layers[1].controls.translations = [:]
            let changed = try next.publish(layers, title: "B", into: root)
            let manifest = try String(contentsOf: changed.directoryURL.appendingPathComponent("project.json"), encoding: .utf8)
            XCTAssertFalse(manifest.contains("Título"))
            XCTAssertEqual(try EditorTranslations(manifest).entries.first?.label, "Caption")
        }
    }

    func testPropertyAndOptionTranslationPreserveConditionsAndOtherLanguages() throws {
        let manifest = """
        {"title":"Night","type":"web","file":"index.html","general":{
         "localization":{"de-de":{"user_season":"Jahreszeit"},"en-us":{"user_season":"Season"}},
         "properties":{"season":{"type":"combo","text":"user_season","value":"summer",
           "condition":"visible.value","options":[{"label":"Summer","value":"summer"},{"label":"Winter","value":"winter"}]}}
        }}
        """
        let page = try EditorTranslations(manifest)
        let label = try XCTUnwrap(page.entries.first)
        XCTAssertEqual(page.value(for: label, language: "de-de"), "Jahreszeit")
        let second = try EditorTranslations(page.applying(label, language: "fr-fr", text: "Saison", english: "Season"))
        XCTAssertEqual(second.value(for: label, language: "de-de"), "Jahreszeit")
        XCTAssertEqual(second.value(for: label, language: "fr-fr"), "Saison")
        let choice = try XCTUnwrap(second.entries.last)
        let updated = try second.applying(choice, language: "fr-fr", text: "Hiver", english: "Winter")
        let third = try EditorTranslations(updated)
        let translated = try XCTUnwrap(third.entries.last)
        XCTAssertTrue(translated.label.hasPrefix("user_keira_"))
        XCTAssertEqual(third.value(for: translated, language: "fr-fr"), "Hiver")
        XCTAssertEqual(third.value(for: translated, language: "en-us"), "Winter")
        let root = try JSONDecoder().decode([String:JSONValue].self, from: Data(updated.utf8))
        let general = try XCTUnwrap(root["general"]?.objectValue)
        let property = try XCTUnwrap(general["properties"]?.objectValue?["season"]?.objectValue)
        XCTAssertEqual(property["condition"], .string("visible.value"))
        XCTAssertEqual(property["value"], .string("summer"))
        XCTAssertEqual(property["options"]?.arrayValue?.last?.objectValue?["value"], .string("winter"))
        XCTAssertThrowsError(try second.applying(choice, language: "bad", text: "Invalid", english: "English"))
        XCTAssertThrowsError(try second.applying(choice, language: "es-es", text: " ", english: "English"))
    }
}
