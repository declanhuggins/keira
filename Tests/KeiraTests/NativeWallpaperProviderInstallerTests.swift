import CryptoKit
import Foundation
import XCTest
@testable import Keira

final class NativeWallpaperProviderInstallerTests: XCTestCase {
    private func fixture(in root: URL, build: Int) throws -> NativeWallpaperProviderInstaller {
        let source = root.appendingPathComponent("Build \(build)/KeiraWallpaperProvider.app", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try String(build).write(to: source.appendingPathComponent("version"), atomically: true, encoding: .utf8)
        // A plausible but unsigned bundle must still fail signature validation.
        let nested = NativeWallpaperExtensionPublisher.extensionURL(in: source)
        for (bundle, executable, identifier) in [
            (source, "KeiraWallpaperProvider", NativeWallpaperExtensionPublisher.providerHostBundleIdentifier),
            (nested, "KeiraWallpaperExtension", NativeWallpaperExtensionPublisher.extensionBundleIdentifier)
        ] {
            let contents = bundle.appendingPathComponent("Contents")
            let binary = contents.appendingPathComponent("MacOS/" + executable)
            try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": identifier, "CFBundleVersion": String(build), "CFBundleExecutable": executable]
            try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
            try Data("unsigned".utf8).write(to: binary)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        }
        let archive = root.appendingPathComponent("Archive \(build).zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", source.path, archive.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let digest = try SHA256.hash(data: Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()
        return NativeWallpaperProviderInstaller(archive: archive, digest: digest, build: build)
    }

    private static func version(at path: URL) throws -> Int {
        try XCTUnwrap(Int(String(contentsOf: path.appendingPathComponent("version"), encoding: .utf8)))
    }

    func testInstallDefersWhileActiveAndNeverDowngrades() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("Application Support/Keira/KeiraWallpaperProvider.app")
        let first = try fixture(in: root, build: 1)
        let second = try fixture(in: root, build: 2)
        let installed = try await first.installIfNeeded(at: destination, isRunning: { false }, validate: Self.version)
        XCTAssertTrue(installed)
        let active = try await second.installIfNeeded(at: destination, isRunning: { true }, validate: Self.version)
        XCTAssertFalse(active)
        XCTAssertEqual(try Self.version(at: destination), 1)

        var checks = 0
        let startedDuringExtraction = try await second.installIfNeeded(at: destination, isRunning: {
            checks += 1
            return checks > 1
        }, validate: Self.version)
        XCTAssertFalse(startedDuringExtraction)
        XCTAssertEqual(try Self.version(at: destination), 1)

        let updated = try await second.installIfNeeded(at: destination, isRunning: { false }, validate: Self.version)
        XCTAssertTrue(updated)
        for previous in [first, second] {
            let changed = try await previous.installIfNeeded(at: destination, isRunning: { false }, validate: Self.version)
            XCTAssertFalse(changed)
        }
        XCTAssertEqual(try Self.version(at: destination), 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path),
                       ["KeiraWallpaperProvider.app"])
    }

    func testRejectsUnsignedAndModifiedArchivesWithoutReplacingExistingProvider() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("KeiraWallpaperProvider.app")
        let installer = try fixture(in: root, build: 2)
        do {
            try await installer.installIfNeeded(at: destination, isRunning: { false })
            XCTFail("Accepted an unsigned fixture")
        } catch NativeWallpaperExtensionPublisher.PublisherError.unavailable {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))

        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try "1".write(to: destination.appendingPathComponent("version"), atomically: true, encoding: .utf8)
        try Data("modified".utf8).write(to: installer.archive)
        do {
            try await installer.installIfNeeded(at: destination, isRunning: { false }, validate: Self.version)
            XCTFail("Accepted a modified payload")
        } catch NativeWallpaperExtensionPublisher.PublisherError.unavailable {}
        XCTAssertEqual(try Self.version(at: destination), 1)
    }
}
