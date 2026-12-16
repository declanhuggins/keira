import XCTest
import KEIRA

final class VDFParserTests: XCTestCase {
    func testParsesModernAndLegacyLibraryEntries() throws {
        let source = #"""
        // Steam's current libraryfolders.vdf shape
        "libraryfolders"
        {
            "0"
            {
                "path" "/Users/test/Library/Application Support/Steam"
                "label" "Main \"Disk\""
                "apps" { "431960" "12345" }
            }
            /* Older Steam clients used a string value directly. */
            "1" "D:\\SteamLibrary"
        }
        """#

        let document = try VDFParser().parse(source)
        let libraries = try XCTUnwrap(document["libraryfolders"])
        let main = try XCTUnwrap(libraries["0"])

        XCTAssertEqual(main["path"]?.stringValue, "/Users/test/Library/Application Support/Steam")
        XCTAssertEqual(main["label"]?.stringValue, "Main \"Disk\"")
        XCTAssertEqual(main["apps"]?["431960"]?.stringValue, "12345")
        XCTAssertEqual(libraries["1"]?.stringValue, "D:\\SteamLibrary")
    }

    func testParsesBareTokensAndOptionalOuterBraces() throws {
        let document = try VDFParser().parse("{ root { key value } }")
        XCTAssertEqual(document["root"]?["key"]?.stringValue, "value")
    }

    func testRejectsUnclosedObject() {
        XCTAssertThrowsError(try VDFParser().parse(#""libraryfolders" { "0" "path""#)) { error in
            XCTAssertEqual(
                error as? VDFParserError,
                .unexpectedEndOfInput(expected: "}")
            )
        }
    }
}
