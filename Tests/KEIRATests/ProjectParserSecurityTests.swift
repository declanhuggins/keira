import Foundation
import XCTest
import KEIRA

final class ProjectParserSecurityTests: XCTestCase {
    func testRejectsParentTraversalWithWindowsSeparators() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("project", isDirectory: true)
            try writeJSON(
                ["title": "Unsafe", "type": "web", "file": "..\\outside.html"],
                to: projectDirectory.appendingPathComponent("project.json", isDirectory: false)
            )

            assertUnsafePath(
                try ProjectParser().parse(directoryURL: projectDirectory),
                field: "file",
                value: "..\\outside.html"
            )
        }
    }

    func testRejectsAbsolutePreviewPath() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("project", isDirectory: true)
            try writeJSON(
                ["title": "Unsafe", "type": "video", "preview": "/tmp/preview.jpg"],
                to: projectDirectory.appendingPathComponent("project.json", isDirectory: false)
            )

            assertUnsafePath(
                try ProjectParser().parse(directoryURL: projectDirectory),
                field: "preview",
                value: "/tmp/preview.jpg"
            )
        }
    }

    func testRejectsSymlinkThatResolvesOutsideProject() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("project", isDirectory: true)
            let outsideDirectory = temporaryDirectory.appendingPathComponent("outside", isDirectory: true)
            try createDirectory(projectDirectory)
            try writeUTF8(
                "outside",
                to: outsideDirectory.appendingPathComponent("index.html", isDirectory: false)
            )
            try FileManager.default.createSymbolicLink(
                at: projectDirectory.appendingPathComponent("linked", isDirectory: true),
                withDestinationURL: outsideDirectory
            )
            try writeJSON(
                ["title": "Unsafe", "type": "web", "file": "linked/index.html"],
                to: projectDirectory.appendingPathComponent("project.json", isDirectory: false)
            )

            assertUnsafePath(
                try ProjectParser().parse(directoryURL: projectDirectory),
                field: "file",
                value: "linked/index.html"
            )
        }
    }

    private func assertUnsafePath(
        _ expression: @autoclosure () throws -> WallpaperProject,
        field: String,
        value: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try expression(), file: file, line: line) { error in
            guard case ProjectParserError.unsafeProjectPath(
                field: let actualField,
                value: let actualValue
            ) = error else {
                return XCTFail("Expected unsafeProjectPath, got \(error)", file: file, line: line)
            }
            XCTAssertEqual(actualField, field, file: file, line: line)
            XCTAssertEqual(actualValue, value, file: file, line: line)
        }
    }
}
