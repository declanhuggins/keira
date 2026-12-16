import Darwin
import Foundation

enum PathSafety {
    /// Keira's publisher gives each entry a stable UUID directory.
    static func isValidEntryID(_ id: String) -> Bool {
        id.utf8.count == 36 && UUID(uuidString: id) != nil
    }

    /// True if `name` is a safe single path component: a plain basename with no
    /// directory separators, no `.`/`..`, and no control characters. Legitimate
    /// filenames here are always basenames (`<source>.mov`, `variant_30fps.mp4`,
    /// `metadata.json`, `thumbnail.jpg`), so this never rejects a valid file.
    static func isSafeComponent(_ name: String) -> Bool {
        if name.isEmpty || name == "." || name == ".." { return false }
        if name.contains("/") || name.contains("\\") { return false }
        if name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return false }
        // A genuine basename is unchanged by lastPathComponent.
        return (name as NSString).lastPathComponent == name
    }

    /// Resolve links and parent components before checking thumbnail paths.
    static func contained(_ child: URL, in base: URL) -> Bool {
        let basePath = base.standardizedFileURL.resolvingSymlinksInPath().path
        let childPath = child.standardizedFileURL.resolvingSymlinksInPath().path
        return childPath == basePath || childPath.hasPrefix(basePath + "/")
    }

    /// Anchor each lookup at the container Documents directory. O_NOFOLLOW_ANY
    /// rejects links at every level of the relative path. O_NONBLOCK prevents
    /// a FIFO masquerading as a catalog file from hanging an XPC callback.
    private static func openFile(in directory: URL, path: String) -> (file: FileHandle, size: Int)? {
        guard path.components(separatedBy: "/").allSatisfy(isSafeComponent) else { return nil }
        let root = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { return nil }
        defer { close(root) }
        let fd = openat(root, path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else {
            close(fd)
            return nil
        }
        return (FileHandle(fileDescriptor: fd, closeOnDealloc: true), Int(info.st_size))
    }

    static func readJSON<T: Decodable>(_ type: T.Type, in directory: URL, path: String, limit: Int) -> T? {
        guard let (file, size) = openFile(in: directory, path: path) else { return nil }
        defer { try? file.close() }
        guard size <= limit, size < Int.max,
              let bytes = try? file.read(upToCount: size + 1), bytes.count == size else { return nil }
        return try? JSONDecoder().decode(type, from: bytes)
    }

    static func regularFile(_ path: String, in directory: URL) -> URL? {
        guard let (file, _) = openFile(in: directory, path: path) else { return nil }
        try? file.close()
        return directory.appendingPathComponent(path, isDirectory: false)
    }
}
