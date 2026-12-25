import Foundation
import KeiraSteamArchive

/// The scalar and length-delimited fields used by Steam's CM and content_manifest
/// protobufs. Decode nested messages only where the schema calls for them.
struct SteamMessage {
    private var numbers: [Int: UInt64] = [:]
    private var blobs: [Int: [Data]] = [:]

    init(_ bytes: Data) throws {
        var reader = SteamReader(bytes)
        var remaining = 32_768
        while !reader.bytes.isEmpty {
            let tag = try reader.varint()
            guard tag >= 8, tag <= UInt32.max, remaining > 0 else { throw WorkshopDownloadError.invalid }
            remaining -= 1
            let key = Int(tag >> 3)
            switch tag & 7 {
            case 0: numbers[key] = try reader.varint()
            case 1: numbers[key] = try reader.fixed(UInt64.self)
            case 2: blobs[key, default: []].append(try reader.take(reader.varint()))
            case 5: numbers[key] = UInt64(try reader.fixed(UInt32.self))
            default: throw WorkshopDownloadError.invalid
            }
        }
    }

    func number(_ key: Int) -> UInt64 { numbers[key] ?? 0 }
    func all(_ key: Int) -> [Data] { blobs[key] ?? [] }
    func bytes(_ key: Int) throws -> Data {
        guard let values = blobs[key], values.count == 1 else { throw WorkshopDownloadError.invalid }
        return values[0]
    }
    func text(_ key: Int) throws -> String {
        guard let value = String(data: try bytes(key), encoding: .utf8) else { throw WorkshopDownloadError.invalid }
        return value
    }

    private static func varint(_ n: UInt64) -> Data {
        var value = n
        var bytes = Data()
        while value >= 128 {
            bytes.append(UInt8(value & 127) | 128)
            value >>= 7
        }
        bytes.append(UInt8(value))
        return bytes
    }

    static func fixed<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    static func uint(_ key: UInt64, _ value: UInt64) -> Data { varint(key << 3) + varint(value) }
    static func id(_ key: UInt64, _ value: UInt64) -> Data { varint(key << 3 | 1) + fixed(value) }
    static func data(_ key: UInt64, _ value: Data) -> Data {
        varint(key << 3 | 2) + varint(UInt64(value.count)) + value
    }
    static func string(_ key: UInt64, _ value: String) -> Data { data(key, Data(value.utf8)) }
}

struct SteamReader {
    private(set) var bytes: Data
    init(_ data: Data) { bytes = data }

    mutating func take(_ count: UInt64) throws -> Data {
        guard count <= bytes.count else { throw WorkshopDownloadError.invalid }
        defer { bytes = bytes.dropFirst(Int(count)) }
        return bytes.prefix(Int(count))
    }

    mutating func fixed<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        let raw = try take(UInt64(MemoryLayout<T>.size))
        return T(littleEndian: raw.withUnsafeBytes { $0.loadUnaligned(as: T.self) })
    }

    mutating func varint() throws -> UInt64 {
        var value: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard let byte = bytes.popFirst(), shift != 63 || byte < 2 else { throw WorkshopDownloadError.invalid }
            value |= UInt64(byte & 127) << shift
            if byte < 128 { return value }
        }
        throw WorkshopDownloadError.invalid
    }
}

extension Data {
    func steamExpanded(_ format: SteamArchiveFormat, limit: Int) throws -> Data {
        guard !isEmpty, (1...16_777_216).contains(limit) else { throw WorkshopDownloadError.invalid }
        var result = Data(count: limit)
        let written = result.withUnsafeMutableBytes { output in
            withUnsafeBytes { input in
                KeiraSteamExpand(format, input.baseAddress, input.count, output.baseAddress, output.count)
            }
        }
        guard written > 0 else { throw WorkshopDownloadError.invalid }
        result.count = written
        return result
    }
}
