import CryptoKit
import Darwin
import Foundation
import Security

/// The distribution carries an inert, independently notarized archive. Only the
/// stable copy in Application Support should ever appear in Wallpaper Settings.
struct NativeWallpaperProviderInstaller {
    private typealias Publisher = NativeWallpaperExtensionPublisher

    let archive: URL
    let digest: String
    let build: Int

    static var bundled: Self? {
        let bundle = Bundle.main
        guard let digest = bundle.object(forInfoDictionaryKey: "KeiraWallpaperProviderSHA256") as? String,
              let version = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let build = Int(version), build > 0,
              let resources = bundle.resourceURL else { return nil }
        return Self(archive: resources.appendingPathComponent("KeiraWallpaperProvider.zip"),
                    digest: digest, build: build)
    }

    /// Never overwrite a foreign bundle or replace an in-use extension. After
    /// an update the new archive stays in Keira until the next idle launch.
    @discardableResult
    func installIfNeeded(at destination: URL, isRunning: () -> Bool,
                         validate: (URL) throws -> Int = verifiedBuild) async throws -> Bool {
        let manager = FileManager.default
        let parent = destination.deletingLastPathComponent()
        let installed = manager.fileExists(atPath: destination.path)
        if installed {
            guard try validate(destination) < build, !isRunning() else { return false }
        }

        let bytes = try Data(contentsOf: archive)
        guard SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digest else {
            throw Publisher.PublisherError.unavailable
        }
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".keira-provider-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }

        // Extract exactly the bytes checked against the signed app's Info.plist.
        let copy = staging.appendingPathComponent("payload.zip")
        try bytes.write(to: copy, options: .withoutOverwriting)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", copy.path, staging.path]
        guard try await Publisher.runChildProcess(process, timeout: .seconds(15)) == 0 else {
            throw Publisher.PublisherError.unavailable
        }
        let candidate = staging.appendingPathComponent("KeiraWallpaperProvider.app", isDirectory: true)
        guard try validate(candidate) == build else { throw Publisher.PublisherError.unavailable }
        try Task.checkCancellation()
        // An install can race another publication while ditto runs.
        if manager.fileExists(atPath: destination.path) {
            guard try validate(destination) < build, installed, !isRunning() else { return false }
        }
        let mode = installed ? RENAME_SWAP : RENAME_EXCL
        guard renamex_np(candidate.path, destination.path, UInt32(mode)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return true
    }

    static func verifiedBuild(at provider: URL) throws -> Int {
        guard try provider.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              Publisher.embeddedExtensionHasExpectedIdentity(in: provider),
              let plist = try PropertyListSerialization.propertyList(
                  from: Data(contentsOf: provider.appendingPathComponent("Contents/Info.plist")), format: nil
              ) as? [String: Any],
              let value = plist["CFBundleVersion"] as? String, let build = Int(value), build > 0 else {
            throw Publisher.PublisherError.unavailable
        }
        var runningCode: SecCode?
        var host: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &runningCode) == errSecSuccess, let runningCode,
              SecCodeCopyStaticCode(runningCode, [], &host) == errSecSuccess, let host,
              SecCodeCopySigningInformation(host, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              team.wholeMatch(of: /[A-Z0-9]{10}/) != nil else { throw Publisher.PublisherError.unavailable }
        for (url, identifier) in [(provider, Publisher.providerHostBundleIdentifier),
                                  (Publisher.extensionURL(in: provider), Publisher.extensionBundleIdentifier)] {
            var code: SecStaticCode?
            var requirement: SecRequirement?
            let rule = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
            guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
                  SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
                  SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess
            else { throw Publisher.PublisherError.unavailable }
        }
        return build
    }
}
