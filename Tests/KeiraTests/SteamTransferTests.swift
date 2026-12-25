import CryptoKit
import Foundation
import XCTest
@testable import Keira

final class SteamTransferTests: XCTestCase {
    private typealias P = SteamMessage

    func testSignInDisplaysOnlySteamGuardChallenges() throws {
        let challenge = "https://s.team/q/1/12345678901234567890"
        XCTAssertTrue(SteamConnection.isChallenge(challenge))
        let image = try XCTUnwrap(WorkshopDownloadSheet.qrCode(challenge))
        XCTAssertGreaterThan(image.width, 20)
        XCTAssertEqual(image.width, image.height)
        for url in ["http://s.team/q/1/1", "https://s.team.example/q/1/1",
                    "https://s.team/q/1/1?redirect=example", "https://s.team/q/1/"] {
            XCTAssertFalse(SteamConnection.isChallenge(url))
        }
        let network = SteamTransfer.network()
        defer { network.invalidateAndCancel() }
        XCTAssertNil(network.configuration.urlCredentialStorage)
        XCTAssertNil(network.configuration.httpCookieStorage)
        XCTAssertNil(network.configuration.urlCache)
    }

    func testOnlySteamDirectoryEndpointsAndValidProtobufs() throws {
        XCTAssertEqual(SteamConnection.endpoint("cmp1-ord1.steamserver.net:443")?.scheme, "wss")
        for address in ["example.net:443", "a.steamserver.net:443@example.org", "a.steamserver.net:80",
                        "evil.com/b.steamserver.net:443", "a.steamserver.net.evil.com:443"] {
            XCTAssertNil(SteamConnection.endpoint(address))
        }
        let message = try P(P.id(11, .max) + P.uint(1, .max) + P.string(2, "one") + P.string(2, "two"))
        XCTAssertEqual(message.number(11), .max)
        XCTAssertEqual(message.number(1), .max)
        XCTAssertThrowsError(try message.text(2))
        for bytes: [UInt8] in [[0], [9, 1], [10, 10, 1], [8, 128], [8] + Array(repeating: 255, count: 10)] {
            XCTAssertThrowsError(try P(Data(bytes)))
        }
    }

    private func plan(paths: [String], flags: UInt64 = 0, offset: UInt64 = 0, depot: SteamDepot = .workshop,
                      limit: Int64 = 32, id: UInt64 = 1) throws -> SteamManifest {
        func section(_ magic: UInt32, _ contents: Data) -> Data {
            P.fixed(magic) + P.fixed(UInt32(contents.count)) + contents
        }
        let hash = Data(Insecure.SHA1.hash(data: Data([1])))
        let chunk = P.data(1, hash) + P.uint(3, offset) + P.uint(4, 1) + P.uint(5, 32)
        var payload = Data()
        for path in paths {
            let entry = P.string(1, path) + P.uint(2, 1) + P.uint(3, flags)
            payload += P.data(1, entry + P.data(5, hash) + P.data(6, chunk))
        }
        let meta = P.uint(1, depot.rawValue) + P.uint(2, 1)
        let bytes = section(0x71f617d0, payload) + section(0x1f4812be, meta)
            + section(0x1b81b817, Data()) + P.fixed(UInt32(0x32c415ab))
        return try SteamManifest(bytes, depot: depot, id: id, key: Data(), limit: limit)
    }

