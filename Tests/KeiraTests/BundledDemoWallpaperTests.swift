import Foundation
import XCTest
@testable import Keira

final class BundledDemoWallpaperTests: XCTestCase {
    func testBundledDemoIsAParseableWebProject() throws {
        let directory = try XCTUnwrap(BundledResources.demoWallpaperDirectory)
        let project = try ProjectParser().parse(directoryURL: directory)

        XCTAssertEqual(project.title, "Keira Aurora")
        XCTAssertEqual(project.contentRating, .everyone)
        XCTAssertEqual(project.kind, .web)
        XCTAssertEqual(project.entryURL?.lastPathComponent, "index.html")
    }
}
