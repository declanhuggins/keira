import AVFoundation
import CryptoKit
import Foundation

enum LocalVideoError: LocalizedError {
    case invalid, helper, untrustedHelper, conversion, size

    var errorDescription: String? {
        switch self {
        case .invalid: "Choose a supported local movie up to 8 GB."
        case .helper: "This movie needs FFmpeg. Choose FFmpeg in Settings → Library Locations or import an H.264 MP4."
        case .untrustedHelper: "The selected FFmpeg is missing, invalid or has changed. Choose a trusted standalone ffmpeg executable again in Settings → Library Locations."
        case .conversion: "This movie could not be converted. Try an H.264 MP4 instead."
        case .size: "Conversion needs 2.25 GB of free space and supports up to 30 minutes and 2 GB of output."
        }
    }
}

/// Only the Library Locations picker records consent. Never take an executable
/// path from a wallpaper, the working directory or the shell environment.
struct FFmpegSelection: Codable, Sendable {
    private static let key = "localVideo.trustedFFmpeg.v1"
    let path: String
    private let digest: Data

    static func saved(in defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func save(in defaults: UserDefaults = .standard) throws {
        defaults.set(try JSONEncoder().encode(self), forKey: Self.key)
    }

    static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }

    init(validating url: URL) throws {
        path = url.path
        digest = try Self.hash(url)
    }

    private static func hash(_ url: URL) throws -> Data {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.lastPathComponent == "ffmpeg", url.path == url.resolvingSymlinksInPath().path,
              FileManager.default.isExecutableFile(atPath: url.path) else { throw LocalVideoError.untrustedHelper }
        let file = try LocalVideoPlayback.openMovie(url)
        defer { try? file.close() }
        // 64-bit Mach-O or universal binary. Reject scripts and disguised media.
        let headers: [Data] = [Data([0xcf, 0xfa, 0xed, 0xfe]), Data([0xca, 0xfe, 0xba, 0xbe]),
                               Data([0xca, 0xfe, 0xba, 0xbf])]
        guard let magic = try file.read(upToCount: 4), headers.contains(magic) else {
            throw LocalVideoError.untrustedHelper
        }
        var hash = SHA256()
        hash.update(data: magic)
        var bytes = 4
        while let part = try file.read(upToCount: 1024 * 1024), !part.isEmpty {
            bytes += part.count
            guard bytes <= 512 * 1024 * 1024 else { throw LocalVideoError.untrustedHelper }
            hash.update(data: part)
        }
        return Data(hash.finalize())
    }

    /// Verify the private copy that will actually run. Replacing the original
    /// after verification cannot change the executable passed to sandbox-exec.
    func stage(in directory: URL) throws -> URL {
        let source = URL(fileURLWithPath: path)
        let tool = directory.appendingPathComponent("ffmpeg")
        do {
            let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize, size <= 512 * 1024 * 1024,
                  source.path == source.resolvingSymlinksInPath().path else { throw LocalVideoError.untrustedHelper }
            try FileManager.default.copyItem(at: source, to: tool)
            guard try Self.hash(tool) == digest else { throw LocalVideoError.untrustedHelper }
            return tool
        } catch { throw LocalVideoError.untrustedHelper }
    }
}