    func testManifestRejectsUnsafeOrMismatchedFilesBeforeWriting() throws {
        for path in ["../escape", #"a\..\b"#, "a//b", "/tmp/file", "a/./b", "a:b", "a\0b"] {
            XCTAssertThrowsError(try plan(paths: [path]), path)
        }
        XCTAssertThrowsError(try plan(paths: ["A", "a"]))
        XCTAssertThrowsError(try plan(paths: ["link"], flags: 512))
        XCTAssertThrowsError(try plan(paths: ["item"], offset: 1))
        XCTAssertThrowsError(try plan(paths: ["item"], id: 2))
        XCTAssertThrowsError(try plan(paths: ["a", "b"], limit: 1))
        let assets = try plan(paths: [#"assets\shaders\test"#, "assets/datasets/model", "editor.exe"],
                              depot: .assets, limit: 1)
        XCTAssertEqual(assets.files.map(\.path), ["assets/shaders/test"])
    }

    @MainActor func testThreeChunkFormatsAndEncryptedNames() async throws {
        // Synthetic SteamPipe fixture. A line-wrapped filename, then out-of-order
        // chunks of the same text encoded as VZip, VZstd and ZIP, with key 00…1f.
        let key = Data(0..<32)
        let manifest = try XCTUnwrap(Data(base64Encoded:
            "0Bf2cboAAAAKtwEKLVdtNEVWd2o3Y1pid0xsVTlBc09ta2xyem1qVlhvRnVuNk9SZUtmelVMcUk9ChCoBCoUioAJpisjfnMgWMYLVPBM28Nk9psyJAoUttUPEbt/ujzcttikoIfxvdxayXUV0ETI4hjwAiC4ASigATIiChS21Q8Ru3+6PNy22KSgh/G93FrJdRXQRMjiGAAguAEoUDIjChS21Q8Ru3+6PNy22KSgh/G93FrJdRXQRMjiGLgBILgBKGC+EkgfCAAAAAjYrhoQeyABF7iBGw0AAAAKC3BsYWNlaG9sZGVyqxXEMg=="))
        let parts = [
            "Wm4EVwj7cZbwLlU9AsOmkuSOJ94iql7t9goRoMHMKqadaAfZ0LI3wIDnaOeeFo5oFuUGpwfPiAvfYL6eyOBLjIyW1XodwGtxo891cVTXkB4=",
            "Wm4EVwj7cZbwLlU9AsOmktrJDup4oK6V8CwyAJ1Zj4iqlRoqMdgAC9IxcA1H29ypHTRRNMW+Eb3eEE+aKTHNuyjwGYCwKfbZvoMvFOyztVpK6SPXs7aaf/tFnz+OgBMe",
            "Wm4EVwj7cZbwLlU9AsOmkglxmusuOz5lWuQckIv2hbf8HnKP3Y/abyJMVuW+5yZq/v/ZFrJ0dylUjU6iuh/KxQKHqpAnk2XrY+wHPkF4sWhoS3niWzzWyBitX7w1gPN7O0r7MIh7ro2eKnl8P2XPJ5YKR5o9zDgFVl/AFFnhTOkYbQSq4ZnVVD9BVPu20bGUJM1RZTlA/lBhMOqXdUFWzA=="
        ].compactMap { Data(base64Encoded: $0) }
        let plan = try SteamManifest(manifest, depot: .workshop, id: 123, key: key, limit: 1024)
        XCTAssertThrowsError(try SteamManifest(manifest, depot: .assets, id: 123, key: key, limit: 1024))
        XCTAssertEqual(plan.files.map(\.path), ["files/name.txt"])
        let chunks = try XCTUnwrap(plan.files.first).chunks
        XCTAssertEqual(chunks.map(\.offset), [0, 184, 368])
        for (chunk, payload) in zip(chunks, parts) {
            var corrupt = payload
            corrupt[30] ^= 1
            XCTAssertThrowsError(try chunk.decode(corrupt, key: key))
        }
        try await withTemporaryDirectory { root in
            let output = root.resolvingSymlinksInPath()
            try await SteamTransfer.write(plan, into: output, report: { _ in }) { chunk in
                if chunk.offset == 0 { try await Task.sleep(for: .milliseconds(20)) }
                let payload = try XCTUnwrap(parts.first { $0.count == chunk.compressed })
                return try chunk.decode(payload, key: key)
            }
            XCTAssertEqual(try String(contentsOf: output.appendingPathComponent("files/name.txt"), encoding: .utf8),
                           String(repeating: "Keira Workshop fixture\n", count: 24))
        }
    }

    @MainActor func testOrderedWriterChecksWholeFileAndRefusesLinks() async throws {
        let manifest = try plan(paths: ["sub/file"])
        try await withTemporaryDirectory { root in
            let directory = root.resolvingSymlinksInPath()
            try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("sub"), withDestinationURL: directory)
            do {
                try await SteamTransfer.write(manifest, into: directory, report: { _ in }) { _ in Data([1]) }
                XCTFail("Wrote through a symlink")
            } catch { XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("file").path)) }
            try FileManager.default.removeItem(at: directory.appendingPathComponent("sub"))
            do {
                try await SteamTransfer.write(manifest, into: directory, report: { _ in }) { _ in Data([2]) }
                XCTFail("Accepted mismatched file digest")
            } catch { XCTAssertEqual(error as? WorkshopDownloadError, .invalid) }
        }
    }
}
