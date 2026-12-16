import Foundation
import Testing
@testable import KEIRACore

struct PairingContractTests {
    private let token = "pairing-token-at-least-twenty-characters"

    @Test func parsesCanonicalDesktopInviteWithOneDecode() throws {
        let invite = try PairingInvite(
            parsing: "keira://pair?v=1&url=http%3A%2F%2Fkeira-studio.local%3A43196%2F&token=\(token)&name=Studio%20Mac"
        )

        #expect(invite.baseURL.absoluteString == "http://keira-studio.local:43196")
        #expect(invite.token == token)
        #expect(invite.displayName == "Studio Mac")
    }

    @Test func rejectsUnescapedNestedURLAndMalformedPercentEncoding() {
        #expect(throws: PairingContractError.self) {
            try PairingInvite(
                parsing: "keira://pair?v=1&url=http://192.168.1.2:43196&token=\(token)"
            )
        }
        #expect(throws: PairingContractError.self) {
            try PairingInvite(
                parsing: "keira://pair?v=1&url=http%3A%2F%2F192.168.1.2&token=bad%2"
            )
        }
    }

    @Test func rejectsDuplicateUnknownAndIncompleteFields() throws {
        let encodedURL = "http%3A%2F%2F192.168.1.2%3A43196"
        #expect(throws: PairingContractError.self) {
            try PairingInvite(parsing: "keira://pair?v=1&url=\(encodedURL)&token=\(token)&token=duplicate-token-at-least-twenty")
        }
        #expect(throws: PairingContractError.self) {
            try PairingInvite(parsing: "keira://pair?v=1&url=\(encodedURL)&token=\(token)&debug=true")
        }
        #expect(throws: PairingContractError.self) {
            try PairingInvite(parsing: "keira://pair?v=1&url=\(encodedURL)")
        }
    }

    @Test func rejectsWrongRouteVersionAndPublicHTTP() {
        #expect(throws: PairingContractError.self) {
            try PairingInvite(parsing: "keira://workshop?v=1&url=http%3A%2F%2F192.168.1.2&token=\(token)")
        }
        #expect(throws: PairingContractError.self) {
            try PairingInvite(parsing: "keira://pair?v=2&url=http%3A%2F%2F192.168.1.2&token=\(token)")
        }
        #expect(throws: CompanionClientError.self) {
            try PairingInvite(parsing: "keira://pair?v=1&url=http%3A%2F%2F203.0.113.7%3A43196&token=\(token)")
        }
    }

    @Test func acceptsTailscaleHTTPAddressAndHTTPSHostname() throws {
        #expect(throws: Never.self) {
            try PairingInvite(parsing: "keira://pair?v=1&url=http%3A%2F%2F100.100.20.30%3A43196&token=\(token)")
        }
        #expect(throws: Never.self) {
            try PairingInvite(parsing: "keira://pair?v=1&url=https%3A%2F%2Fstudio.example.ts.net&token=\(token)")
        }
    }

    @Test func validatesPublicBonjourMetadataAndRejectsSecrets() throws {
        let advertisement = try PairingAdvertisement(
            serviceName: "KEIRA on Studio",
            txt: ["v": "1", "appId": "431960", "name": "Studio Mac"]
        )
        #expect(advertisement.displayName == "Studio Mac")

        #expect(throws: PairingContractError.self) {
            try PairingAdvertisement(
                serviceName: "Unsafe",
                txt: ["v": "1", "appId": "431960", "token": token]
            )
        }
        #expect(throws: PairingContractError.self) {
            try PairingAdvertisement(
                serviceName: "Wrong app",
                txt: ["v": "1", "appId": "999"]
            )
        }
    }

    @Test func pairingFlowMakesDiscoveryPrefillOnlyAndTracksRetry() throws {
        var state = PairingFlowState(method: .nearby)
        let nearbyURL = try #require(URL(string: "http://192.168.1.5:43196"))
        state.beginResolving()
        #expect(state.phase == .resolving)

        state.prefill(address: nearbyURL, displayName: "Living Room Mac")
        #expect(state.method == .manual)
        #expect(state.address == nearbyURL.absoluteString)
        #expect(state.token.isEmpty)
        #expect(state.phase == .idle)

        state.beginVerification()
        state.fail("Could not verify")
        #expect(state.phase == .failed("Could not verify"))
        state.retry()
        #expect(state.phase == .idle)
    }

    @Test func scannedInviteMovesDirectlyToVerification() throws {
        let invite = try PairingInvite(
            parsing: "keira://pair?v=1&url=http%3A%2F%2F192.168.1.9%3A43196&token=\(token)&name=Office%20Mac"
        )
        var state = PairingFlowState()
        state.beginScanning()
        state.apply(invite, provenance: .inAppQRScanner)

        #expect(state.phase == .verifying)
        #expect(state.address == "http://192.168.1.9:43196")
        #expect(state.token == token)
        #expect(state.displayName == "Office Mac")
        #expect(state.inviteProvenance == .inAppQRScanner)
    }

    @Test func externalInvitePrefillsManualFlowWithoutBeginningVerification() throws {
        let invite = try PairingInvite(
            parsing: "keira://pair?v=1&url=http%3A%2F%2F192.168.1.9%3A43196&token=\(token)&name=Office%20Mac"
        )
        var state = PairingFlowState()

        state.apply(invite, provenance: .externalURL)

        #expect(state.method == .manual)
        #expect(state.phase == .idle)
        #expect(!state.phase.isBusy)
        #expect(state.inviteProvenance == .externalURL)
        #expect(state.address == "http://192.168.1.9:43196")
    }
}
