// SPDX-License-Identifier: MIT
import Foundation
import Darwin

/// Output directories are pinned across verification and publication. A new
/// frame is visible only after the complete file is closed and renamed.
struct ProviderDirectory {
    private final class Descriptor {
        let fd: Int32
        init(_ fd: Int32) { self.fd = fd }
        deinit { Darwin.close(fd) }
    }
    private let directory: Descriptor

    init(_ url: URL) throws {
        var path = url.path
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") { path = "/private" + path }
        guard url.isFileURL, path.hasPrefix("/"), !path.utf8.contains(0), !path.split(separator: "/").contains("..")
        else { throw ProviderError.output }
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw ProviderError.output }
        directory = Descriptor(fd)
    }

    private func validate(_ name: String) throws {
        guard !name.contains("/"), !name.utf8.contains(0), !name.isEmpty, name != ".", name != ".."
        else { throw ProviderError.output }
    }

    func request(named name: String) throws -> Data {
        try validate(name)
        let fd = openat(directory.fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw ProviderError.output }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1, (1...16384).contains(info.st_size)
        else { throw ProviderError.output }
        var result = Data(count: Int(info.st_size))
        let count = result.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        guard count == result.count else { throw ProviderError.output }
        return result
    }

    func publish(_ bytes: Data, as name: String, replace: Bool) throws {
        try validate(name)
        let temp = ".keira-frame-\(UUID().uuidString)"
        let dir = directory.fd
        let fd = openat(dir, temp, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw ProviderError.output }
        defer { _ = unlinkat(dir, temp, 0) }
        do {
            defer { Darwin.close(fd) }
            try bytes.withUnsafeBytes { data in
                var offset = 0
                while offset < data.count {
                    let written = Darwin.write(fd, data.baseAddress!.advanced(by: offset), data.count - offset)
                    if written < 0 && errno == EINTR { continue }
                    guard written > 0 else { throw ProviderError.output }
                    offset += written
                }
            }
        }
        if replace {
            var target = stat()
            let exists = fstatat(dir, name, &target, AT_SYMLINK_NOFOLLOW) == 0
            guard exists ? target.st_mode & S_IFMT == S_IFREG && target.st_uid == getuid() : errno == ENOENT,
                  renameat(dir, temp, dir, name) == 0 else { throw ProviderError.output }
        } else {
            guard renameatx_np(dir, temp, dir, name, UInt32(RENAME_EXCL)) == 0 else { throw ProviderError.output }
        }
    }
}

/// The extension owns its Core Animation context. The renderer exports only
/// an IOSurface. For the v1 reader, its nonzero ID is also the context key.
struct NativeSession: Sendable {
    struct Request: Decodable {
        let schemaVersion: Int
        let sessionToken: String
    }
    let parent: URL
    let token: String
    let suffix: String

    static var videos: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.keiraengine.keira.wallpaper-extension/Data/Documents/videos")
    }

    init(entry: String, path: String, token: String, display: UUID?, root: URL = Self.videos) throws {
        guard UUID(uuidString: entry)?.uuidString == entry, token.utf8.count == 72,
              UUID(uuidString: String(token.prefix(36))) != nil, UUID(uuidString: String(token.suffix(36))) != nil
        else { throw ProviderError.configuration("native session identity") }
        parent = root.appendingPathComponent(entry, isDirectory: true)
        suffix = display.map { "-" + $0.uuidString } ?? ""
        self.token = token
        guard path == parent.appendingPathComponent("scene-session\(suffix).json").path else {
            throw ProviderError.configuration("native session destination")
        }
        _ = try authorizedDirectory()
    }

    private func authorizedDirectory() throws -> ProviderDirectory {
        let dir = try ProviderDirectory(parent)
        let request = try JSONDecoder().decode(Request.self, from: dir.request(named: "scene-request\(suffix).json"))
        guard request.schemaVersion == 1, request.sessionToken == token else {
            throw ProviderError.configuration("superseded native session")
        }
        return dir
    }

    func publish(surfaceID: UInt32) throws {
        guard surfaceID != 0 else { throw ProviderError.frame }
        let data = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1, "providerPID": getpid(), "contextID": surfaceID,
            "surfaceID": surfaceID, "sessionToken": token
        ])
        let dir = try authorizedDirectory()
        let name = "scene-session\(suffix).json"
        // A memory-policy relaunch reuses its request. Only recover the same
        // token after the previously acknowledged provider is definitely gone.
        // Signal zero is a process-existence check and delivers no signal.
        var replacing = false
        if let bytes = try? dir.request(named: name) {
            struct Prior: Decodable {
                let schemaVersion: Int
                let sessionToken: String
                let providerPID: Int32
            }
            let prior = try JSONDecoder().decode(Prior.self, from: bytes)
            guard prior.schemaVersion == 1, prior.sessionToken == token, prior.providerPID > 1,
                  Darwin.kill(prior.providerPID, 0) < 0, errno == ESRCH else { throw ProviderError.output }
            replacing = true
        }
        try dir.publish(data, as: name, replace: replacing)
    }
}
