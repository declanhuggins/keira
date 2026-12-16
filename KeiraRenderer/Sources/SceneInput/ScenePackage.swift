// SPDX-License-Identifier: MIT

import Foundation

/// Bounded little-endian reader for package tables or in-memory textures.
struct BinaryInput {
    private var bytes: Data
    private let package: LocalFile?
    private(set) var position = 0
    fileprivate var bufferedEnd: Int { bytes.endIndex }

    init(_ data: Data) {
        bytes = data
        position = bytes.startIndex
        package = nil
    }

    init(package: LocalFile) {
        self.package = package
        bytes = Data()
    }

    mutating func take(_ length: Int) throws -> Data {
        let end = position + length
        if end > bytes.endIndex, let package {
            let next = min(package.size, bytes.endIndex + 65536)
            guard next <= SceneArchive.metadataLimit else {
                throw SceneInputError.limitExceeded("package table size")
            }
            bytes.append(try package.bytes(in: bytes.endIndex..<next, limit: 65536))
        }
        guard end <= bytes.endIndex else { throw SceneInputError.malformed("truncated binary") }
        defer { position = end }
        return bytes[position..<end]
    }

    mutating func integer() throws -> Int {
        let raw = try take(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        return Int(UInt32(littleEndian: raw))
    }

    mutating func text(length: Int) throws -> String {
        guard let result = String(data: try take(length), encoding: .utf8) else {
            throw SceneInputError.malformed("UTF-8")
        }
        return result
    }
}

/// PKGV0024 retains the entry table and relative offsets used in PKGV0001–0023.
/// Validate the whole directory before making even a single entry available.
struct ScenePackage: Sendable {
    private let file: LocalFile
    private let payloadStart: Int
    private let directoryReadEnd: Int
    private let entries: [String: Range<Int>]
    private let textureHeaders: [Range<Int>]

    init(_ file: LocalFile) throws {
        var input = BinaryInput(package: file)
        guard try input.integer() == 8, try input.text(length: 4) == "PKGV" else {
            throw SceneInputError.malformed("package signature")
        }
        let version = try input.text(length: 4)
        guard version.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(version), (1...24).contains(number) else {
            throw SceneInputError.unsupported("package version")
        }
        let count = try input.integer()
        guard count <= 100_000 else { throw SceneInputError.limitExceeded("package entry count") }
        var spans = [String: Range<Int>]()
        var headers = [Range<Int>]()
        var required = 0
        for _ in 0..<count {
            let length = try input.integer()
            guard length <= 1023 else { throw SceneInputError.unsafePath }
            let path = try ResourcePath(input.text(length: length))
            let offset = try input.integer()
            let end = try offset + input.integer()
            guard spans.updateValue(offset..<end, forKey: path.key) == nil else {
                throw SceneInputError.malformed("duplicate package entry")
            }
            if headers.count < 512, path.key.hasSuffix(".tex"), end - offset >= 79 {
                headers.append(offset..<end)
            }
            required = max(required, end)
        }
        guard required <= file.size - input.position else {
            throw SceneInputError.malformed("package entry range")
        }
        self.file = file
        payloadStart = input.position
        directoryReadEnd = input.bufferedEnd
        entries = spans
        textureHeaders = headers
    }

    func read(_ path: ResourcePath, limit: Int) throws -> Data? {
        guard let range = entries[path.key] else { return nil }
        return try file.bytes(in: (payloadStart + range.lowerBound)..<(payloadStart + range.upperBound), limit: limit)
    }

    func mediaRange(_ path: ResourcePath) -> (LocalFile, Range<Int>)? {
        guard let range = entries[path.key] else { return nil }
        return (file, (payloadStart + range.lowerBound)..<(payloadStart + range.upperBound))
    }

    /// The last directory read may have fetched the beginning of the first
    /// resource. Charge those bytes too when a source has a cumulative cap.
    func prefetchedBytes(for path: ResourcePath) -> Int {
        guard let range = entries[path.key] else { return 0 }
        return max(0, min(range.count, directoryReadEnd - payloadStart - range.lowerBound))
    }

    /// An advisory working-set estimate. Read at most 40 KiB of texture
    /// headers in table order, without decompressing any data. Every actual
    /// decode still validates the full resource and enforces its own budget.
    func textureDivisor(for limit: Int) -> Int {
        var estimate = 0, movies = 0
        for header in textureHeaders {
            let range = (payloadStart + header.lowerBound)..<(payloadStart + header.lowerBound + 79)
            guard let data = try? file.bytes(in: range, limit: 79),
                  let bytes = try? SceneTexture.estimatedBytes(data, encoded: header.count, movies: &movies) else { continue }
            estimate += bytes
        }
        if estimate + movies <= limit { return 1 }
        return estimate / 4 + movies <= limit ? 2 : 4
    }
}
