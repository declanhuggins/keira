import Darwin
import Foundation

enum KeiraStorage {
    static func supportDirectory(in base: URL) -> URL {
        directory(
            base.appendingPathComponent("Keira", isDirectory: true),
            migrating: base.appendingPathComponent("KEIRA", isDirectory: true)
        )
    }

    // Rename the entire app store in one operation. RENAME_EXCL permits a
    // spelling change on APFS while protecting a distinct destination.
    static func directory(_ current: URL, migrating legacy: URL) -> URL {
        guard directoryName(at: legacy) == legacy.lastPathComponent else { return current }
        if renamex_np(legacy.path, current.path, UInt32(RENAME_EXCL)) == 0 { return current }

        // Never merge two libraries. If migration was blocked by a file,
        // link or read-only volume, keep using the original directory.
        return directoryName(at: current) == nil ? legacy : current
    }

    private static func directoryName(at url: URL) -> String? {
        // URL retains file metadata, even if an earlier directory was replaced.
        var path = url
        path.removeAllCachedResourceValues()
        guard let entry = try? path.resourceValues(forKeys: [.nameKey, .isDirectoryKey, .isSymbolicLinkKey]),
              entry.isDirectory == true, entry.isSymbolicLink == false else { return nil }
        return entry.name
    }
}
