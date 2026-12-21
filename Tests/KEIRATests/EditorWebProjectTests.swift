import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import KEIRA

@MainActor
final class EditorWebProjectTests: XCTestCase {
    func testHTMLFolderIsCopiedAndChangesSurviveExportAndReopen() throws {
        try withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let source = root.appendingPathComponent("source")
            let page = source.appendingPathComponent("sky.html")
            try writeUTF8("<script src='lib/a.js'></script>", to: page)
            try writeUTF8("const title = 'sky'", to: source.appendingPathComponent("lib/a.js"))
            try writeUTF8("", to: source.appendingPathComponent("lib/blank.css"))
            try writeUTF8("asset", to: source.appendingPathComponent("art.jpg"))
            for name in [".env", ".git/password", "node_modules/foo/index.js", "thumbs.db", "skip.lnk"] {
                try writeUTF8("omit", to: source.appendingPathComponent(name))
            }
            guard case .web(let copy) = try EditorStart.web(page).prepare() else { return XCTFail() }
            XCTAssertEqual(Set(copy.files), ["project.json", "sky.html", "lib/a.js", "lib/blank.css", "art.jpg"])
            XCTAssertEqual(try copy.read("lib/blank.css"), "")
            XCTAssertFalse(copy.sources.contains("art.jpg"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent("project.json").path))
            let changes = ["lib/a.js": "const title = 'sun'"]
            let preview = try copy.preview(changes)
            XCTAssertTrue(preview.project.canApply)
            XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("lib/a.js"), encoding: .utf8), "const title = 'sky'")
            try FileManager.default.removeItem(at: source)
            let output = try copy.export(changes, into: root)
            let other = try copy.export([:], into: root)
            XCTAssertNotEqual(output, other)
            let item = try ProjectParser().parse(directoryURL: output)
            XCTAssertTrue(item.supportsEditorCopy)
            guard case .web(let next) = try EditorWallpaperImport.load(item) else { return XCTFail() }
            XCTAssertEqual(try next.read("lib/a.js"), changes["lib/a.js"])
            XCTAssertEqual(try copy.read("lib/a.js"), "const title = 'sky'")
            XCTAssertEqual(try String(contentsOf: output.appendingPathComponent("art.jpg"), encoding: .utf8), "asset")
        }
    }

    func testWebSourceRejectsLinksAndUntrustedEntriesAndDoesNotLeakStaging() throws {
        try withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let page = root.appendingPathComponent("site/example.html")
            try writeUTF8("<html></html>", to: page)
            let link = page.deletingLastPathComponent().appendingPathComponent("external")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
            XCTAssertThrowsError(try EditorWebProject(source: page))
            try FileManager.default.removeItem(at: link)
            try FileManager.default.linkItem(at: page, to: link)
            XCTAssertThrowsError(try EditorWebProject(source: page))
            try FileManager.default.removeItem(at: link)
            let copy = try EditorWebProject(source: page)
            XCTAssertThrowsError(try copy.read("../secret"))
            XCTAssertThrowsError(try copy.preview(["../secret": "no"]))
            XCTAssertThrowsError(try copy.preview(["example.html": String(repeating: "x", count: EditorWebProject.fileLimit + 1)]))
            for manifest in [#"{"type":"application","file":"example.html"}"#,
                             #"{"type":"web","file":"../example.html"}"#,
                             #"{"type":"web","file":"https://example.org/index.html"}"#,
                             #"{"type":"web","file":"project.json"}"#,
                             #"{"type":"web","file":"missing.html"}"#, "{"] {
                XCTAssertThrowsError(try copy.export(["project.json": manifest], into: root))
            }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["site"])
        }
    }

    func testPropertyTemplatesPreserveImportedMetadataAndRemoveWorkshopIdentity() throws {
        try withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let dir = root.appendingPathComponent("12345")
            let url = dir.appendingPathComponent("project.json")
            try writeJSON(["type": "web", "file": "html/index.html", "workshopid": "12345",
                           "title": "Cycle", "contentrating": "Mature", "custom": 42], to: url)
            try writeUTF8("<html></html>", to: dir.appendingPathComponent("html/index.html"))
            guard case .web(let copy) = try EditorWallpaperImport.load(nil, manifest: url) else { return XCTFail() }
            var manifest = try copy.read("project.json")
            for type in EditorWebPropertyTemplate.allCases {
                manifest = try type.inserting(key: type.rawValue, label: type.label, in: manifest)
            }
            for key in ["bool", "invalid key", "__proto__", "audioprocessing", "5"] {
                XCTAssertThrowsError(try EditorWebPropertyTemplate.bool.inserting(key: key, label: "", in: manifest))
            }
            let folder = try copy.export(["project.json": manifest], into: root)
            let exported = try ProjectParser().parse(directoryURL: folder)
            XCTAssertNil(exported.workshopID)
            XCTAssertEqual(exported.contentRating.title, "Mature")
            XCTAssertEqual(exported.properties.map(\.id), EditorWebPropertyTemplate.allCases.map(\.rawValue))
            let result = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: folder.appendingPathComponent("project.json")))
            XCTAssertEqual(result["custom"], .number(42))
            XCTAssertEqual(try ProjectParser().parse(directoryURL: dir).workshopID, "12345")
        }
    }

    func testInlineScriptErrorIsReportedAndInvalidManifestKeepsPreviousPreview() async throws {
        let session = EditorSession()
        defer { session.closed() }
        try session.openProject(EditorStart.web(nil).prepare())
        let state = try XCTUnwrap(session.web)
        XCTAssertTrue(state.edit("<script>throw new Error('Bad animation')</script>", in: state.selected))
        state.run()
        let until = ContinuousClock.now.advanced(by: .seconds(6))
        while state.diagnostic.isEmpty, ContinuousClock.now < until { await Task.yield() }
        // WebKit can redact file-origin script errors even in the main frame.
        XCTAssertTrue(state.diagnostic.contains("Bad animation") || state.diagnostic.contains("Script error."), state.diagnostic)
        XCTAssertTrue(state.edit("<script>console.error('Invalid palette')</script>", in: state.selected))
        state.run()
        let nextDeadline = ContinuousClock.now.advanced(by: .seconds(6))
        while state.diagnostic.isEmpty, ContinuousClock.now < nextDeadline { await Task.yield() }
        XCTAssertEqual(state.diagnostic, "Invalid palette")
        let current = try XCTUnwrap(state.preview)
        state.select("project.json")
        XCTAssertTrue(state.edit("{", in: state.selected))
        state.run()
        while state.running, ContinuousClock.now < nextDeadline { await Task.yield() }
        XCTAssertFalse(state.diagnostic.isEmpty)
        XCTAssertTrue(state.preview === current)
        XCTAssertTrue(state.stale)
    }

    func testEditorDoesNotRunCodeUntilRequestedAndDeliversTemporaryChanges() async throws {
        let session = EditorSession()
        defer { session.closed() }
        session.propertyPreview["old"] = .bool(true)
        XCTAssertTrue(try session.openProject(EditorStart.web(nil).prepare()))
        XCTAssertTrue(session.propertyPreview.isEmpty)
        let state = try XCTUnwrap(session.web)
        XCTAssertNil(state.renderer)
        state.mode = .code
        state.select("style.css")
        let initial = state.text
        XCTAssertTrue(state.edit(initial + "\nh1 { opacity: .75; }", in: state.selected))
        XCTAssertTrue(session.dirty)
        state.select("index.html")
        XCTAssertFalse(state.edit("stale delegate", in: "style.css"))
        state.run()
        XCTAssertEqual(state.mode, .split)
        for _ in 0..<200 where state.running { try await Task.sleep(for: .milliseconds(20)) }
        let renderer = try XCTUnwrap(state.renderer, state.diagnostic)
        let view = renderer.webViewForTesting
        for _ in 0..<200 where view.url == nil || view.isLoading {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(state.controls.count, 3)
        state.tests = ["caption": .string("Preview")]
        let caption = try await view.evaluateJavaScript("document.querySelector('h1').textContent") as? String
        XCTAssertEqual(caption, "Preview")
        let opacity = try await view.evaluateJavaScript("getComputedStyle(document.querySelector('h1')).opacity") as? String
        XCTAssertEqual(opacity, "0.75")
        state.tests = [:]
        let reset = try await view.evaluateJavaScript("document.querySelector('h1').textContent") as? String
        XCTAssertEqual(reset, "Afterglow")
        state.togglePause()
        XCTAssertTrue(state.paused)
        state.select("style.css")
        XCTAssertTrue(state.edit(initial, in: "style.css"))
        XCTAssertTrue(state.stale)
        XCTAssertFalse(session.dirty)
        let directory = try XCTUnwrap(state.preview?.project.directoryURL)
        session.newDocument()
        XCTAssertNil(state.renderer)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }
}
