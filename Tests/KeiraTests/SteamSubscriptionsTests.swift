import Foundation
import XCTest
@testable import Keira

final class SteamSubscriptionsTests: XCTestCase {
    private typealias P = SteamMessage

    func testPublishedFileRequestsUseCorrectWireTypesAndApp() throws {
        let check = try SteamSubscriptionRequest(checking: ["42", "5000000000"])
        XCTAssertEqual(check.method, "PublishedFile.AreFilesInSubscriptionList")
        var expected = P.uint(1, 431960) + P.id(2, 42)
        expected += P.id(2, 5000000000) + P.uint(3, 1)
        XCTAssertEqual(check.body, expected)
        let subscribe = try SteamSubscriptionRequest(subscribe: true, id: "5000000000")
        let unsubscribe = try SteamSubscriptionRequest(subscribe: false, id: "5000000000")
        let common = P.uint(1, 5000000000) + P.uint(2, 1) + P.uint(3, 431960) + P.uint(4, 1)
        XCTAssertEqual(subscribe.method, "PublishedFile.Subscribe")
        XCTAssertEqual(subscribe.body, common + P.uint(5, 1))
        XCTAssertEqual(unsubscribe.method, "PublishedFile.Unsubscribe")
        XCTAssertEqual(unsubscribe.body, common)
        for id in ["0", "01", "+2", "1/2", String(UInt64.max), ""] {
            XCTAssertThrowsError(try SteamSubscriptionRequest(subscribe: true, id: id))
            XCTAssertThrowsError(try SteamSubscriptionRequest(checking: [id]))
        }
        XCTAssertThrowsError(try SteamSubscriptionRequest(checking: []))
        XCTAssertThrowsError(try SteamSubscriptionRequest(checking: ["42", "42"]))
        XCTAssertThrowsError(try SteamSubscriptionRequest(checking: (1...101).map(String.init)))
    }

    func testUnknownOrPartialMembershipIsNeverTreatedAsUnsubscribed() throws {
        let yes = P.data(1, P.id(1, 10) + P.uint(2, 1))
        let no = P.data(1, P.id(1, 20) + P.uint(2, 0))
        let ids = ["20", "10"]
        XCTAssertEqual(try SteamSubscriptionRequest.subscribedIDs(in: P(yes + no), checking: ids), ["10"])
        for malformed in [yes, yes + yes, yes + no + no, yes + P.data(1, P.id(1, 30)),
                          yes + P.data(1, P.id(1, 20) + P.uint(2, 2))] {
            XCTAssertThrowsError(try SteamSubscriptionRequest.subscribedIDs(in: P(malformed), checking: ids))
        }
    }

    @MainActor func testStatusAndChangesReuseTheSameLoginAndCloseWithTheAccount() async throws {
        let session = WorkshopSteamSession(name: "test", id: UUID())
        var logins = 0
        let server = SubscriptionFixture()
        let client = SteamSubscriptions(account: .steam(session), connect: { account, _ in
            XCTAssertEqual(session, account)
            logins += 1
            return server
        })
        let before = try await client.subscribedIDs(["42", "42"])
        XCTAssertTrue(before.isEmpty)
        try await client.set(true, id: "42")
        let after = try await client.subscribedIDs(["42"])
        XCTAssertEqual(after, ["42"])
        try await client.set(false, id: "42")
        let removed = try await client.subscribedIDs(["42"])
        XCTAssertTrue(removed.isEmpty)
        XCTAssertEqual(logins, 1)
        client.close()
        do {
            try await client.set(true, id: "42")
            XCTFail("Closed client issued a mutation")
        } catch is CancellationError {}
        let writes = await server.writes
        XCTAssertEqual(writes, [true, false])
    }

    @MainActor func testAccountSwitchWhileOpeningCannotSendQueuedMutation() async throws {
        let server = SubscriptionFixture()
        var current: SteamSubscriptions?
        let client = SteamSubscriptions(account: .steam(.init(name: "previous", id: UUID())),
                                        connect: { _, _ in
            current?.close()
            return server
        })
        current = client
        defer { current = nil }
        do {
            try await client.set(false, id: "42")
            XCTFail("A pending change must stop at the account boundary")
        } catch is CancellationError {}
        let writes = await server.writes
        XCTAssertTrue(writes.isEmpty)
    }

    @MainActor func testBulkStatusUsesBatchesAndNeverChangesSubscriptions() async throws {
        let server = SubscriptionFixture()
        let client = SteamSubscriptions(account: .steam(.init(name: "test", id: UUID())),
                                        connect: { _, _ in server })
        defer { client.close() }
        let ids = (1...212).map(String.init)
        let result = try await client.subscribedIDs(ids + ids)
        XCTAssertTrue(result.isEmpty)
        let batches = await server.batches
        let writes = await server.writes
        XCTAssertEqual(batches, [100, 100, 12])
        XCTAssertTrue(writes.isEmpty)
    }

    @MainActor func testLoginFailureRequestsRenewalWithoutTryingAnotherAccount() async throws {
        var expired = false
        let client = SteamSubscriptions(account: .steam(.init(name: "test", id: UUID())),
                                        connect: { _, _ in throw WorkshopDownloadError.signIn },
                                        onExpired: { expired = true })
        defer { client.close() }
        do {
            _ = try await client.subscribedIDs(["42"])
            XCTFail("Missing session must fail")
        } catch WorkshopDownloadError.signIn {}
        XCTAssertTrue(expired)
    }
}

private actor SubscriptionFixture: SteamSubscriptionConnection {
    private(set) var writes: [Bool] = []
    private(set) var batches: [Int] = []
    nonisolated func close() {}
    func subscription(_ request: SteamSubscriptionRequest) throws -> SteamMessage {
        switch request.method {
        case "PublishedFile.AreFilesInSubscriptionList":
            var reader = SteamReader(request.body)
            _ = try reader.varint()
            _ = try reader.varint()
            var reply = Data()
            var count = 0
            while try reader.varint() == 17 { // field 2, fixed64
                let id = try reader.fixed(UInt64.self)
                let row = SteamMessage.id(1, id) + SteamMessage.uint(2, writes.last == true ? 1 : 0)
                reply += SteamMessage.data(1, row)
                count += 1
            }
            batches.append(count)
            return try SteamMessage(reply)
        case "PublishedFile.Subscribe": writes.append(true)
        case "PublishedFile.Unsubscribe": writes.append(false)
        default: throw SteamWorkshopAPIError.invalidRequest
        }
        return try SteamMessage(Data())
    }
}
