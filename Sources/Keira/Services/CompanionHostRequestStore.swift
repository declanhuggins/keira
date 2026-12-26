import Darwin
import Foundation

actor CompanionHostRequestStore {
    static let maximumRequests = 256
    static let maximumFileBytes = 64 * 1_024

    private let fileURL: URL

    init(fileURL: URL = KeiraFileSystemPaths.current.applicationSupportRoot
        .appendingPathComponent("Companion", isDirectory: true)
        .appendingPathComponent("requests.json", isDirectory: false)) {
        self.fileURL = fileURL.standardizedFileURL
    }

    func list() throws -> [String] {
        try load()
    }

    func add(_ itemID: String, availableItemIDs: Set<String>) throws -> Bool {
        guard Self.isCanonicalUInt64(itemID) else {
            throw CompanionHostRequestStoreError.invalidItemID
        }
        var values = try load()
        if values.contains(itemID) { return false }
        if values.count >= Self.maximumRequests {
            values.removeAll { availableItemIDs.contains($0) }
        }
        guard values.count < Self.maximumRequests else {
            throw CompanionHostRequestStoreError.queueFull
        }
        values.append(itemID)
        try persist(values)
        return true
    }

    private func load() throws -> [String] {
        let parent = fileURL.deletingLastPathComponent()
        let parentDescriptor = Darwin.open(
            parent.path,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        if parentDescriptor < 0 {
            if errno == ENOENT { return [] }
            throw CompanionHostRequestStoreError.unsafeState
        }
        defer { Darwin.close(parentDescriptor) }
        let descriptor = fileURL.lastPathComponent.withCString {
            Darwin.openat(parentDescriptor, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        if descriptor < 0 {
            if errno == ENOENT { return [] }
            throw CompanionHostRequestStoreError.unsafeState
        }
        defer { Darwin.close(descriptor) }
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0,
              info.st_size <= Self.maximumFileBytes else {
            throw CompanionHostRequestStoreError.unsafeState
        }
        _ = Darwin.fchmod(descriptor, S_IRUSR | S_IWUSR)

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8 * 1_024)
        while true {
            let count = buffer.withUnsafeMutableBytes {
                Darwin.read(descriptor, $0.baseAddress, $0.count)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw CompanionHostRequestStoreError.unsafeState
            }
            if count == 0 { break }
            guard data.count + count <= Self.maximumFileBytes else {
                throw CompanionHostRequestStoreError.unsafeState
            }
            data.append(contentsOf: buffer.prefix(count))
        }
        let document: Document
        do {
            document = try JSONDecoder().decode(Document.self, from: data)
        } catch {
            throw CompanionHostRequestStoreError.unsafeState
        }
        guard document.version == 1,
              document.itemIds.count <= Self.maximumRequests,
              document.itemIds.allSatisfy(Self.isCanonicalUInt64),
              Set(document.itemIds).count == document.itemIds.count else {
            throw CompanionHostRequestStoreError.unsafeState
        }
        return document.itemIds
    }

    private func persist(_ values: [String]) throws {
        let parent = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: parent,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw CompanionHostRequestStoreError.unsafeState
        }
        let parentDescriptor = Darwin.open(
            parent.path,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        guard parentDescriptor >= 0 else { throw CompanionHostRequestStoreError.unsafeState }
        defer { Darwin.close(parentDescriptor) }
        var parentInfo = stat()
        guard Darwin.fstat(parentDescriptor, &parentInfo) == 0,
              (parentInfo.st_mode & S_IFMT) == S_IFDIR,
              Darwin.fchmod(parentDescriptor, S_IRWXU) == 0 else {
            throw CompanionHostRequestStoreError.unsafeState
        }

        let fileName = fileURL.lastPathComponent
        var existingInfo = stat()
        let existingResult = fileName.withCString {
            Darwin.fstatat(parentDescriptor, $0, &existingInfo, AT_SYMLINK_NOFOLLOW)
        }
        if existingResult == 0 {
            guard (existingInfo.st_mode & S_IFMT) == S_IFREG else {
                throw CompanionHostRequestStoreError.unsafeState
            }
        } else if errno != ENOENT {
            throw CompanionHostRequestStoreError.unsafeState
        }

        var data: Data
        do {
            data = try JSONEncoder().encode(Document(version: 1, itemIds: values))
            data.append(0x0A)
        } catch {
            throw CompanionHostRequestStoreError.unsafeState
        }
        guard data.count <= Self.maximumFileBytes else {
            throw CompanionHostRequestStoreError.unsafeState
        }

        let temporaryName = ".requests.\(UUID().uuidString.lowercased()).tmp"
        let descriptor = temporaryName.withCString {
            Darwin.openat(
                parentDescriptor,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
        }
        guard descriptor >= 0 else { throw CompanionHostRequestStoreError.unsafeState }
        var shouldRemoveTemporary = true
        defer {
            Darwin.close(descriptor)
            if shouldRemoveTemporary {
                temporaryName.withCString { _ = Darwin.unlinkat(parentDescriptor, $0, 0) }
            }
        }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(
                    descriptor,
                    bytes.baseAddress?.advanced(by: offset),
                    bytes.count - offset
                )
                if written < 0 {
                    if errno == EINTR { continue }
                    throw CompanionHostRequestStoreError.unsafeState
                }
                guard written > 0 else {
                    throw CompanionHostRequestStoreError.unsafeState
                }
                offset += written
            }
        }
        guard Darwin.fsync(descriptor) == 0 else {
            throw CompanionHostRequestStoreError.unsafeState
        }
        let renameResult = temporaryName.withCString { temporaryPointer in
            fileName.withCString { filePointer in
                Darwin.renameat(
                    parentDescriptor,
                    temporaryPointer,
                    parentDescriptor,
                    filePointer
                )
            }
        }
        guard renameResult == 0 else {
            throw CompanionHostRequestStoreError.unsafeState
        }
        shouldRemoveTemporary = false
        _ = Darwin.fsync(parentDescriptor)
    }

    private static func isCanonicalUInt64(_ value: String) -> Bool {
        !value.isEmpty
            && value.first != "0"
            && value.count <= 20
            && value.allSatisfy(\.isNumber)
            && UInt64(value) != nil
    }

    private struct Document: Codable {
        let version: Int
        let itemIds: [String]
    }
}

enum CompanionHostRequestStoreError: Error, LocalizedError, Equatable {
    case invalidItemID
    case queueFull
    case unsafeState

    var errorDescription: String? {
        switch self {
        case .invalidItemID: "The Workshop item ID is invalid."
        case .queueFull: "The desktop request queue is full."
        case .unsafeState: "Keira could not safely update its mobile request queue."
        }
    }
}
