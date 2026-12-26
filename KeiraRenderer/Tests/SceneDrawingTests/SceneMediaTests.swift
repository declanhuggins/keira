// SPDX-License-Identifier: MIT

import AVFoundation
import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class SceneMediaTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        if let folder { try FileManager.default.removeItem(at: folder) }
    }

    func testStreamedFLACLoadsThroughLocalRangesWithoutAudioOutput() async throws {
        let url = folder.appendingPathComponent("tone.flac")
        let scene = folder.appendingPathComponent("scene.json")
        try Data("{}".utf8).write(to: scene)
        try autoreleasepool {
            let writer = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1, AVEncoderBitDepthHintKey: 16
            ])
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: 8192))
            pcm.frameLength = 8192
            for frame in 0..<8192 { pcm.floatChannelData?[0][frame] = 0.1 * sin(Float(frame) * 0.01) }
            try writer.write(from: pcm)
        }
        let source = try SceneArchive(manifestURL: scene).streamedSound(at: "tone.flac")
        XCTAssertEqual(source.format, .flac)
        let ranges = AudioRanges(source)
        defer { withExtendedLifetime(ranges) {} }
        let asset = ranges.asset()
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 1)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 8192 / 44_100.0, accuracy: 0.01)
    }

    func testRotatedAtlasFramesUseTheAuthoredBasis() throws {
        // The atlas is a vertical red-over-blue pair. Two signed quarter-turns
        // should display the same pixels horizontally in opposite orders.
        var file = Data("TEXV0005\0TEXI0001\0".utf8)
        func append(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        [0, 4, 1, 2, 1, 2, 0].forEach(append)
        file += Data("TEXB0003\0".utf8)
        [1, UInt32.max, 1, 1, 2, 0, 0, 8].forEach(append)
        file += Data([255, 0, 0, 255, 0, 0, 255, 255])
        file += Data("TEXS0003\0".utf8)
        [2, 2, 1].forEach(append)
        let vectors: [[Float]] = [[1, 0, 0, 2, -1, 0], [0, 2, 0, -2, 1, 0]]
        for vector in vectors {
            append(0)
            append(Float(0.5).bitPattern)
            vector.forEach { append($0.bitPattern) }
        }
        try file.write(to: folder.appending(path: "turn.tex"))
        let url = folder.appending(path: "scene.json")
        try Data(#"{"objects":[{"image":"turn.tex"}]}"#.utf8).write(to: url)
        let archive = try SceneArchive(manifestURL: url)
        let atlas = try archive.texture(at: "turn.tex")
        XCTAssertEqual(atlas.frames.map(\.orientation), [.left, .right])
        let scene = try SceneComposition(archive: archive)
        XCTAssertEqual(scene.canvasSize, CGSize(width: 2, height: 1))
        let context = CIContext(options: [.useSoftwareRenderer: true])
        for (t, redOnLeft) in [(0.0, true), (0.5, false)] {
            let image = try scene.frame(at: t, size: CGSize(width: 64, height: 32), pointer: nil)
            for x in [16, 48] {
                var pixel = [UInt8](repeating: 0, count: 4)
                context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: x, y: 16, width: 1, height: 1),
                               format: .RGBA8, colorSpace: nil)
                XCTAssertGreaterThan(pixel[(x == 16) == redOnLeft ? 0 : 2], 220, "t=\(t), x=\(x), \(pixel)")
            }
        }
    }

    func testAPNGAndWebPPlayDistinctFrameDelays() throws {
        let encoded = NSMutableData()
        let output = try XCTUnwrap(CGImageDestinationCreateWithData(encoded, "public.png" as CFString, 2, nil))
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for (seconds, red) in [(0.125, true), (0.375, false)] {
            bitmap.setFillColor(red: red ? 1 : 0, green: 0, blue: red ? 0 : 1, alpha: 1)
            bitmap.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            let delay = [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: seconds]]
            CGImageDestinationAddImage(output, try XCTUnwrap(bitmap.makeImage()), delay as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(output))
        try (encoded as Data).write(to: folder.appending(path: "tick.apng"))

        // Hand-packed WebP equivalent of the red/blue pixel sequence. The two
        // lossless VP8L blocks use only single-symbol component codes.
        let webp = try XCTUnwrap(Data(base64Encoded:
            "UklGRngAAABXRUJQVlA4WAoAAAACAAAAAAAAAAAAQU5JTQYAAAAAAAAAAABBTk1GIgAAAAAAAAAAAAAAAAAAA" +
            "H0AAAJWUDhMCgAAAC8AAAAAiP5H/wNBTk1GIgAAAAAAAAAAAAAAAAAAAHcBAAJWUDhMCgAAAC8AAAAAiOh//wM="
        ))
        try webp.write(to: folder.appending(path: "tick.webp"))
        let scene = folder.appending(path: "scene.json")
        try Data("{}".utf8).write(to: scene)
        let archive = try SceneArchive(manifestURL: scene)
        for path in ["tick.apng", "tick.webp"] {
            let texture = try archive.texture(at: path)
            XCTAssertEqual(texture.frames.map(\.duration), [0.125, 0.375])
            var budget = 8
            let sequence = try Texture(decoded: texture, remaining: &budget)
            XCTAssertEqual(budget, 0)
            let context = CIContext(options: [.useSoftwareRenderer: true])
            for (time, red) in [(0.124, true), (0.125, false), (0.49, false), (0.5, true)] {
                var pixel = [UInt8](repeating: 0, count: 4)
                let image = sequence.frame(at: time)
                context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: image.extent, format: .RGBA8, colorSpace: nil)
                XCTAssertEqual(pixel[red ? 0 : 2], 255, "\(path) at \(time)")
            }
        }
    }

    func testLargeSparseMovieDecodesFromPinnedRangesAfterUnlink() throws {
        let movieURL = folder.appending(path: "small.mp4")
        try Self.makeMovie(at: movieURL)
        var bytes = try Data(contentsOf: movieURL)
        var cursor = 0, end: Int?
        let gap = 129 * 1024 * 1024
        while cursor + 8 <= bytes.count {
            func word(_ offset: Int) -> Int {
                bytes.withUnsafeBytes {
                    Int(UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
                }
            }
            let extended = word(cursor) == 1
            guard !extended || (cursor + 16 <= bytes.count && word(cursor + 8) == 0) else { return XCTFail() }
            let offset = cursor + (extended ? 12 : 0)
            let size = word(offset) == 0 ? bytes.count - cursor : word(offset)
            guard size >= 8, size <= bytes.count - cursor else { return XCTFail("Generated movie box") }
            if bytes[cursor + 4..<cursor + 8].elementsEqual("mdat".utf8) {
                let expanded = UInt32(size + gap).bigEndian
                withUnsafeBytes(of: expanded) { bytes.replaceSubrange(offset..<offset + 4, with: $0) }
                end = cursor + size
                break
            }
            cursor += size
        }
        let split = try XCTUnwrap(end)
        // Keep all sample offsets intact and leave a sparse hole at the end
        // of the data atom. No large buffer or disk fixture is necessary.
        let large = folder.appending(path: "large.mp4")
        try bytes.prefix(split).write(to: large)
        let file = try FileHandle(forWritingTo: large)
        try file.truncate(atOffset: UInt64(split + gap))
        try file.seekToEnd()
        try file.write(contentsOf: bytes.dropFirst(split))
        try file.close()
        let url = folder.appending(path: "scene.json")
        try Data("{}".utf8).write(to: url)
        let archive = try SceneArchive(manifestURL: url)
        guard case let .streamedVideo(slice) = try archive.visual(at: "large.mp4") else { return XCTFail() }
        try FileManager.default.removeItem(at: large)
        var budget = 2 * 1024 * 1024
        let movie = try SceneVideo(slice: slice, remaining: &budget)
        XCTAssertGreaterThan(budget, 0)
        let context = CIContext(options: [.useSoftwareRenderer: true])
        for (time, channel) in [(0.0, 0), (0.6, 2), (1.1, 0)] {
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(movie.frame(at: time), toBitmap: &pixel, rowBytes: 4,
                           bounds: CGRect(x: 32, y: 32, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            XCTAssertGreaterThan(pixel[channel], 200)
        }
    }

    func testVideoMaterialsUseDesktopTransferOnlyForOrdinarySDR() {
        let transfer = kCMFormatDescriptionExtension_TransferFunction as String
        let primaries = kCMFormatDescriptionExtension_ColorPrimaries as String
        let matrix = kCMFormatDescriptionExtension_YCbCrMatrix as String
        XCTAssertTrue(SceneVideo.useDesktopTransfer([:]))
        XCTAssertTrue(SceneVideo.useDesktopTransfer([transfer: kCVImageBufferTransferFunction_ITU_R_709_2,
                                                    matrix: kCVImageBufferYCbCrMatrix_ITU_R_601_4]))
        XCTAssertFalse(SceneVideo.useDesktopTransfer([transfer: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ]))
        XCTAssertFalse(SceneVideo.useDesktopTransfer([primaries: kCVImageBufferColorPrimaries_P3_D65]))
        XCTAssertFalse(SceneVideo.useDesktopTransfer([matrix: kCVImageBufferYCbCrMatrix_ITU_R_2020]))
        XCTAssertFalse(SceneVideo.useDesktopTransfer([kCMFormatDescriptionExtension_ICCProfile as String: Data()]))
        XCTAssertFalse(SceneVideo.useDesktopTransfer([kCMFormatDescriptionExtension_GammaLevel as String: 2.2]))
    }

    func testMovieInTEXUsesSceneTimeAndLoops() throws {
        let movieURL = folder.appending(path: "colors.mp4")
        try Self.makeMovie(at: movieURL)
        let bytes = try Data(contentsOf: movieURL)
        var file = Data("TEXV0005\0TEXI0001\0".utf8)
        func words(_ values: UInt32...) {
            for value in values { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        }
        words(0, 0, 64, 64, 64, 64, 0)
        file += Data("TEXB0004\0".utf8)
        words(1, .max, 1, 1, 64, 64, 0, 0, UInt32(bytes.count))
        try (file + bytes).write(to: folder.appending(path: "colors.tex"))
        let url = folder.appending(path: "scene.json")
        try Data(#"{"objects":[{"image":"colors.tex","size":"64 64"}]}"#.utf8).write(to: url)
        let archive = try SceneArchive(manifestURL: url)
        for path in ["colors.mp4", "colors.tex"] {
            guard case let .video(video) = try archive.visual(at: path) else { return XCTFail("Expected movie") }
            XCTAssertEqual(video, bytes)
            XCTAssertThrowsError(try archive.image(at: path))
        }
        let scene = try SceneComposition(archive: archive)
        XCTAssertFalse(scene.isStatic)
        let context = CIContext(options: [.useSoftwareRenderer: true])
        for (seconds, red) in [(0.0, true), (0.49, true), (0.51, false), (0.51, false),
                               (0.99, false), (1.0, true), (19.75, false), (0.1, true)] {
            let image = try scene.frame(at: seconds, size: CGSize(width: 64, height: 64), pointer: nil)
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 32, y: 32, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            XCTAssertGreaterThan(pixel[red ? 0 : 2], 200, "t=\(seconds), \(pixel)")
            XCTAssertLessThan(pixel[red ? 2 : 0], 40, "t=\(seconds), \(pixel)")
        }
        var tiny = 16
        XCTAssertThrowsError(try SceneVideo(data: bytes, remaining: &tiny))
        XCTAssertEqual(tiny, 16)
    }

    func testSoundTransportPolicy() {
        let audible = SoundMix(paused: false, muted: false, volume: 0.6, rate: 0.25, level: 0.5)
        XCTAssertTrue(audible.enabled)
        XCTAssertEqual(audible.volume, 0.3, accuracy: 0.001)
        XCTAssertEqual(audible.rate, 0.5)
        for (paused, muted, gain, rate) in [(true, false, 1.0, 1.0), (false, true, 1.0, 1.0),
                                            (false, false, 0.0, 1.0), (false, false, 1.0, 0.0),
                                            (false, false, Double.nan, 1.0)] {
            let mix = SoundMix(paused: paused, muted: muted, volume: gain, rate: rate, level: 1)
            XCTAssertFalse(mix.enabled)
            XCTAssertEqual(mix.volume, 0)
        }
    }

    private func soundFixture() throws -> (SceneArchive, Data) {
        // A tenth of a second of silent mono PCM. The fake transport records
        // commands without ever starting a device or outputting audio.
        var wave = Data("RIFF".utf8)
        func word(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { wave.append(contentsOf: $0) } }
        word(1636)
        wave += Data("WAVEfmt ".utf8)
        word(16)
        word(0x00010001)
        word(8000)
        word(16_000)
        word(0x00100002)
        wave += Data("data".utf8)
        word(1600)
        wave += Data(count: 1600)
        try wave.write(to: folder.appending(path: "quiet.wav"))
        let project = folder.appending(path: "scene.json")
        try Data("{}".utf8).write(to: project)
        return try (SceneArchive(manifestURL: project), wave)
    }

    private func overlayBindings() throws -> Bindings {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let script = String(repeating: " ", count: 16_384)
            + "export function init(value) {} export function update(value) { return value; }"
        let controller: Object = ["visible": ["script": script, "value": true]]
        let overlay = try XCTUnwrap(bindings.overlay)
        XCTAssertTrue(try overlay.prepare([controller], count: 1, bindings: bindings, exported: false))
        return bindings
    }

    @MainActor
    func testLayerSoundCommandsRespectTransportAndResumeWithoutRestart() throws {
        let (archive, wave) = try soundFixture()
        let layer: Object = ["name": "signal", "sound": "quiet.wav", "startsilent": true, "volume": 0.5]
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        try bindings.prepareLayerWrites(in: ["script": "export function init() { thisScene.getLayer(0).pause(); }"])
        let player = try RecordingPlayer(data: wave)
        let audio = try SceneSoundtrack(archive: archive, objects: [layer], bindings: bindings) { _ in player }
        audio.setPlayback(paused: false, muted: true, volume: 1, rate: 1)
        audio.apply([0: .play], levels: [0: 0.25])
        XCTAssertEqual(player.starts, 0)
        audio.setPlayback(paused: false, muted: false, volume: 0.5, rate: 1)
        XCTAssertEqual(player.starts, 1)
        XCTAssertEqual(player.volume, 0.125, accuracy: 0.001)
        audio.apply([0: .pause], levels: [0: 1])
        XCTAssertEqual(player.pauses, 1)
        audio.setPlayback(paused: false, muted: false, volume: 0.5, rate: 1)
        XCTAssertEqual(player.starts, 1)
        audio.apply([0: .play], levels: [0: 10])
        XCTAssertEqual(player.starts, 2)
        XCTAssertEqual(player.rewinds, 0)
        XCTAssertEqual(player.volume, 0.5, accuracy: 0.001)
        audio.apply([0: .stop], levels: [:])
        XCTAssertEqual(player.stops, 1)
    }

    @MainActor
    func testSilentOverlayClipsRequireBothCommandAndHostPermission() throws {
        let (archive, wave) = try soundFixture()
        let layer: Object = ["name": "signal", "sound": "quiet.wav", "startsilent": true, "volume": 0.5]
        let bindings = try overlayBindings()
        let player = try RecordingPlayer(data: wave)
        let audio = try SceneSoundtrack(archive: archive, objects: [layer], bindings: bindings) { _ in player }
        audio.apply(["signal": true])
        audio.setPlayback(paused: true, muted: false, volume: 1, rate: 1)
        audio.setPlayback(paused: false, muted: true, volume: 1, rate: 1)
        XCTAssertEqual(player.starts, 0)
        audio.apply(["signal": false])
        audio.setPlayback(paused: false, muted: false, volume: 0.5, rate: 1)
        audio.apply(["unknown": true])
        XCTAssertEqual(player.starts, 0)
        audio.apply(["signal": true])
        XCTAssertEqual(player.starts, 1)
        XCTAssertEqual(player.volume, 0.25, accuracy: 0.001)
        XCTAssertEqual(player.numberOfLoops, -1)
        audio.apply(["signal": true])
        XCTAssertEqual(player.rewinds, 1)
        let updated = try SceneSoundtrack(archive: archive, objects: [layer], bindings: bindings) { _ in player }
        updated.adoptPlayback(from: audio)
        updated.setPlayback(paused: false, muted: false, volume: 1, rate: 1)
        XCTAssertEqual(player.starts, 1)
        XCTAssertEqual(player.volume, 0.5, accuracy: 0.001)
        updated.apply(["signal": false])
        XCTAssertEqual(player.stops, 1)
        updated.setPlayback(paused: false, muted: false, volume: 1, rate: 1)
        XCTAssertEqual(player.starts, 1)
        updated.stop()
        updated.apply(["signal": true])
        XCTAssertEqual(player.starts, 1)
    }

    @MainActor
    func testOverlayReplayPolicyAndStickyStop() throws {
        let (archive, wave) = try soundFixture()
        let bindings = try overlayBindings()
        for mode in ["random", "single"] {
            let layer: Object = ["name": "cue", "id": 18, "sound": "quiet.wav", "playbackmode": mode]
            let player = try RecordingPlayer(data: wave)
            func track() throws -> SceneSoundtrack {
                try SceneSoundtrack(archive: archive, objects: [layer], bindings: bindings) { _ in player }
            }
            let audio = try track()
            audio.setPlayback(paused: false, muted: false, volume: 1, rate: 1)
            audio.apply(["cue": true])
            XCTAssertEqual(player.starts, 1)
            XCTAssertEqual(player.rewinds, mode == "single" ? 1 : 0)
            audio.apply(["cue": false])
            let updated = try track()
            updated.adoptPlayback(from: audio)
            updated.setPlayback(paused: false, muted: false, volume: 1, rate: 1)
            XCTAssertEqual(player.starts, 1)
            updated.apply(["cue": true])
            XCTAssertEqual(player.starts, 2)
            updated.stop()
        }
    }

    @MainActor
    func testInactiveOverlayIgnoresCommandsAndActiveClipsValidateBeforePlayback() throws {
        let (archive, wave) = try soundFixture()
        let bindings = try overlayBindings()
        let silent: Object = ["name": "signal", "sound": "quiet.wav", "startsilent": true]
        let missing: Object = ["name": "absent", "sound": "../missing.wav", "startsilent": true]
        let player = try RecordingPlayer(data: wave)
        for inactive in [try Bindings([:]), try Bindings([:], sceneScriptEnabled: true)] {
            let audio = try SceneSoundtrack(archive: archive, objects: [silent, missing], bindings: inactive) { _ in player }
            audio.setPlayback(paused: false, muted: false, volume: 1, rate: 1)
            audio.apply(["signal": true])
            XCTAssertEqual(player.starts, 0)
        }
        XCTAssertThrowsError(try SceneSoundtrack(archive: archive, objects: [missing], bindings: bindings))
        XCTAssertThrowsError(try SceneSoundtrack(archive: archive, objects: Array(repeating: silent, count: 17),
                                                 bindings: bindings))
    }

    @MainActor
    func testCompletedSingleAndWaitingRandomDoNotRestartWhenResumed() async throws {
        let (archive, wave) = try soundFixture()
        for mode in ["single", "random"] {
            let files = mode == "random" ? ["missing.wav", "quiet.wav"] : ["quiet.wav"]
            let layer: Object = ["sound": files, "playbackmode": mode, "mintime": 60, "maxtime": 60]
            let player = try RecordingPlayer(data: wave)
            let audio = try SceneSoundtrack(archive: archive, objects: [layer], bindings: Bindings([:])) { _ in player }
            audio.setPlayback(paused: false, muted: false, volume: 1, rate: 1)
            XCTAssertEqual(player.starts, 1)
            XCTAssertEqual(player.numberOfLoops, 0)
            let delegate = try XCTUnwrap(player.delegate)
            delegate.audioPlayerDidFinishPlaying?(player, successfully: true)
            // Wait for the already enqueued delegate event, never wall-clock playback.
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            audio.setPlayback(paused: true, muted: false, volume: 1, rate: 1)
            audio.setPlayback(paused: false, muted: false, volume: 1, rate: 1)
            XCTAssertEqual(player.starts, 1)
            audio.stop()
        }
    }

    @MainActor
    func testCompletedSoundSurvivesUnequalOptionGroupsWithoutAffectingAnotherLayer() async throws {
        let (archive, wave) = try soundFixture()
        let player = try RecordingPlayer(data: wave)
        func soundtrack(_ choice: String, soundID: Int) throws -> SceneSoundtrack {
            let bindings = try Bindings(["choice": choice])
            var objects = [Object]()
            for index in 0..<129 {
                let option = ["name": "choice", "condition": index < 65 ? "long" : "short"]
                objects.append(["id": index, "empty": true, "visible": ["user": option, "value": false]])
            }
            objects.append(["id": soundID, "sound": "quiet.wav", "playbackmode": "single"])
            let selected = try SceneOptions(objects, bindings: bindings).selected
            XCTAssertEqual(selected.count, choice == "long" ? 66 : 65)
            return try SceneSoundtrack(archive: archive, objects: selected, bindings: bindings) { _ in player }
        }
        let first = try soundtrack("long", soundID: 200)
        first.setPlayback(paused: false, muted: false, volume: 1, rate: 1)
        let delegate = try XCTUnwrap(player.delegate)
        delegate.audioPlayerDidFinishPlaying?(player, successfully: true)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }

        let second = try soundtrack("short", soundID: 200)
        second.adoptPlayback(from: first)
        second.setPlayback(paused: false, muted: false, volume: 1, rate: 1)
        XCTAssertEqual(player.starts, 1, "The same completed layer moved by one index")

        let third = try soundtrack("short", soundID: 201)
        third.adoptPlayback(from: second)
        third.setPlayback(paused: false, muted: false, volume: 1, rate: 1)
        XCTAssertEqual(player.starts, 2, "A different layer uses the same clip and index")
        third.stop()
    }

    @MainActor
    func testAnonymousAndAuthoredSoundsHaveDistinctIdentities() throws {
        let (archive, wave) = try soundFixture()
        let player = try RecordingPlayer(data: wave)
        let anonymous: Object = ["sound": "quiet.wav"]
        let authored: Object = ["id": 0, "sound": "quiet.wav"]
        let bindings = try Bindings([:])
        let audio = try SceneSoundtrack(archive: archive, objects: [anonymous, authored], bindings: bindings) { _ in player }
        audio.setPlayback(paused: false, muted: false, volume: 1, rate: 1)
        XCTAssertEqual(player.starts, 2)
        audio.stop()
        XCTAssertThrowsError(try SceneSoundtrack(archive: archive, objects: [authored, authored], bindings: bindings))
    }

    @MainActor
    func testAuthoredAudioUsesLocalDataAndRetainsPlayheadOnPropertyChange() throws {
        let (archive, wave) = try soundFixture()
        let spec: Object = ["sound": ["quiet.wav"], "playbackmode": "loop",
                            "volume": ["user": "gain", "value": 0.5]]
        let player = try RecordingPlayer(data: wave)
        let audio = try SceneSoundtrack(archive: archive, objects: [spec], bindings: Bindings([:])) { _ in player }
        audio.setPlayback(paused: false, muted: true, volume: 1, rate: 1)
        XCTAssertEqual(player.starts, 0)
        audio.setPlayback(paused: false, muted: false, volume: 0.5, rate: 1.5)
        XCTAssertEqual(player.starts, 1)
        XCTAssertEqual(player.numberOfLoops, -1)
        XCTAssertEqual(player.volume, 0.25, accuracy: 0.001)
        XCTAssertEqual(player.rate, 1.5, accuracy: 0.001)
        audio.setPlayback(paused: true, muted: false, volume: 1, rate: 1)
        XCTAssertEqual(player.pauses, 1)
        let updated = try SceneSoundtrack(archive: archive, objects: [spec], bindings: Bindings(["gain": "0.8"])) { _ in
            throw SceneDrawingError.invalid("existing player should be reused")
        }
        updated.adoptPlayback(from: audio)
        updated.setPlayback(paused: false, muted: false, volume: 1, rate: 0.25)
        XCTAssertEqual(player.starts, 2)
        XCTAssertEqual(player.volume, 0.8, accuracy: 0.001)
        XCTAssertEqual(player.rate, 0.5, accuracy: 0.001)
        updated.setPlayback(paused: false, muted: false, volume: 0.6, rate: 1)
        XCTAssertEqual(player.starts, 2)
        updated.stop()
        XCTAssertEqual(player.stops, 1)
        XCTAssertThrowsError(try SceneSoundtrack(archive: archive, objects: Array(repeating: spec, count: 17),
                                                 bindings: Bindings([:])))
        let invalid: Object = ["sound": "quiet.wav", "playbackmode": "random", "mintime": 5, "maxtime": 2]
        XCTAssertThrowsError(try SceneSoundtrack(archive: archive, objects: [invalid], bindings: Bindings([:])))
    }

    // A generated, silent H.264 file. No microphone, player, or real asset is used.
    static func makeMovie(at url: URL) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false]
        ])
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? SceneDrawingError.invalid("test writer") }
        writer.startSession(atSourceTime: .zero)
        for index in 0..<2 {
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA,
                                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
            guard status == kCVReturnSuccess, let buffer else { throw SceneDrawingError.invalid("test pixels") }
            CVPixelBufferLockBaseAddress(buffer, [])
            let start = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
            for row in 0..<64 {
                let ptr = (start + row * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt32.self)
                ptr.initialize(repeating: index == 0 ? 0xffff_0000 : 0xff00_00ff, count: 64)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard frames.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: 2)) else {
                throw writer.error ?? SceneDrawingError.invalid("test video sample")
            }
        }
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        guard done.wait(timeout: .now() + 5) == .success, writer.status == .completed else {
            throw writer.error ?? SceneDrawingError.invalid("test movie")
        }
    }
}

private final class RecordingPlayer: AVAudioPlayer {
    var starts = 0
    var pauses = 0
    var stops = 0
    var rewinds = 0
    override var currentTime: TimeInterval {
        get { 0 }
        set { if newValue == 0 { rewinds += 1 } }
    }
    override func play() -> Bool { starts += 1; return true }
    override func pause() { pauses += 1 }
    override func stop() { stops += 1 }
}
