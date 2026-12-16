import Testing
@testable import KEIRACore

struct CredentialStoreTests {
    @Test func validatesCredentialShapes() throws {
        #expect(try CredentialStore.validatePairingToken("pairing-token-1234567890") == "pairing-token-1234567890")
        #expect(try CredentialStore.validateSteamAPIKey("0123456789abcdef0123456789ABCDEF").count == 32)
        #expect(throws: CredentialStoreError.self) {
            try CredentialStore.validateSteamAPIKey("short")
        }
        #expect(throws: CredentialStoreError.self) {
            try CredentialStore.validatePairingToken("token with whitespace and enough length")
        }
        #expect(throws: CredentialStoreError.self) {
            try CredentialStore.validatePairingToken(String(repeating: "a", count: 257))
        }
    }
}
