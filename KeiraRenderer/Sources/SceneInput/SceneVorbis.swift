// SPDX-License-Identifier: MIT

import AudioToolbox
import Foundation

/// Only a single local Vorbis stream. Playback and codec validation stay with
/// Core Audio. Never attempt to hand an unknown Ogg mapping to the player.
enum SceneVorbis {
    static let available: Bool = {
        var bytes: UInt32 = 0
        guard AudioFileGetGlobalInfoSize(kAudioFileGlobalInfo_ReadableTypes, 0, nil, &bytes) == noErr,
              bytes > 0, bytes <= 65536, bytes % 4 == 0 else { return false }
        var containers = [UInt32](repeating: 0, count: Int(bytes / 4))
        guard AudioFileGetGlobalInfo(kAudioFileGlobalInfo_ReadableTypes, 0, nil, &bytes, &containers) == noErr,
              containers.contains(0x4f676766), // Oggf
              AudioFormatGetPropertyInfo(kAudioFormatProperty_DecodeFormatIDs, 0, nil, &bytes) == noErr,
              bytes > 0, bytes <= 65536, bytes % 4 == 0 else { return false }
        var codecs = [UInt32](repeating: 0, count: Int(bytes / 4))
        return AudioFormatGetProperty(kAudioFormatProperty_DecodeFormatIDs, 0, nil, &bytes, &codecs) == noErr
            && codecs.contains(0x766f7262) // vorb
    }()

    static func validate(_ data: Data) throws {
        let invalid = SceneInputError.malformed("Ogg Vorbis stream")
        guard data.count <= 64 * 1024 * 1024 else { throw invalid }
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            func word(_ index: Int) -> UInt32 {
                UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: index, as: UInt32.self))
            }
            var page = 0, cursor = 0, packets = 0, packetBytes = 0
            var serial: UInt32 = 0, rate: UInt32 = 0
            var prefix = [UInt8]()
            while cursor + 27 <= raw.count {
                let flags = raw[cursor + 5]
                let segments = Int(raw[cursor + 26])
                let start = cursor + 27
                if page == 0 { serial = word(cursor + 14) }
                guard page < 131_072, word(cursor) == 0x5367674f, raw[cursor + 4] == 0,
                      flags & 0xf8 == 0, (flags & 2 != 0) == (page == 0),
                      (flags & 1 != 0) == (packetBytes > 0),
                      word(cursor + 14) == serial, word(cursor + 18) == page,
                      segments > 0, start + segments <= raw.count else { throw invalid }
                let granule = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: cursor + 6, as: UInt64.self))
                cursor = start + segments
                for i in start..<(start + segments) {
                    let length = Int(raw[i])
                    guard cursor + length <= raw.count, packets < 4_000_000 else { throw invalid }
                    if packets >= 3 && packetBytes == 0 {
                        // A Vorbis audio packet begins with a zero type bit.
                        // A zero lace may terminate a continued packet only.
                        guard length > 0, raw[cursor] & 1 == 0 else { throw invalid }
                    }
                    if packets < 3 && prefix.count < 30 {
                        prefix.append(contentsOf: raw[cursor..<(cursor + min(length, 30 - prefix.count))])
                    }
                    packetBytes += length
                    guard packetBytes <= 4 * 1024 * 1024 else { throw invalid }
                    cursor += length
                    if length == 255 { continue }
                    if packets < 3 {
                        guard prefix.count > 7, prefix[0] == [1, 3, 5][packets],
                              prefix[1...6].elementsEqual("vorbis".utf8) else { throw invalid }
                        if packets == 0 {
                            guard packetBytes == 30, prefix[7...10].allSatisfy({ $0 == 0 }),
                                  (1...2).contains(prefix[11]), prefix[29] == 1,
                                  (6...13).contains(prefix[28] & 15),
                                  ((prefix[28] & 15)...13).contains(prefix[28] >> 4) else { throw invalid }
                            rate = prefix.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self)) }
                            guard (8_000...192_000).contains(rate) else { throw invalid }
                        }
                        prefix.removeAll(keepingCapacity: true)
                    }
                    packets += 1
                    packetBytes = 0
                }
                if page == 0 && (packets != 1 || packetBytes != 0) { throw invalid }
                if flags & 4 != 0 {
                    guard cursor == raw.count, packetBytes == 0, packets > 3,
                          granule > 0, granule <= UInt64(rate) * 86_400 else { throw invalid }
                    return
                }
                page += 1
            }
            throw invalid
        }
    }
}
