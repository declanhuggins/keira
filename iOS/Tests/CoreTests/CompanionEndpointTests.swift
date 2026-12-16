import Foundation
import Testing
@testable import KEIRACore

struct CompanionEndpointTests {
    @Test func acceptsPrivateHTTPAndPublicHTTPS() throws {
        #expect(throws: Never.self) {
            try CompanionClient.validate(baseURL: #require(URL(string: "http://192.168.1.5:43196")))
        }
        #expect(throws: Never.self) {
            try CompanionClient.validate(baseURL: #require(URL(string: "http://keira-pc.local:43196")))
        }
        #expect(throws: Never.self) {
            try CompanionClient.validate(baseURL: #require(URL(string: "https://bridge.example.com")))
        }
        #expect(throws: Never.self) {
            try CompanionClient.validate(baseURL: #require(URL(string: "http://100.64.0.1:43196")))
        }
        #expect(throws: Never.self) {
            try CompanionClient.validate(baseURL: #require(URL(string: "http://100.127.255.254:43196")))
        }
        #expect(throws: Never.self) {
            try CompanionClient.validate(baseURL: #require(URL(string: "http://[fe80::1%25en0]:43196")))
        }
    }

    @Test func rejectsPublicPlainHTTPAndEmbeddedCredentials() throws {
        #expect(throws: CompanionClientError.self) {
            try CompanionClient.validate(baseURL: #require(URL(string: "http://203.0.113.8:43196")))
        }
        #expect(throws: CompanionClientError.self) {
            try CompanionClient.validate(baseURL: #require(URL(string: "http://user:pass@192.168.1.2")))
        }
        #expect(throws: CompanionClientError.self) {
            try CompanionClient.validate(baseURL: #require(URL(string: "http://100.128.0.1:43196")))
        }
    }
}
