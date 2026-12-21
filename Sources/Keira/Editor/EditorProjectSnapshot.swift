import Darwin
import Foundation

// Pin each directory while walking untrusted projects. Web imports report only
// regular files that actually made it into the private copy.
enum EditorProjectSnapshot {
    @discardableResult
    static func snapshot(_ source: URL, to destination: URL, assets: [EditorSceneAsset] = [],
                         web: Bool = false) throws -> [String] {
        let invalid = EditorFailure("The wallpaper changed or contains links, special files or too much data.")
        guard source.isFileURL, source.standardizedFileURL.path == source.resolvingSymlinksInPath().path,
              !destination.path.hasPrefix(source.path + "/") else { throw invalid }
        let root = open(source.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard root >= 0 else { throw invalid }
        defer { close(root) }
        let fm = FileManager.default
        var count = 0
        var remaining = web ? min(WorkshopDownload.maxBytes, 1_073_741_824) : WorkshopDownload.maxBytes
        var paths = [String]()
        func copy(_ parent: Int32, _ target: URL, depth: Int) throws {
            guard depth < 48 else { throw invalid }
            try NativeCompanionFileAccess.forEachDirectoryEntry(descriptor: parent) { name in
                try Task.checkCancellation()
                count += 1
                guard count <= 20_000 else { throw invalid }
                if web && (name.hasPrefix(".") || name.lowercased() == "thumbs.db" ||
                           name.lowercased().hasSuffix(".lnk") || name == "node_modules") { return }
                let item = try NativeCompanionFileAccess.inspectEntry(parentDescriptor: parent, name: name)
                // Subscription bookkeeping belongs to the download, never the local version.
                if depth == 0, name == CompanionSyncClient.markerFileName, item.kind == .regularFile { return }
                let output = target.appendingPathComponent(name)
                switch item.kind {
                case .directory:
                    let dir = try NativeCompanionFileAccess.openDirectoryEntry(
                        parentDescriptor: parent, name: name, expected: item.fingerprint)
                    defer { close(dir.descriptor) }
                    try fm.createDirectory(at: output, withIntermediateDirectories: false)
                    try copy(dir.descriptor, output, depth: depth + 1)
                case .regularFile:
                    if web {
                        let relative = String(output.path.dropFirst(destination.path.count + 1))
                        guard !relative.contains("\\"), relative.utf8.count <= 1024 else { throw invalid }
                        paths.append(relative)
                    }
                    let size = item.fingerprint.size
                    guard size >= 0, size <= remaining,
                          name.lowercased() != "project.json" || size <= 16_777_216 else { throw invalid }
                    remaining -= size
                    let fd = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
                    guard fd >= 0 else { throw invalid }
                    let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                    defer { try? input.close() }
                    var stat = stat()
                    guard fstat(fd, &stat) == 0, stat.st_nlink == 1, stat.st_mode & S_IFMT == S_IFREG,
                          NativeCompanionFileFingerprint(stat: stat) == item.fingerprint else { throw invalid }
                    // APFS clones have independent inodes and copy-on-write data.
                    if fclonefileat(fd, AT_FDCWD, output.path, UInt32(CLONE_NOFOLLOW)) != 0 {
                        let out = open(output.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
                        guard out >= 0 else { throw invalid }
                        let writer = FileHandle(fileDescriptor: out, closeOnDealloc: true)
                        defer { try? writer.close() }
                        var left = Int(size)
                        while left > 0 {
                            try Task.checkCancellation()
                            guard let chunk = try input.read(upToCount: min(left, 1_048_576)), !chunk.isEmpty else { throw invalid }
                            try writer.write(contentsOf: chunk)
                            left -= chunk.count
                        }
                    }
                    guard chmod(output.path, 0o600) == 0,
                          try NativeCompanionFileAccess.fingerprint(descriptor: fd, expectedKind: .regularFile)
                            == item.fingerprint else { throw invalid }
                default: throw invalid
                }
            }
        }
        try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try copy(root, destination, depth: 0)
            // Generated model, material and image files share the same tree
            // size and entry limits as the original Scene.
            for asset in assets {
                count += 1
                guard count <= 20_000 else { throw invalid }
                let input = open(asset.directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                guard input >= 0 else { throw invalid }
                defer { close(input) }
                let output = destination.appendingPathComponent(asset.directory.lastPathComponent, isDirectory: true)
                try fm.createDirectory(at: output, withIntermediateDirectories: false)
                try copy(input, output, depth: 1)
            }
            return paths
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
    }
}
