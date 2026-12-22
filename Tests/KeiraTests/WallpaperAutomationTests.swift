import Foundation
import XCTest
@testable import Keira

final class WallpaperAutomationTests: XCTestCase {
    func testSolarEditorAcceptsDecimalDegreesAndRejectsInvalidLocations() throws {
        let coordinates = try XCTUnwrap(SolarCoordinates(" 41,7 ", "-86.2"))
        XCTAssertEqual(coordinates.latitude, 41.7)
        XCTAssertEqual(coordinates.longitude, -86.2)
        XCTAssertNotNil(SolarCoordinates("-90", "180"))
        for (lat, lon) in [("", "1"), ("91", "0"), ("0", "-181"), ("nan", "1"), ("1", "inf")] {
            XCTAssertNil(SolarCoordinates(lat, lon))
        }
    }

    func testSolarTimeAtEquatorAndPoles() throws {
        let formatter = ISO8601DateFormatter()
        let noon = try XCTUnwrap(formatter.date(from: "2026-06-21T12:00:00Z"))
        XCTAssertEqual(SolarClock.isDay(noon, latitude: 0, longitude: 0), true)
        XCTAssertEqual(SolarClock.isDay(noon, latitude: 0, longitude: 179), false)
        XCTAssertEqual(SolarClock.isDay(noon, latitude: 90, longitude: 0), true)
        XCTAssertEqual(SolarClock.isDay(noon, latitude: -90, longitude: 0), false)
        XCTAssertNil(SolarClock.isDay(noon, latitude: 92, longitude: 0))
        XCTAssertNil(SolarClock.isDay(noon, latitude: 10, longitude: .nan))
    }

    func testSolarChangeWithoutLocationIsOff() throws {
        var rules = WallpaperAutomationRules()
        rules.selections[.sunrise] = "morning"
        XCTAssertNil(rules.solarTrigger(at: .now))
        rules.latitude = 41.7
        rules.longitude = -86.2
        let morning = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-15T13:30:00Z"))
        XCTAssertEqual(rules.solarTrigger(at: morning), .sunrise)
        XCTAssertEqual(rules.solarTrigger(at: morning.addingTimeInterval(-3600)), .sunset)
        let data = try JSONEncoder().encode(rules)
        XCTAssertEqual(try JSONDecoder().decode(WallpaperAutomationRules.self, from: data), rules)
    }
}
