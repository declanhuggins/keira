import Foundation
import XCTest
@testable import KEIRA

final class WallpaperPresentationPersistenceTests: XCTestCase {
    func testMissingFileLoadsEmptyAndRoundTripsPerWallpaperValues() throws {
        try withTemporaryDirectory { root in
            let persistence = WallpaperPresentationPersistence(
                fileURL: root.appendingPathComponent("nested/presentation.json")
            )
            XCTAssertEqual(try persistence.load(), [:])

            let presentation = WallpaperPresentation(
                scaling: .fit,
                audioVolume: 0.42,
                playbackRate: 1.25,
                horizontalPosition: -0.2,
                verticalPosition: 0.35,
                zoom: 1.4,
                isFlippedHorizontally: true,
                imageFilter: .hybridThermal,
                imageFilterStrength: 0.63,
                tintHex: "#3366CC",
                tintStrength: 0.3,
                brightness: 0.2,
                contrast: 1.4,
                saturation: 0.75,
                hueShift: -45
            )
            try persistence.save(["project-a": presentation])

            XCTAssertEqual(try persistence.load(), ["project-a": presentation])
        }
    }

    func testLoadNormalizesUnsafeOrOutOfRangeValues() throws {
        try withTemporaryDirectory { root in
            let fileURL = root.appendingPathComponent("presentation.json")
            try writeUTF8(
                #"{"schemaVersion":1,"values":{"project":{"scaling":"fill","audioVolume":9,"playbackRate":0,"horizontalPosition":-8,"verticalPosition":7,"zoom":20,"isFlippedHorizontally":false,"tintHex":"not-a-color","imageFilterStrength":-1,"tintStrength":3,"brightness":-9,"contrast":4,"saturation":-2,"hueShift":900}}}"#,
                to: fileURL
            )

            let value = try XCTUnwrap(
                WallpaperPresentationPersistence(fileURL: fileURL).load()["project"]
            )
            XCTAssertEqual(value.audioVolume, 1)
            XCTAssertEqual(value.playbackRate, 0.25)
            XCTAssertEqual(value.horizontalPosition, -1)
            XCTAssertEqual(value.verticalPosition, 1)
            XCTAssertEqual(value.zoom, 4)
            XCTAssertEqual(value.tintHex, "#000000")
            XCTAssertEqual(value.tintStrength, 1)
            XCTAssertEqual(value.imageFilterStrength, 0)
            XCTAssertEqual(value.brightness, -1)
            XCTAssertEqual(value.contrast, 2)
            XCTAssertEqual(value.saturation, 0)
            XCTAssertEqual(value.hueShift, 180)
        }
    }

    func testLegacyDocumentWithoutImageFilterStillLoads() throws {
        try withTemporaryDirectory { root in
            let fileURL = root.appendingPathComponent("presentation.json")
            try writeUTF8(
                #"{"schemaVersion":1,"values":{"project":{"scaling":"free","zoom":1.5}}}"#,
                to: fileURL
            )
            let value = try XCTUnwrap(
                WallpaperPresentationPersistence(fileURL: fileURL).load()["project"]
            )
            XCTAssertEqual(value.imageFilter, .none)
            XCTAssertEqual(value.imageFilterStrength, 1)
            XCTAssertEqual(value.zoom, 1.5)
            XCTAssertEqual(value.brightness, 0)
            XCTAssertEqual(value.contrast, 1)
            XCTAssertEqual(value.saturation, 1)
            XCTAssertEqual(value.hueShift, 0)
        }
    }

    func testUnsupportedSchemaFailsClosed() throws {
        try withTemporaryDirectory { root in
            let fileURL = root.appendingPathComponent("presentation.json")
            try writeUTF8(#"{"schemaVersion":99,"values":{}}"#, to: fileURL)
            XCTAssertEqual(
                try WallpaperPresentationPersistence(fileURL: fileURL).load(),
                [:]
            )
        }
    }
}
