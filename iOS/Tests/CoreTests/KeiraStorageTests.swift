import Foundation
import Testing
@testable import KeiraCore

struct KeiraStorageTests {
    @Test func normalizesCaseWithoutLosingTheLibrary() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(KeiraStorage.supportDirectory(in: root).lastPathComponent == "Keira")

        let legacy = root.appending(path: "KEIRA")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let payload = Data("existing".utf8)
        try payload.write(to: legacy.appending(path: "library"))

        let current = KeiraStorage.supportDirectory(in: root)
        #expect(current.lastPathComponent == "Keira")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["Keira"])
        #expect(try Data(contentsOf: current.appending(path: "library")) == payload)
        #expect(KeiraStorage.supportDirectory(in: root) == current)
    }

    @Test func keepsDistinctDirectoriesAndFallsBackIfBlocked() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        // Different names exercise the case-sensitive path even on a standard Mac.
        let legacy = root.appending(path: "Previous")
        let current = root.appending(path: "Keira")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let marker = legacy.appending(path: "library")
        try Data("existing".utf8).write(to: marker)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
        #expect(KeiraStorage.directory(current, migrating: legacy) == current)
        #expect(try FileManager.default.contentsOfDirectory(atPath: current.path).isEmpty)

        try FileManager.default.removeItem(at: current)
        try Data("occupied".utf8).write(to: current)
        #expect(KeiraStorage.directory(current, migrating: legacy) == legacy)
        #expect(try Data(contentsOf: current) == Data("occupied".utf8))
        #expect(try Data(contentsOf: marker) == Data("existing".utf8))
    }

    @Test func neverMigratesOrFollowsALink() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "Original")
        let link = root.appending(path: "Link")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let current = root.appending(path: "Keira")
        #expect(KeiraStorage.directory(current, migrating: link) == current)
        #expect(!FileManager.default.fileExists(atPath: current.path))
        #expect(KeiraStorage.directory(link, migrating: folder) == folder)
        #expect(try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
    }
}
