import Foundation
import XCTest
@testable import KEIRA

final class ScreenSaverInstallerTests: XCTestCase {
    func testInstallUpdateAndUnchangedPreserveCanonicalDestination() throws {
        try withTemporaryDirectory { root in
            let source = root.appendingPathComponent("Bundled/KEIRA.saver", isDirectory: true)
            let destination = root.appendingPathComponent(
                "Library/Screen Savers/KEIRA.saver",
                isDirectory: true
            )
            try createDirectory(source)
            let executable = source.appendingPathComponent("Contents/MacOS/KEIRAScreenSaver")
            try createDirectory(executable.deletingLastPathComponent())
            try writeUTF8("version-one", to: executable)

            let installer = ScreenSaverInstaller()
            XCTAssertEqual(
                try installer.install(sourceURL: source, destinationURL: destination),
                .installed
            )
            XCTAssertEqual(
                try installer.install(sourceURL: source, destinationURL: destination),
                .unchanged
            )

            try writeUTF8("version-two", to: executable)
            XCTAssertEqual(
                try installer.install(sourceURL: source, destinationURL: destination),
                .updated
            )
            XCTAssertEqual(
                try String(
                    contentsOf: destination.appendingPathComponent(
                        "Contents/MacOS/KEIRAScreenSaver"
                    ),
                    encoding: .utf8
                ),
                "version-two"
            )
        }
    }

    func testRejectsSymlinkedSourceBundle() throws {
        try withTemporaryDirectory { root in
            let realSource = root.appendingPathComponent("Real.saver", isDirectory: true)
            let linkedSource = root.appendingPathComponent("Linked.saver", isDirectory: true)
            try createDirectory(realSource)
            try FileManager.default.createSymbolicLink(at: linkedSource, withDestinationURL: realSource)

            XCTAssertThrowsError(
                try ScreenSaverInstaller().install(
                    sourceURL: linkedSource,
                    destinationURL: root.appendingPathComponent("Installed.saver")
                )
            )
        }
    }
}