/// AVPlayer can use native tracks directly. For unsupported local containers,
/// keep a bounded local MP4 cache so multiple displays share one conversion.
actor LocalVideoPlayback {
    static let shared = LocalVideoPlayback(paths: .current)
    enum Container: String {
        case matroska, asf

        init?(extension ext: String) {
            switch ext.lowercased() {
            case "webm", "mkv": self = .matroska
            case "wmv": self = .asf
            default: return nil
            }
        }

        var signature: Data {
            switch self {
            case .matroska: Data([0x1A, 0x45, 0xDF, 0xA3])
            case .asf: // ASF Header Object GUID, in on-disk byte order
                Data([0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11,
                      0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C])
            }
        }
    }

    static let maxInput: Int64 = 8 * 1024 * 1024 * 1024
    private static let maxOutput: Int64 = 2 * 1024 * 1024 * 1024
    private let cache: URL
    private var converting = false

    init(paths: KeiraFileSystemPaths) {
        cache = paths.cachesRoot.appendingPathComponent("VideoConversions", isDirectory: true)
    }

    static func openMovie(_ url: URL) throws -> FileHandle {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.standardizedFileURL.path == url.resolvingSymlinksInPath().path,
              !url.path.contains("\0") else { throw LocalVideoError.invalid }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw LocalVideoError.invalid }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (1...maxInput).contains(info.st_size) else { throw LocalVideoError.invalid }
        if let container = Container(extension: url.pathExtension) {
            guard try handle.read(upToCount: container.signature.count) == container.signature else {
                throw LocalVideoError.invalid
            }
            try handle.seek(toOffset: 0)
        }
        return handle
    }

    static func nativeDuration(_ url: URL) async -> Double? {
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
        ])
        do {
            guard try await asset.load(.isPlayable),
                  let track = try await asset.loadTracks(withMediaType: .video).first,
                  try await track.load(.isDecodable) else { return nil }
            let seconds = try await asset.load(.duration).seconds
            return seconds > 0 && seconds.isFinite ? seconds : nil
        } catch { return nil }
    }

    func playableURL(_ source: URL) async throws -> URL {
        guard let container = Container(extension: source.pathExtension) else { throw LocalVideoError.invalid }
        let input = try Self.openMovie(source)
        defer { try? input.close() }
        if await Self.nativeDuration(source) != nil { return source }
        return try await convert(source, input: input, container: container)
    }

    private static var homebrewHelper: URL? {
        for root in ["/opt/homebrew", "/usr/local"] {
            let url = URL(fileURLWithPath: root + "/bin/ffmpeg").resolvingSymlinksInPath()
            guard url.path.hasPrefix(root + "/Cellar/ffmpeg/"), url.lastPathComponent == "ffmpeg",
                  FileManager.default.isExecutableFile(atPath: url.path),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            return url
        }
        return nil
    }

    static func cacheKey(_ source: URL, input: FileHandle) throws -> String {
        var info = stat()
        guard fstat(input.fileDescriptor, &info) == 0 else { throw LocalVideoError.invalid }
        let key = "\(source.path):\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
        return SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func convert(_ source: URL, input: FileHandle, container: Container) async throws -> URL {
        // Serialize cold conversions, including simultaneous display requests.
        while converting { try await Task.sleep(for: .milliseconds(150)) }
        try Task.checkCancellation()
        converting = true
        defer { converting = false }
        let fm = FileManager.default
        let key = try Self.cacheKey(source, input: input)
        let destination = cache.appendingPathComponent(key + ".mp4")
        try Self.prepareDirectory(cache)
        if fm.fileExists(atPath: destination.path) {
            guard Self.isCacheFile(destination) else { throw LocalVideoError.invalid }
            if await Self.nativeDuration(destination) != nil { return destination }
            try Task.checkCancellation()
            try fm.removeItem(at: destination)
        }
        try trimCache()
        let free = try cache.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        guard Int64(free ?? 0) > Self.maxOutput + 256 * 1024 * 1024 else { throw LocalVideoError.size }
        let work = cache.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try Self.prepareDirectory(work)
        defer { try? fm.removeItem(at: work) }
        let tools = cache.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let tool: URL
        let selection = FFmpegSelection.saved()
        defer { if selection != nil { try? fm.removeItem(at: tools) } }
        if let selection {
            try Self.prepareDirectory(tools)
            tool = try selection.stage(in: tools)
        } else {
            guard let installed = Self.homebrewHelper else { throw LocalVideoError.helper }
            tool = installed
        }
        let output = work.appendingPathComponent("video.mp4")
        try await Self.run(tool: tool, input: input, work: work, container: container)
        try Task.checkCancellation()
        guard output.resolvingSymlinksInPath().path == output.path,
              let bytes = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              bytes > 0, bytes < Self.maxOutput,
              let duration = await Self.nativeDuration(output), duration <= 1800 else { throw LocalVideoError.size }
        try Task.checkCancellation()
        guard try Self.cacheKey(source, input: input) == key else { throw LocalVideoError.invalid }
        try fm.moveItem(at: output, to: destination)
        return destination
    }

    static func prepareDirectory(_ directory: URL) throws {
        guard directory.standardizedFileURL.path == directory.resolvingSymlinksInPath().path else {
            throw LocalVideoError.invalid
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    private static func isCacheFile(_ url: URL) -> Bool {
        let key = url.deletingPathExtension().lastPathComponent
        return url.pathExtension == "mp4" && key.utf8.count == 64 && key.allSatisfy(\.isHexDigit)
            && url.resolvingSymlinksInPath().path == url.path
            && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    private func trimCache() throws {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = try fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: Array(keys))
            .filter(Self.isCacheFile).compactMap { url -> (URL, Date, Int64)? in
                guard let attrs = try? url.resourceValues(forKeys: keys),
                      let size = attrs.fileSize, let date = attrs.contentModificationDate else { return nil }
                return (url, date, Int64(size))
            }.sorted { $0.1 > $1.1 }
        var remaining = 2 * Self.maxOutput
        for (url, _, size) in files {
            if size <= remaining { remaining -= size }
            else { try fm.removeItem(at: url) }
        }
    }

    // Only the already-open FD is supplied. No input path, device selection,
    // URLs, filters, metadata, or command-line arguments come from the movie.
    static func arguments(for container: Container) -> [String] {
        [
            "-v", "error", "-xerror", "-nostdin", "-n", "-f", container.rawValue, "-protocol_whitelist", "pipe",
            "-max_alloc", "134217728", "-max_pixels", "16777216", "-threads", "2", "-i", "pipe:0",
            "-map", "0:v:0", "-map", "0:a:0?", "-map_metadata", "-1", "-map_chapters", "-1", "-sn", "-dn",
            "-t", "1801", "-fs", String(maxOutput), "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2",
            "-pix_fmt", "yuv420p", "-fpsmax", "60", "-c:v", "libx264", "-preset", "veryfast",
            "-crf", "18", "-threads", "2", "-c:a", "aac", "-b:a", "160k", "-ac", "2", "-f", "mp4", "video.mp4"
        ]
    }

    static let profile = """
    (version 1)
    (deny default)
    (allow process-exec file-read* file-map-executable (literal (param "TOOL")))
    (allow sysctl-read)
    (allow file-read* (literal "/"))
    (allow file-read* file-map-executable (subpath "/System") (subpath "/usr/lib") (subpath "/usr/share")
        (subpath "/opt/homebrew/Cellar") (subpath "/usr/local/Cellar") (subpath "/opt/homebrew/opt") (subpath "/usr/local/opt")
        (literal "/dev/null") (literal "/dev/urandom") (literal "/dev/random"))
    (allow file-read* file-write* (subpath (param "WORK")))
    """

    private static func run(tool: URL, input: FileHandle, work: URL, container: Container) async throws {
        // Foundation may abbreviate /private/var as /var. The sandbox
        // compares kernel paths, so supply the actual directory spelling.
        guard let canonical = realpath(work.path, nil) else { throw LocalVideoError.invalid }
        defer { free(canonical) }
        let path = String(cString: canonical)
        let process = Process()
        process.currentDirectoryURL = work
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-D", "WORK=\(path)", "-D", "TOOL=\(tool.path)", "-p", profile, tool.path] + arguments(for: container)
        process.environment = ["HOME": path, "TMPDIR": path]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .utility
        try Task.checkCancellation()
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(600))
        while process.isRunning {
            guard ContinuousClock.now < deadline else { throw LocalVideoError.conversion }
            try await Task.sleep(for: .milliseconds(120))
        }
        guard process.terminationStatus == 0 else { throw LocalVideoError.conversion }
    }
}
