import CommonCrypto
import CryptoKit
import Foundation
import KeiraSteamArchive
import libzstd
import zlib

/// Only the two Wallpaper Engine depots and the current, Steam-authorized
/// manifest. Validate the complete plan before creating any project files.
struct SteamManifest: Sendable {
    struct File: Sendable {
        let path: String
        let digest: Data
        let chunks: [Chunk]
    }

    struct Chunk: Sendable {
        let digest: Data
        let offset: UInt64
        let size: Int
        let compressed: Int
        let checksum: UInt64

        init(_ data: Data) throws {
            let record = try SteamMessage(data)
            digest = try record.bytes(1)
            offset = record.number(3)
            checksum = record.number(2)
            guard digest.count == 20, (1...4 << 20).contains(record.number(4)),
                  (32...5 << 20).contains(record.number(5)) else { throw WorkshopDownloadError.invalid }
            size = Int(record.number(4))
            compressed = Int(record.number(5))
        }

        func decode(_ data: Data, key: Data) throws -> Data {
            guard data.count == compressed else { throw WorkshopDownloadError.invalid }
            let payload = try SteamManifest.decrypt(data, key: key)
            let decoded = try SteamManifest.expand(payload, size: size)
            guard decoded.count == size,
                  decoded.withUnsafeBytes({ adler32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(size)) }) == checksum,
                  Insecure.SHA1.hash(data: decoded).elementsEqual(digest) else { throw WorkshopDownloadError.invalid }
            return decoded
        }
    }

    private(set) var files: [File] = []
    private(set) var bytes: Int64 = 0

    init(_ data: Data, depot: SteamDepot, id: UInt64, key: Data, limit: Int64) throws {
        var reader = SteamReader(data)
        func section(_ tag: UInt32) throws -> Data {
            guard try reader.fixed(UInt32.self) == tag else { throw WorkshopDownloadError.invalid }
            return try reader.take(UInt64(reader.fixed(UInt32.self)))
        }
        let payload = try section(0x71f617d0)
        let metadata = try SteamMessage(section(0x1f4812be))
        _ = try section(0x1b81b817)
        guard try reader.fixed(UInt32.self) == 0x32c415ab, reader.bytes.isEmpty,
              metadata.number(1) == depot.rawValue, metadata.number(2) == id,
              id != 0, id != UInt64.max else { throw WorkshopDownloadError.invalid }

        let entries = try SteamMessage(payload).all(1)
        guard entries.count <= 20_000 else { throw WorkshopDownloadError.tooLarge }
        var paths = Set<String>()
        for entry in entries {
            try Task.checkCancellation()
            let record = try SteamMessage(entry)
            guard record.number(3) & 512 == 0, record.all(7).allSatisfy(\.isEmpty) else {
                throw WorkshopDownloadError.invalid
            }
            if record.number(3) & 64 != 0 { continue } // Parents are created locally.
            var name = try record.bytes(1)
            guard name.count <= 2048 else { throw WorkshopDownloadError.invalid }
            if metadata.number(4) != 0 {
                // Steam wraps Base64 names and includes a trailing newline.
                let encoded = name.filter { $0 != 10 && $0 != 13 }
                guard let encrypted = Data(base64Encoded: encoded) else { throw WorkshopDownloadError.invalid }
                name = try Self.decrypt(encrypted, key: key)
                if name.last == 0 { name.removeLast() }
            }
            guard let raw = String(data: name, encoding: .utf8) else { throw WorkshopDownloadError.invalid }
            let path = raw.replacingOccurrences(of: "\\", with: "/")
            if depot == .assets && !Self.isAsset(path) { continue }
            let components = path.components(separatedBy: "/")
            guard path.utf8.count <= 1024, components.count <= 48, !path.contains(":"),
                  path.rangeOfCharacter(from: .controlCharacters) == nil,
                  components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }),
                  paths.insert(path.lowercased()).inserted else { throw WorkshopDownloadError.invalid }
            let size = record.number(2)
            guard size <= min(limit, WorkshopDownload.maxBytes) - bytes,
                  components.last?.lowercased() != "project.json" || size <= 16 << 20 else {
                throw WorkshopDownloadError.tooLarge
            }
            let digest = try record.bytes(5)
            let chunks = try record.all(6).map(Chunk.init).sorted { $0.offset < $1.offset }
            var position: UInt64 = 0
            for chunk in chunks {
                guard chunk.offset == position else { throw WorkshopDownloadError.invalid }
                position += UInt64(chunk.size)
            }
            guard digest.count == 20, position == size else { throw WorkshopDownloadError.invalid }
            files.append(File(path: path, digest: digest, chunks: chunks))
            bytes += Int64(size)
        }
        guard bytes > 0 else { throw WorkshopDownloadError.invalid }
    }

    static func isAsset(_ path: String) -> Bool {
        let name = path.replacingOccurrences(of: "\\", with: "/").lowercased()
        return name.hasPrefix("assets/") && !name.hasPrefix("assets/datasets/")
    }

    // Steam supplies this key to authorized sessions. The first AES block
    // contains the IV for the remaining CBC/PKCS7 payload.
    static func decrypt(_ data: Data, key: Data) throws -> Data {
        guard key.count == kCCKeySizeAES256, data.count >= 32, data.count.isMultiple(of: 16)
        else { throw WorkshopDownloadError.invalid }
        return try key.withUnsafeBytes { secret in
            try data.withUnsafeBytes { input in
                var result = Data(count: data.count)
                var count = 0
                let status = result.withUnsafeMutableBytes { output in
                    var iv = [UInt8](repeating: 0, count: 16)
                    let status = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                                         secret.baseAddress, secret.count, nil, input.baseAddress, 16, &iv, 16, &count)
                    guard status == kCCSuccess, count == 16 else { return CCCryptorStatus(kCCDecodeError) }
                    return CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                   secret.baseAddress, secret.count, iv, input.baseAddress?.advanced(by: 16), input.count - 16,
                                   output.baseAddress, output.count, &count)
                }
                guard status == kCCSuccess else { throw WorkshopDownloadError.invalid }
                result.count = count
                return result
            }
        }
    }

    static func expand(_ data: Data, size: Int) throws -> Data {
        guard (1...4 << 20).contains(size), data.count > 23 else { throw WorkshopDownloadError.invalid }
        if data.starts(with: [80, 75, 3, 4]) { return try data.steamExpanded(SteamZIP, limit: size) }
        if data.starts(with: "VZa".utf8), data.suffix(2).elementsEqual("zv".utf8) {
            // Recreate the LZMA-alone header from Valve's properties and known length.
            let properties = data.dropFirst(7).prefix(5)
            var dictionary = SteamReader(properties.dropFirst())
            guard try dictionary.fixed(UInt32.self) <= 64 << 20 else { throw WorkshopDownloadError.invalid }
            let stream = properties + SteamMessage.fixed(UInt64(size)) + data.dropFirst(12).dropLast(10)
            return try stream.steamExpanded(SteamLZMA, limit: size)
        }
        guard data.starts(with: "VSZa".utf8), data.suffix(3).elementsEqual("zsv".utf8) else {
            throw WorkshopDownloadError.invalid
        }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { buffer in
            data.dropFirst(8).dropLast(15).withUnsafeBytes {
                ZSTD_decompress(buffer.baseAddress, buffer.count, $0.baseAddress, $0.count)
            }
        }
        guard written == size else { throw WorkshopDownloadError.invalid }
        return output
    }
}
