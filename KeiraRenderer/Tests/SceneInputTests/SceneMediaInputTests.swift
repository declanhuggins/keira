// SPDX-License-Identifier: MIT

import Foundation
import SceneInput
import XCTest

final class SceneMediaInputTests: XCTestCase {
    func testLargeMovieInPackageSealsReferencesAndConfinesEveryRead() throws {
        let dir = try FixtureDirectory()
        let dataSize: UInt32 = 129 * 1024 * 1024
        let header = movie(reference: atom("url ", be(1))).dropLast(9)
        let streamed = be(1) + Data("mdat".utf8) + be(0) + be(dataSize + 16)
        let trailer = atom("free", Data([5, 6]))
        let size = UInt32(header.count + streamed.count + trailer.count) + dataSize
        var tex = Data("TEXV0005\0TEXI0001\0".utf8) + words(0, 34, 720, 480, 720, 480, 0)
        tex += Data("TEXB0003\0".utf8) + words(1, .max, 1, 720, 480, 0, 0, size)
        let fileSize = UInt32(tex.count) + size
        var table = words(8) + Data("PKGV0024".utf8) + words(3)
        table += words(10) + Data("scene.json".utf8) + words(0, 2)
        table += words(8) + Data("film.tex".utf8) + words(2, fileSize)
        table += words(4) + Data("tail".utf8) + words(2 + fileSize, 4)
        table += Data("{}".utf8)
        let path = try dir.write("scene.pkg", table + tex + header + streamed + Data([11, 12]))
        let file = try FileHandle(forWritingTo: path)
        defer { try? file.close() }
        try file.seek(toOffset: UInt64(table.count + Int(fileSize) - trailer.count - 1))
        try file.write(contentsOf: Data([13]) + trailer + Data([7, 8, 9, 10]))
        let archive = try SceneArchive(manifestURL: path)
        XCTAssertThrowsError(try archive.data(at: "film.tex"))
        guard case let .streamedVideo(movie) = try archive.visual(at: "film") else { return XCTFail() }
        XCTAssertEqual(movie.count, Int(size))
        XCTAssertLessThan(movie.residentBytes, 1024 * 1024)
        let start = header.count + streamed.count
        XCTAssertEqual(try movie.read(offset: start - 2, length: 4), Data(streamed.suffix(2)) + Data([11, 12]))
        XCTAssertEqual(try movie.read(offset: movie.count - trailer.count - 1, length: trailer.count + 1),
                       Data([13]) + trailer)
        XCTAssertEqual(try archive.data(at: "tail"), Data([7, 8, 9, 10]))
        for bad in [Int.min, -1, movie.count, Int.max] {
            XCTAssertThrowsError(try movie.read(offset: bad, length: 1))
        }
        XCTAssertThrowsError(try movie.read(offset: 0, length: SceneMovieSlice.chunkLimit + 1))
        // Changing the URL record on disk cannot change the validated
        // metadata returned to an existing decoder. A fresh read rejects it.
        let flags = try XCTUnwrap(header.range(of: Data("url ".utf8))).upperBound
        try file.seek(toOffset: UInt64(table.count + tex.count + flags))
        try file.write(contentsOf: be(0))
        XCTAssertEqual(try movie.read(offset: flags, length: 4), be(1))
        XCTAssertThrowsError(try archive.visual(at: "film"))
    }

    func testMovieBuffersAreIncludedInPackagePreflight() throws {
        let dir = try FixtureDirectory()
        let bytes = movie(reference: atom("url ", be(1)))
        var tex = Data("TEXV0005\0TEXI0001\0".utf8) + words(0, 34, 1024, 1024, 1024, 1024, 0)
        tex += Data("TEXB0003\0".utf8) + words(1, .max, 1, 1024, 1024, 0, 0, UInt32(bytes.count)) + bytes
        var still = Data("TEXV0005\0TEXI0001\0".utf8) + words(0, 0, 1024, 1024, 1024, 1024, 0)
        still += Data("TEXB0003\0".utf8) + words(1, .max, 1, 1024, 1024, 0, 0, 1) + Data([0])
        let entries = [("scene.json", Data("{}".utf8)), ("film.tex", tex), ("still.tex", still)]
        let archive = try SceneArchive(manifestURL: dir.write("scene.pkg", package(entries)))
        XCTAssertEqual(archive.suggestedTextureDivisor(for: 21 * 1024 * 1024), 1)
        XCTAssertEqual(archive.suggestedTextureDivisor(for: 18 * 1024 * 1024), 2)
        XCTAssertEqual(archive.suggestedTextureDivisor(for: 17 * 1024 * 1024), 4)
    }

    func testAudioRangeIsPinnedAndCannotReadAdjacentPackageEntries() throws {
        let dir = try FixtureDirectory()
        let frame = Data([0xff, 0xfb, 0x90, 0]) + Data(repeating: 0, count: 413)
        let path = try dir.write("scene.pkg", package([
            ("scene.json", Data("{}".utf8)), ("sounds/song.mp3", frame + frame),
            ("other", Data(repeating: 7, count: 64)), ("short.mp3", frame),
            ("fake.mp3", Data("ID3".utf8) + Data(repeating: 0, count: 40))
        ]))
        let archive = try SceneArchive(manifestURL: path)
        let audio = try archive.streamedSound(at: "song.mp3")
        XCTAssertEqual(audio.count, 834)
        XCTAssertEqual(try audio.read(offset: 417, length: 417), frame)
        for offset in [Int.min, -1, audio.count, Int.max] {
            XCTAssertThrowsError(try audio.read(offset: offset, length: 1))
        }
        XCTAssertThrowsError(try audio.read(offset: 0, length: Int.max))
        for invalid in ["short.mp3", "fake.mp3", "../song.mp3", "https://example.invalid"] {
            XCTAssertThrowsError(try archive.streamedSound(at: invalid))
        }
    }

