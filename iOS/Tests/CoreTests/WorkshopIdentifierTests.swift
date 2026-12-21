import Testing
@testable import KeiraCore

struct WorkshopIdentifierTests {
    @Test func parsesIDsAndCanonicalLinks() throws {
        #expect(try WorkshopIdentifier(parsing: " 1234567890 ").rawValue == "1234567890")
        #expect(try WorkshopIdentifier(
            parsing: "https://steamcommunity.com/sharedfiles/filedetails/?id=1234567890"
        ).rawValue == "1234567890")
        #expect(try WorkshopIdentifier(
            parsing: "steam://url/CommunityFilePage/1234567890"
        ).rawValue == "1234567890")
    }

    @Test func rejectsNonNumericAndZeroIDs() {
        #expect(throws: WorkshopIdentifierError.self) {
            try WorkshopIdentifier(parsing: "not-an-id")
        }
        #expect(throws: WorkshopIdentifierError.self) {
            try WorkshopIdentifier(parsing: "0")
        }
        #expect(throws: WorkshopIdentifierError.self) {
            try WorkshopIdentifier(parsing: "https://example.com/?id=1234")
        }
        #expect(WorkshopIdentifier(rawValue: "001234") == nil)
    }
}
