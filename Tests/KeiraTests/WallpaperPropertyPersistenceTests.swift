import Foundation
import XCTest
@testable import Keira

final class WallpaperPropertyPersistenceTests: XCTestCase {
    func testMissingFileLoadsAsEmptyAndRoundTripsValues() throws {
        try withTemporaryDirectory { root in
            let persistence = WallpaperPropertyPersistence(
                fileURL: root.appendingPathComponent("nested/properties.json")
            )
            XCTAssertEqual(try persistence.load(), [:])

            let values: [String: [String: JSONValue]] = [
                "project": [
                    "enabled": .bool(true),
                    "amount": .number(0.75),
                    "mode": .string("dynamic"),
                    "name": .string("Zoë Finch"),
                    "caption": .string(""),
                ],
            ]
            try persistence.save(values)
            XCTAssertEqual(try persistence.load(), values)
        }
    }

    func testUnsupportedSchemaFailsClosed() throws {
        try withTemporaryDirectory { root in
            let fileURL = root.appendingPathComponent("properties.json")
            try writeUTF8(
                #"{"schemaVersion":99,"values":{"project":{"enabled":true}}}"#,
                to: fileURL
            )
            XCTAssertEqual(
                try WallpaperPropertyPersistence(fileURL: fileURL).load(),
                [:]
            )
        }
    }

    func testLoadsLegacyFallbackButSavesOnlyToCanonicalPath() throws {
        try withTemporaryDirectory { root in
            let canonicalURL = root.appendingPathComponent("current/Keira/properties.json")
            let legacyURL = root.appendingPathComponent("KEIRA/properties.json")
            try writeUTF8(
                #"{"schemaVersion":1,"values":{"project":{"enabled":true}}}"#,
                to: legacyURL
            )
            let persistence = WallpaperPropertyPersistence(
                fileURL: canonicalURL,
                fallbackFileURL: legacyURL
            )

            XCTAssertEqual(try persistence.load()["project"]?["enabled"], .bool(true))
            try persistence.save(["project": ["enabled": .bool(false)]])
            XCTAssertTrue(FileManager.default.fileExists(atPath: canonicalURL.path))
            XCTAssertEqual(try persistence.load()["project"]?["enabled"], .bool(false))
        }
    }
}
