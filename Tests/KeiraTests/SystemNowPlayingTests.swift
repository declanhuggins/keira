import Foundation
import XCTest

@testable import Keira

final class SystemNowPlayingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let image = Data([255, 216, 255, 1])
    private var fields: [String: Any] {
        ["bundleIdentifier": "com.apple.WebKit.GPU", "parentApplicationBundleIdentifier": "com.apple.Safari",
         "playing": true, "title": "Track", "artist": "Band", "album": "Album",
         "elapsedTimeMicros": 4_000_000, "durationMicros": 100_000_000,
         "timestampEpochMicros": 1_799_999_998_000_000, "playbackRate": 1.5, "artworkData": image.base64EncodedString()]
    }

    private func snapshot(_ overrides: [String: Any] = [:], allowed: Set<WebMediaPlayer> = [.nowPlaying]) throws
        -> WebMediaIntegrationSnapshot? {
        let bytes = try JSONSerialization.data(withJSONObject: fields.merging(overrides) { _, replacement in replacement })
        return SystemNowPlaying.decode(bytes).first?.snapshot(allowed: allowed, now: now)
    }

    func testParentRoutingAndArtworkAreNativeOnly() throws {
        let sample = try XCTUnwrap(snapshot())
        XCTAssertEqual(sample.player, .nowPlaying)
        XCTAssertEqual(sample.sourceBundle, "com.apple.Safari")
        XCTAssertEqual(sample.contentType, "music")
        XCTAssertEqual(sample.position, 7, accuracy: 0.001)
        XCTAssertEqual(sample.artwork, .embedded(image))
        XCTAssertThrowsError(try WebMediaArtwork(data: image))
        let json = try XCTUnwrap(sample.javascriptPayload)
        XCTAssertFalse(json.contains("Safari"))
        XCTAssertFalse(json.contains(image.base64EncodedString()))
        XCTAssertNil(try snapshot(allowed: [.spotify]))
        XCTAssertNil(try snapshot(["parentApplicationBundleIdentifier":"com.spotify.client"]))
        XCTAssertNil(try snapshot(["parentApplicationBundleIdentifier":"com.keiraengine.keira"]))
        XCTAssertEqual(try snapshot(["parentApplicationBundleIdentifier":"com.apple.Music"],
                                    allowed: [.music])?.player, .music)
    }

    func testSystemStreamRejectsPatchesAndClearsMissingData() throws {
        let event: [String: Any] = ["type": "data", "diff": false, "payload": fields]
        let data = try JSONSerialization.data(withJSONObject: event)
        XCTAssertEqual(SystemNowPlaying.decode(data, stream: true).first?.source, "com.apple.Safari")
        XCTAssertTrue(SystemNowPlaying.decode(Data(#"{"type":"data","diff":false,"payload":{}}"#.utf8), stream: true).isEmpty)
        XCTAssertTrue(SystemNowPlaying.decode(try JSONSerialization.data(withJSONObject:
            event.merging(["diff": true]) { _, v in v }), stream: true).isEmpty)
        XCTAssertEqual(SystemNowPlaying.decode(try JSONSerialization.data(withJSONObject: [fields])).count, 1)
        XCTAssertTrue(SystemNowPlaying.decode(Data(repeating: 0, count: SystemNowPlaying.maximumBytes + 1)).isEmpty)
        XCTAssertNil(try snapshot(["artworkData": "https://example.org/image"])?.artwork)
        XCTAssertNil(try snapshot(["isAdvertisement": true]))
    }

    func testShortStreamFrameArrivesBeforeEOF() throws {
        let pipe = Pipe()
        let delivery = expectation(description: "Now Playing update")
        let clear = expectation(description: "Stopped")
        let bytes = try JSONSerialization.data(withJSONObject: ["type":"data","diff":false,"payload":fields])
        DispatchQueue.global().async {
            SystemNowPlaying.consume(pipe.fileHandleForReading) { value in
                if let value {
                    XCTAssertEqual(value.source, "com.apple.Safari")
                    delivery.fulfill()
                } else { clear.fulfill() }
            }
        }
        defer { try? pipe.fileHandleForWriting.close() }
        try pipe.fileHandleForWriting.write(contentsOf: bytes.prefix(20))
        try pipe.fileHandleForWriting.write(contentsOf: bytes.dropFirst(20) + Data("\n{}\n".utf8))
        wait(for: [delivery, clear], timeout: 2, enforceOrder: true)
    }

    func testTimingAndUntrustedMetadata() throws {
        XCTAssertEqual(try snapshot(["playing":false])?.position, 4)
        XCTAssertEqual(try snapshot(["durationMicros":5_000_000])?.position, 5)
        XCTAssertEqual(try snapshot(["elapsedTimeMicros":NSNull()])?.position, 0)
        XCTAssertEqual(try snapshot(["album":""])?.contentType, "")
        XCTAssertEqual(try snapshot(["mediaType":"kMRMediaRemoteNowPlayingInfoTypeVideo"])?.contentType, "video")
        XCTAssertEqual(try snapshot(["mediaType":"kMRMediaRemoteNowPlayingInfoTypeAudio","album":""])?.contentType, "music")
        for invalid in ["   ", "https://example.org/watch", "/Users/example/song.mp3", String(repeating:"x",count:1025)] {
            XCTAssertNil(try snapshot(["title":invalid]))
        }
        XCTAssertNil(try snapshot(["playbackRate":17]))
        XCTAssertNil(try snapshot(["durationMicros":-1]))
    }

    func testNativeFallbackDoesNotMixSourcesOrTracks() throws {
        let source = try XCTUnwrap(snapshot(["parentApplicationBundleIdentifier":"com.spotify.client",
                                            "artworkData": NSNull()], allowed: [.spotify]))
        XCTAssertTrue(source.needsNativeMetadata)
        var other = source
        other.artwork = .spotify("fixture")
        XCTAssertEqual(source.fillingMissingFields(from: other).artwork, other.artwork)
        other.player = .music
        XCTAssertNil(source.fillingMissingFields(from: other).artwork)
        other.player = .spotify
        other.artist = "Someone else"
        XCTAssertNil(source.fillingMissingFields(from: other).artwork)
    }

    func testFormerSiteAccessDoesNotGrantSystemWideAccess() throws {
        let name = "Keira.test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(["keira:browser", "com.apple.Music"], forKey: WebMediaPlayer.preference)
        XCTAssertEqual(WebMediaPlayer.allowed(in: defaults), [.music])
        let old = try JSONDecoder().decode(WebServiceGrant.self, from: Data(#"{"lyrics":true,"browserLyrics":true,"artwork":true,"fonts":false,"images":false}"#.utf8))
        XCTAssertNil(old.nowPlayingLyrics)
        XCTAssertTrue(old.artwork && old.lyrics)
    }

    func testLyricsPreferPlayingSongWhileBrowserOwnsSystemTile() throws {
        let video = try XCTUnwrap(snapshot(["album":""]))
        var song = WebMediaIntegrationSnapshot(player: .spotify, title: "Song", artist: "Band", playbackState: .playing)
        let choice = WebMediaChoice(primary: video, samples: [.nowPlaying:video, .spotify:song])
        XCTAssertEqual(choice.primary, video)
        XCTAssertEqual(choice.song, song)
        let browserSong = try XCTUnwrap(snapshot())
        XCTAssertEqual(WebMediaChoice(primary: browserSong, samples: [.spotify:song]).song, browserSong)
        song.playbackState = .paused
        XCTAssertEqual(WebMediaChoice(primary: video, samples: [.spotify:song]).song, video)
    }

    func testRichPlayingSessionBeatsGenericOrPausedSystemSource() throws {
        var picker = WebMediaSelection()
        let playing = WebMediaIntegrationSnapshot(title: "Song", playbackState: .playing)
        var web = try XCTUnwrap(snapshot())
        XCTAssertEqual(picker.choose([.music: playing, .spotify: playing], output: [.music]).player, .music)
        XCTAssertEqual(picker.choose([.music: playing, .otherAudio: playing]).player, .music)
        XCTAssertEqual(picker.choose([.music: playing, .nowPlaying: web]).player, .nowPlaying)
        web.playbackState = .paused
        XCTAssertEqual(picker.choose([.spotify: playing, .nowPlaying: web]).player, .spotify)
        web.playbackState = .playing
        XCTAssertEqual(picker.choose([.spotify: playing, .nowPlaying: web]).player, .nowPlaying)
        XCTAssertEqual(picker.choose([.otherAudio: playing]).player, .otherAudio)
    }
}
