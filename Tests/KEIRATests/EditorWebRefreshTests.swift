import WebKit
import XCTest
@testable import KEIRA

@MainActor
final class EditorWebRefreshTests: XCTestCase {
    private func run(_ state: EditorWebSession) async throws -> WKWebView {
        state.run()
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while state.running, ContinuousClock.now < deadline { await Task.yield() }
        let view = try XCTUnwrap(state.renderer?.webViewForTesting, state.diagnostic)
        while view.url == nil || view.isLoading, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertNotNil(view.url)
        return view
    }

    func testInspectionIsOptInAndEndsOnReplacementStopAndClose() async throws {
        let editor = EditorSession()
        defer { editor.closed() }
        try editor.openProject(EditorStart.web(nil).prepare())
        let state = try XCTUnwrap(editor.web)
        state.setInspection(true)
        XCTAssertFalse(state.inspecting)
        let first = try await run(state)
        XCTAssertFalse(first.isInspectable)
        state.setInspection(true)
        XCTAssertTrue(first.isInspectable)
        let second = try await run(state)
        XCTAssertFalse(first.isInspectable)
        XCTAssertFalse(second.isInspectable)
        state.setInspection(true)
        XCTAssertTrue(second.isInspectable)
        state.stop()
        XCTAssertFalse(second.isInspectable)
        let third = try await run(state)
        state.setInspection(true)
        XCTAssertTrue(third.isInspectable)
        editor.closed()
        XCTAssertFalse(third.isInspectable)
        XCTAssertFalse(state.inspecting)
    }

    func testReloadKeepsLocalEditsAndDoesNotExecuteNewCode() async throws {
        try await withTemporaryDirectory { temp in
            let source = temp.resolvingSymlinksInPath().appendingPathComponent("web")
            let page = source.appendingPathComponent("index.html")
            let style = source.appendingPathComponent("styles.css")
            try writeUTF8("<title>Original</title>", to: page)
            try writeUTF8("body {}", to: style)
            let editor = EditorSession()
            defer { editor.closed() }
            try editor.openProject(EditorStart.web(page).prepare())
            let state = try XCTUnwrap(editor.web)
            let oldView = try await run(state)
            state.setInspection(true)
            state.liveReload = true
            state.select("styles.css")
            XCTAssertTrue(state.edit("body { color: blue }", in: state.selected))
            let incoming = "<script>throw new Error('new source')</script>"
            try writeUTF8(incoming, to: page)
            try writeUTF8("let a = 1", to: source.appendingPathComponent("added.js"))
            await state.reloadFromDisk()
            XCTAssertNil(state.renderer)
            XCTAssertNil(state.preview)
            XCTAssertFalse(state.liveReload)
            XCTAssertFalse(state.inspecting)
            XCTAssertFalse(oldView.isInspectable)
            XCTAssertTrue(state.diagnostic.isEmpty)
            XCTAssertEqual(state.selected, "styles.css")
            XCTAssertEqual(state.text, "body { color: blue }")
            XCTAssertTrue(state.dirty)
            XCTAssertEqual(try state.project.read("index.html"), incoming)
            XCTAssertEqual(try state.project.read("added.js"), "let a = 1")
            XCTAssertEqual(try String(contentsOf: style, encoding: .utf8), "body {}")
        }
    }

    func testConflictsMissingFilesOrNewLinksKeepPreviousSnapshotAndEdits() async throws {
        try await withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let source = root.appendingPathComponent("web")
            let page = source.appendingPathComponent("index.html")
            let style = source.appendingPathComponent("styles.css")
            try writeUTF8("<title>Example</title>", to: page)
            try writeUTF8("original", to: style)
            let editor = EditorSession()
            defer { editor.closed() }
            try editor.openProject(EditorStart.web(page).prepare())
            let state = try XCTUnwrap(editor.web)
            let previous = state.project
            state.select("styles.css")
            XCTAssertTrue(state.edit("local", in: state.selected))
            try writeUTF8("external", to: style)
            await state.reloadFromDisk()
            XCTAssertTrue(state.project === previous)
            XCTAssertEqual(state.changes["styles.css"], "local")
            XCTAssertTrue(state.status.contains("styles.css"))
            try FileManager.default.removeItem(at: style)
            await state.reloadFromDisk()
            XCTAssertTrue(state.project === previous)
            try writeUTF8("original", to: style)
            try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("linked"), withDestinationURL: root)
            await state.reloadFromDisk()
            XCTAssertTrue(state.project === previous)
            XCTAssertEqual(state.text, "local")
            XCTAssertEqual(try state.project.read("styles.css"), "original")
        }
    }
}