    func testLZ4VideoFlagInsideLegacyContainer() throws {
        let dir = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: dir.write("scene.json", "{}"))
        let local = movie(reference: atom("url ", be(1)))
        let literals = Data([0xf0, UInt8(local.count - 15)]) + local
        var file = Data("TEXV0005\0TEXI0001\0".utf8)
        file += words(0, 32, 1920, 1080, 1920, 1080, 0)
        file += Data("TEXB0003\0".utf8)
        file += words(1, .max, 1, 1920, 1080, 1, UInt32(local.count), UInt32(literals.count))
        let url = try dir.write("legacy.tex", file + literals)
        guard case let .video(bytes) = try archive.visual(at: "legacy.tex") else {
            return XCTFail("Expected compressed movie")
        }
        XCTAssertEqual(bytes, local)
        try (file + literals + Data([0])).write(to: url)
        XCTAssertThrowsError(try archive.visual(at: "legacy.tex"))
    }

    func testOnlySelfContainedVideoFragmentsWithExactLocalRunsAreAccepted() throws {
        let dir = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: dir.write("scene.json", "{}"))
        func fragment(reference: UInt32 = 1, track: UInt32 = 1, sequence: UInt32 = 1,
                      padding: UInt32 = 0, size: UInt32 = 1) -> Data {
            func fields(_ values: UInt32...) -> Data { values.reduce(Data()) { $0 + be($1) } }
            let base = movie(reference: atom("url ", be(reference)))
            let defaults = atom("mvex", atom("trex", fields(0, 1, 1, 0, 0, 0)))
            let header = base.prefix(12) + atom("moov", base.dropFirst(20).dropLast(9) + defaults)
            func block(offset: UInt32) -> Data {
                let info = atom("tfhd", fields(0x39, track, 0, UInt32(header.count), 1, 1, 0))
                let time = atom("tfdt", fields(0x01000000, 0, 0))
                let run = atom("trun", fields(0x201, 1, offset, size))
                return atom("moof", atom("mfhd", fields(0, sequence)) + atom("traf", info + time + run))
            }
            let offset = UInt32(block(offset: 0).count + 8) + padding
            return header + block(offset: offset) + atom("mdat", Data([17]))
        }
        let valid = fragment()
        let path = try dir.write("film.mp4", valid)
        guard case let .video(bytes) = try archive.visual(at: "film.mp4") else { return XCTFail() }
        XCTAssertEqual(bytes, valid)
        XCTAssertThrowsError(try archive.soundData(at: "film.mp4", remaining: 65_536))
        for invalid in [fragment(reference: 0), fragment(track: 2), fragment(sequence: 0),
                        fragment(padding: 1), fragment(size: .max), Data(valid.dropLast(9)),
                        valid + atom("mdat", Data([17]))] {
            try invalid.write(to: path)
            XCTAssertThrowsError(try archive.visual(at: "film.mp4"))
        }
    }

    func testOfflineMediaRejectsOrphanFragmentsAndExternalReferences() throws {
        let dir = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: dir.write("scene.json", "{}"))
        let basic = movie(reference: atom("url ", be(1)))
        let path = try dir.write("film.mp4", basic)
        guard case let .video(payload) = try archive.visual(at: "film.mp4") else { return XCTFail() }
        XCTAssertEqual(payload, basic)
        let external = Data("https://example.invalid/media\0".utf8)
        let invalid: [Data] = [
            movie(reference: atom("url ", be(0) + external)),
            movie(reference: atom("alis", be(1))),
            movie(reference: atom("url ", be(0))),
            basic + atom("moof", Data()),
            basic + atom("rmra", Data()),
            basic.dropLast(),
            basic + be(.max) + Data("free".utf8),
            Data("#EXTM3U\nhttps://example.invalid/movie.ts".utf8)
        ]
        for data in invalid {
            try data.write(to: path)
            XCTAssertThrowsError(try archive.visual(at: "film.mp4"))
            XCTAssertThrowsError(try archive.soundData(at: "film.mp4", remaining: 65_536))
        }
    }

    func testSoundBytesHonorRemainingBudgetAndPackageContainment() throws {
        let dir = try FixtureDirectory()
        let sample = Data("RIFF".utf8) + words(4) + Data("WAVE".utf8)
        let path = try dir.write("scene.pkg", package([
            ("scene.json", Data("{}".utf8)), ("sounds/Clip.wav", sample),
            ("sounds/playlist.m3u", Data("https://example.invalid".utf8))
        ]))
        let archive = try SceneArchive(manifestURL: path)
        XCTAssertEqual(try archive.soundData(at: "clip.wav", remaining: sample.count), sample)
        XCTAssertThrowsError(try archive.soundData(at: "sounds/clip.wav", remaining: sample.count - 1))
        for name in ["../Clip.wav", "sounds/playlist.m3u", "file:///input.wav", "https://example.invalid"] {
            XCTAssertThrowsError(try archive.soundData(at: name, remaining: 4096))
        }
    }

    private func be(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    private func atom(_ tag: String, _ body: Data) -> Data {
        be(UInt32(8 + body.count)) + Data(tag.utf8) + body
    }

    private func movie(reference: Data) -> Data {
        var nested = atom("dref", be(0) + be(1) + reference)
        for tag in ["dinf", "minf", "mdia", "trak", "moov"] { nested = atom(tag, nested) }
        return atom("ftyp", Data("isom".utf8)) + nested + atom("mdat", Data([0]))
    }
}
