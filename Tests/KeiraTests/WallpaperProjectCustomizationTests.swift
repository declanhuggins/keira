import XCTest
@testable import Keira

final class WallpaperProjectCustomizationTests: XCTestCase {
    func testNoPropertiesAndSoleSchemeColorAreNotMeaningfulCustomization() {
        XCTAssertFalse(makeProject(properties: []).hasMeaningfulCustomization)
        XCTAssertFalse(
            makeProject(properties: [
                WallpaperProperty(
                    id: "schemecolor",
                    title: "ui_browse_properties_scheme_color",
                    kind: .color
                )
            ]).hasMeaningfulCustomization
        )
        XCTAssertFalse(
            makeProject(properties: [
                WallpaperProperty(id: "Scheme_Color", title: "Scheme Color", kind: .color)
            ]).hasMeaningfulCustomization
        )
    }

    func testAnyAuthoredControlBeyondSchemeColorIsMeaningfulCustomization() {
        let schemeColor = WallpaperProperty(
            id: "schemecolor",
            title: "ui_browse_properties_scheme_color",
            kind: .color
        )
        let speed = WallpaperProperty(id: "speed", title: "Animation Speed", kind: .slider)

        XCTAssertTrue(makeProject(properties: [schemeColor, speed]).hasMeaningfulCustomization)
        XCTAssertTrue(
            makeProject(properties: [
                WallpaperProperty(id: "backgroundcolor", title: "Background Color", kind: .color)
            ]).hasMeaningfulCustomization
        )
    }

    func testSchemeColorIsLiftedOutOfAuthoredWallpaperSettings() {
        let schemeColor = WallpaperProperty(
            id: "schemecolor",
            title: "Scheme Color",
            kind: .color
        )
        let speed = WallpaperProperty(id: "speed", title: "Speed", kind: .slider)

        XCTAssertEqual(
            WallpaperPropertyLayout.schemeColor(in: [speed, schemeColor]),
            schemeColor
        )
        XCTAssertEqual(
            WallpaperPropertyLayout.wallpaperSettings(in: [speed, schemeColor]),
            [speed]
        )
    }

    private func makeProject(properties: [WallpaperProperty]) -> WallpaperProject {
        WallpaperProject(
            id: "test",
            directoryURL: URL(fileURLWithPath: "/tmp/test", isDirectory: true),
            title: "Test",
            kind: .scene,
            properties: properties
        )
    }
}
