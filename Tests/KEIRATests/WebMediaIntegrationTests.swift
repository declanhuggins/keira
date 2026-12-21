import Foundation
import XCTest

@testable import KEIRA

final class WebMediaIntegrationTests: XCTestCase {
    private var playing: WebMediaIntegrationSnapshot {
        WebMediaIntegrationSnapshot(title: "Playing", playbackState: .playing)
    }
    private var paused: WebMediaIntegrationSnapshot {
        WebMediaIntegrationSnapshot(title: "Paused", playbackState: .paused)
    }

    func testActivePlayerWinsInBothDirectionsEvenWhenThePausedPlayerHasFocus() {
        var picker = WebMediaSelection()
        XCTAssertEqual(picker.choose([.spotify: paused, .music: playing], frontmost: .spotify).player, .music)
        XCTAssertEqual(picker.choose([.spotify: playing, .music: paused], frontmost: .music).player, .spotify)
        XCTAssertEqual(picker.choose([.spotify: .stopped, .music: playing]).player, .music)
        XCTAssertEqual(picker.choose([:]), .stopped)
    }

    func testNewestStartWinsAndBothPausedRetainTheLastActivePlayer() {
        var picker = WebMediaSelection()
        XCTAssertEqual(picker.choose([.spotify: playing]).player, .spotify)
        XCTAssertEqual(picker.choose([.music: playing, .spotify: playing], frontmost: .spotify).player, .music)
        XCTAssertEqual(picker.choose([.music: playing, .spotify: playing], frontmost: .spotify).player, .music)
        XCTAssertEqual(picker.choose([.spotify: paused, .music: paused], frontmost: .spotify).player, .music)
        XCTAssertEqual(picker.choose([.music: playing, .spotify: paused]).player, .music)
        XCTAssertEqual(picker.choose([.music: playing, .spotify: playing]).player, .spotify)
        XCTAssertEqual(picker.choose([.music: playing]).player, .music)
        XCTAssertEqual(picker.choose([.music: paused, .swinsian: playing]).player, .swinsian)
    }

    func testSimultaneousStartUsesFocusedPlayerAndIdleDocumentsAreIgnored() {
        var picker = WebMediaSelection()
        XCTAssertEqual(picker.choose([.quickTime: paused, .vlc: paused]), .stopped)
        XCTAssertEqual(picker.choose([.music: playing, .spotify: playing], frontmost: .music).player, .music)
        XCTAssertEqual(picker.choose([.quickTime: playing, .music: playing]).player, .quickTime)
        XCTAssertEqual(picker.choose([.quickTime: paused, .music: paused]).player, .quickTime)
        XCTAssertEqual(picker.choose([.vlc: playing, .quickTime: paused]).player, .vlc)
        XCTAssertEqual(picker.choose([.tv: playing, .vlc: playing]).player, .tv)
    }

    @MainActor
    func testSettingsDoNotExpandAnExistingGrantAndPersistExclusions() throws {
        let suite = "WebPlayer.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "web.allowsMediaIntegration")
        let settings = UserSettings(defaults: defaults)
        XCTAssertEqual(settings.webMediaPlayers, [.music, .spotify])
        settings.webMediaPlayers = [.music, .quickTime]
        XCTAssertEqual(UserSettings(defaults: defaults).webMediaPlayers, [.music, .quickTime])
        settings.webMediaPlayers.removeAll()
        XCTAssertTrue(UserSettings(defaults: defaults).webMediaPlayers.isEmpty)
        defaults.set(["unknown.bundle", WebMediaPlayer.music.rawValue], forKey: WebMediaPlayer.preference)
        XCTAssertEqual(WebMediaPlayer.allowed(in: defaults), [.music])
    }

    func testSourceSpecificArtworkAndMetadataStayScoped() throws {
        let data = Data(#"""
            {"title":"Song","albumArtist":"Band","genre":"Rock","duration":134,"position":42.2,
             "state":"playing","musicID":"0AB123450ABCDEF0",
             "cover":"https://i.scdn.co/image/0123456789012345678901234567890123456789"}
            """#.utf8)
        let music = try XCTUnwrap(WebPlayerReader.decode(data, from: .music))
        XCTAssertEqual(music.artist, "Band")
        XCTAssertEqual(music.genres, "Rock")
        XCTAssertEqual(music.position, 42.2)
        XCTAssertEqual(music.artwork, .music("0AB123450ABCDEF0"))
        let spotify = try XCTUnwrap(WebPlayerReader.decode(data, from: .spotify))
        XCTAssertEqual(spotify.artwork, .spotify("https://i.scdn.co/image/0123456789012345678901234567890123456789"))
        for player in WebMediaPlayer.allCases {
            let snapshot = try XCTUnwrap(WebPlayerReader.decode(data, from: player))
            let payload = try XCTUnwrap(snapshot.javascriptPayload)
            XCTAssertFalse(payload.contains("0AB123450ABCDEF0"))
            XCTAssertFalse(payload.contains("i.scdn.co"))
            XCTAssertFalse(payload.contains(player.rawValue))
            if player != .music && player != .spotify { XCTAssertNil(snapshot.artwork) }
            if player == .tv { XCTAssertEqual(snapshot.contentType, "video") }
        }
    }

    func testFilePlayersClassifyAudioAndVideoWithoutGuessingUnlabeledContent() {
        for player in [WebMediaPlayer.quickTime, .vlc] {
            XCTAssertEqual(player.contentType(for: "fixture.m4a"), "music")
            XCTAssertEqual(player.contentType(for: "fixture.mov"), "video")
            XCTAssertEqual(player.contentType(for: "Unknown"), "")
        }
    }

    func testMusicWithoutLibraryIDUsesTrackIdentityOnlyForMusic() {
        let sample = Data(#"{"title":"Track","artist":"Band","state":"playing","musicID":"0000000000000000"}"#.utf8)
        XCTAssertEqual(WebPlayerReader.decode(sample, from: .music)?.artwork, .musicMetadata("Track", "Band", ""))
        XCTAssertNil(WebPlayerReader.decode(sample, from: .swinsian)?.artwork)
        XCTAssertNil(WebPlayerReader.decode(sample, from: .tv)?.artwork)
    }

    func testIncompleteSourceCannotMaskAnotherPlayerAndTimelinesAreBounded() {
        for input in ["", "{}", #"{"title":" ","state":"playing"}"#, #"{"title":"A","state":"stopped"}"#] {
            XCTAssertNil(WebPlayerReader.decode(Data(input.utf8), from: .music))
        }
        let short = Data(#"{"title":"Clip","state":"paused","duration":30,"position":42}"#.utf8)
        XCTAssertEqual(WebPlayerReader.decode(short, from: .quickTime)?.position, 30)
        let stream = Data(#"{"title":"Stream","state":"playing","position":99}"#.utf8)
        XCTAssertEqual(WebPlayerReader.decode(stream, from: .music)?.position, 99)
    }
}
