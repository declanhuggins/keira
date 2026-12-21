import XCTest
@testable import KEIRA

final class EditorWorkshopMetadataTests: XCTestCase {
    func testUnrunWebEditsSeedSubmissionWithoutInheritingUpdateID() throws {
        try withTemporaryDirectory { temporary in
            let root = temporary.resolvingSymlinksInPath()
            let project = try EditorWebProject()
            let manifest = """
            {"title":"Edited title","type":"web","file":"index.html","description":"New description",
             "contentrating":"mature","tags":["Night, Sky","Nature"],"workshopid":"123456","publishedfileid":"456"}
            """
            let source = EditorWorkshop.Source.web(project, [EditorWebProject.manifest: manifest])
            let entry = try EditorWorkshop.metadata(for: source)
            XCTAssertEqual(entry.title, "Edited title")
            XCTAssertEqual(entry.description, "New description")
            XCTAssertEqual(entry.tags, "Night, Sky, Nature")
            XCTAssertEqual(entry.rating, "Mature")
            XCTAssertTrue(entry.updateID.isEmpty)
            let image = try EditorSceneCopy(title: "Preview", width: 640, height: 360, background: 0)
            let cover = try Data(contentsOf: XCTUnwrap(image.source.previewURL))
            let folder = try entry.prepare(source, image: cover, into: root)
            let item = try ProjectParser().parse(directoryURL: folder.appendingPathComponent("content"))
            XCTAssertEqual(item.title, entry.title)
            XCTAssertEqual(item.contentRating, .mature)
            XCTAssertEqual(item.tags, ["Night, Sky", "Nature"])
            XCTAssertNil(item.workshopID)
            XCTAssertFalse(try project.read(EditorWebProject.manifest).contains("Edited title"))
        }
    }

    func testWebSubmissionMustStayOutsideWatchedSource() throws {
        try withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let page = root.appendingPathComponent("index.html")
            try writeUTF8("<title>Local</title>", to: page)
            let source = EditorWorkshop.Source.web(try EditorWebProject(source: page), [:])
            let entry = try EditorWorkshop.metadata(for: source)
            let preview = try EditorSceneCopy(title: "Preview", width: 640, height: 360, background: 0)
            let cover = try Data(contentsOf: XCTUnwrap(preview.source.previewURL))
            XCTAssertThrowsError(try entry.prepare(source, image: cover, into: root)) { error in
                XCTAssertTrue(error.localizedDescription.contains("outside the Web project"))
            }
        }
    }

    func testSceneMetadataUsesEditedTitleAndOriginalRating() throws {
        try withTemporaryDirectory { temporary in
            let root = temporary.resolvingSymlinksInPath()
            let initial = try EditorSceneCopy(title: "Original", width: 640, height: 360, background: 0)
            let saved = try initial.publish(initial.scene.layers, title: "Original", into: root)
            let file = saved.directoryURL.appendingPathComponent("project.json")
            var metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            metadata["contentrating"] = "Questionable"
            metadata["description"] = "Original description"
            metadata["tags"] = ["Nature", "Audio Responsive"]
            metadata["workshopid"] = "987654"
            try writeJSON(metadata, to: file)
            let copy = try EditorSceneCopy(ProjectParser().parse(directoryURL: saved.directoryURL))
            let source = EditorWorkshop.Source.scene(copy, copy.scene.layers, copy.scene.options)
            let entry = try EditorWorkshop.metadata(for: source, sceneTitle: "Edited copy")
            XCTAssertEqual(entry.title, "Edited copy")
            XCTAssertEqual(entry.rating, "Questionable")
            XCTAssertEqual(entry.tags, "Nature, Audio Responsive")
            XCTAssertEqual(entry.description, "Original description")
            XCTAssertTrue(entry.updateID.isEmpty)
        }
    }

    func testUnknownRatingRequiresSelectionAndMalformedBufferDoesNotReuseDefaults() throws {
        let project = try EditorWebProject()
        let manifest = #"{"title":"Web","contentrating":"Future Rating"}"#
        let entry = try EditorWorkshop.metadata(for: .web(project, [EditorWebProject.manifest: manifest]))
        XCTAssertEqual(entry.rating, "")
        XCTAssertThrowsError(try entry.vdf(folder: project.directory, preview: project.directory))
        XCTAssertThrowsError(try EditorWorkshop.metadata(for: .web(project, [EditorWebProject.manifest: "{"])))
    }
}
