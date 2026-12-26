import Foundation
import XCTest
@testable import Keira

final class ScreenSaverInstallerTests: XCTestCase {
    func testUsesCanonicalSpellingUnlessLegacyInstallationRequiresItsOwnPath() throws {
        try withTemporaryDirectory { home in
            let paths = KeiraFileSystemPaths(homeDirectory: home)
            let destination = paths.installedScreenSaverURL
            XCTAssertEqual(destination.lastPathComponent, "Keira.saver")
            try createDirectory(home.appendingPathComponent("Library/Screen Savers/KEIRA.saver"))
            let sameDirectory = FileManager.default.fileExists(atPath: destination.path)
            XCTAssertEqual(paths.installedScreenSaverURL.lastPathComponent, sameDirectory ? "Keira.saver" : "KEIRA.saver")
        }
    }

    func testInstallUpdateAndUnchangedPreserveCanonicalDestination() throws {
        try withTemporaryDirectory { root in
            let source = root.appendingPathComponent("Bundled/Keira.saver", isDirectory: true)
            let destination = root.appendingPathComponent(
                "Library/Screen Savers/Keira.saver",
                isDirectory: true
            )
            try createDirectory(source)
            let executable = source.appendingPathComponent("Contents/MacOS/KeiraScreenSaver")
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
                        "Contents/MacOS/KeiraScreenSaver"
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
