import Foundation
import XCTest
@testable import Keira

final class PlaylistRotationEngineTests: XCTestCase {
    private lazy var engine = PlaylistRotationEngine(calendar: utcCalendar)
    private let epoch = Date(timeIntervalSince1970: 1_700_000_000)
    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func testMenuMovesKeepScheduledEntryAndDeadlineAcrossPlaybackOrders() throws {
        let items = ["a", "b", "a", "c"].map { WallpaperPlaylistItem(wallpaperID: $0) }
        let window = PlaylistScheduleWindow(
            startMinuteOfDay: 0, endMinuteOfDay: 0, rotationInterval: 60,
            itemIDs: items.map(\.id)
        )
        for order in PlaylistPlaybackOrder.allCases {
            var playlist = WallpaperPlaylist(
                name: "Test", items: items, playbackOrder: order, shuffleSeed: 42,
                scheduleWindows: [window]
            )
            XCTAssertTrue(playlist.containsAllWallpapers(["a", "b"]))
            XCTAssertFalse(playlist.containsAllWallpapers(["a", "missing"]))
            let state = PlaylistRotationState(playlistID: playlist.id, step: 9, selectedAt: epoch)
            let before = try XCTUnwrap(engine.current(playlist, state: state))
            XCTAssertTrue(playlist.moveEntry(items[2].id, to: .first))
            XCTAssertEqual(playlist.items.first, items[2])
            XCTAssertFalse(playlist.moveEntry(items[2].id, to: .first))
            XCTAssertTrue(playlist.moveEntry(items[0].id, to: .last))
            XCTAssertEqual(playlist.items.last, items[0])
            XCTAssertEqual(playlist.scheduleWindows, [window])
            let cursor = engine.cursorAfterReordering(
                playlist, state: before.state, currentItemID: before.item.id
            )
            let after = try XCTUnwrap(engine.current(playlist, state: cursor))
            XCTAssertEqual(after.item, before.item)
            XCTAssertEqual(after.nextRotationDate, before.nextRotationDate)
        }
    }

    func testSequentialRotationWrapsAndKeepsScheduleAnchored() throws {
        let playlist = makePlaylist(order: .sequential, interval: 60)
        let started = try XCTUnwrap(engine.start(playlist, at: epoch))

        XCTAssertEqual(started.item.wallpaperID, "alpha")
        XCTAssertEqual(started.state.step, 0)
        XCTAssertEqual(started.nextRotationDate, epoch.addingTimeInterval(60))
        XCTAssertNil(
            engine.advanceIfDue(
                playlist,
                state: started.state,
                at: epoch.addingTimeInterval(59)
            )
        )

        let caughtUp = try XCTUnwrap(
            engine.advanceIfDue(
                playlist,
                state: started.state,
                at: epoch.addingTimeInterval(125)
            )
        )
        XCTAssertEqual(caughtUp.item.wallpaperID, "charlie")
        XCTAssertEqual(caughtUp.state.step, 2)
        XCTAssertEqual(caughtUp.state.selectedAt, epoch.addingTimeInterval(120))
        XCTAssertEqual(caughtUp.nextRotationDate, epoch.addingTimeInterval(180))

        let wrapped = try XCTUnwrap(
            engine.advance(playlist, state: caughtUp.state, at: epoch.addingTimeInterval(130))
        )
        XCTAssertEqual(wrapped.item.wallpaperID, "alpha")
        XCTAssertEqual(wrapped.state.step, 3)
        XCTAssertEqual(wrapped.state.selectedAt, epoch.addingTimeInterval(130))
    }

    func testShuffleIsDeterministicAndVisitsEachEntryOncePerBag() throws {
        let playlist = makePlaylist(order: .shuffled, interval: 10, seed: 0xC0FFEE)

        let firstRun = try selections(playlist, count: 12)
        let secondRun = try selections(playlist, count: 12)

        XCTAssertEqual(firstRun, secondRun)
        XCTAssertEqual(Set(firstRun[0 ..< 3]), Set(["alpha", "bravo", "charlie"]))
        XCTAssertEqual(Set(firstRun[3 ..< 6]), Set(["alpha", "bravo", "charlie"]))
        XCTAssertNotEqual(firstRun[2], firstRun[3])
        XCTAssertNotEqual(firstRun[5], firstRun[6])
        XCTAssertNotEqual(firstRun[8], firstRun[9])
    }

    func testTwoItemShuffleNeverRepeatsAcrossBagBoundary() throws {
        let playlist = WallpaperPlaylist(
            name: "Two",
            items: [
                WallpaperPlaylistItem(wallpaperID: "alpha"),
                WallpaperPlaylistItem(wallpaperID: "bravo"),
            ],
            playbackOrder: .shuffled,
            rotationInterval: 10,
            shuffleSeed: 44
        )

        let result = try selections(playlist, count: 8)
        XCTAssertEqual(zip(result, result.dropFirst()).filter(==).count, 0)
    }

    func testEmptyOrInvalidPlaylistDoesNotProduceSelection() {
        let empty = WallpaperPlaylist(name: "Empty", rotationInterval: 60)
        let invalidInterval = makePlaylist(order: .sequential, interval: .infinity)

        XCTAssertNil(engine.start(empty, at: epoch))
        XCTAssertNil(engine.start(invalidInterval, at: epoch))
    }

    func testForeignCursorIsRejectedByCurrentAndRestartedByAdvance() throws {
        let playlist = makePlaylist(order: .sequential, interval: 60)
        let foreignState = PlaylistRotationState(
            playlistID: UUID(),
            step: 99,
            selectedAt: epoch
        )

        XCTAssertNil(engine.current(playlist, state: foreignState))
        let restarted = try XCTUnwrap(
            engine.advance(playlist, state: foreignState, at: epoch.addingTimeInterval(5))
        )
        XCTAssertEqual(restarted.item.wallpaperID, "alpha")
        XCTAssertEqual(restarted.state.step, 0)
    }

    func testPreciseDaytimeRotationAndOvernightSingleWallpaper() throws {
        var playlist = makePlaylist(order: .sequential, interval: 5 * 60)
        let overnightItem = playlist.items[1]
        playlist.scheduleWindows = [
            PlaylistScheduleWindow(
                id: UUID(uuidString: "50000000-0000-0000-0000-000000000001")!,
                startMinuteOfDay: 8 * 60,
                endMinuteOfDay: 16 * 60,
                rotationInterval: 13 * 60
            ),
            PlaylistScheduleWindow(
                id: UUID(uuidString: "50000000-0000-0000-0000-000000000002")!,
                startMinuteOfDay: 16 * 60,
                endMinuteOfDay: 8 * 60,
                rotationInterval: 16 * 60 * 60,
                itemIDs: [overnightItem.id]
            ),
        ]
        let morning = try XCTUnwrap(
            utcCalendar.date(from: DateComponents(year: 2026, month: 7, day: 31, hour: 8))
        )
        let started = try XCTUnwrap(engine.start(playlist, at: morning))
        XCTAssertEqual(started.item.wallpaperID, "alpha")
        XCTAssertEqual(started.nextRotationDate, morning.addingTimeInterval(13 * 60))

        let rotated = try XCTUnwrap(
            engine.advanceIfDue(
                playlist,
                state: started.state,
                at: morning.addingTimeInterval(13 * 60)
            )
        )
        XCTAssertEqual(rotated.item.wallpaperID, "bravo")

        let evening = try XCTUnwrap(
            utcCalendar.date(from: DateComponents(year: 2026, month: 7, day: 31, hour: 16))
        )
        let overnight = try XCTUnwrap(
            engine.advanceIfDue(playlist, state: rotated.state, at: evening)
        )
        XCTAssertEqual(overnight.item.id, overnightItem.id)
        XCTAssertEqual(overnight.state.step, 0)
        XCTAssertEqual(
            overnight.nextRotationDate,
            utcCalendar.date(from: DateComponents(year: 2026, month: 8, day: 1, hour: 8))
        )
    }

    private func selections(
        _ playlist: WallpaperPlaylist,
        count: Int
    ) throws -> [String] {
        var selection = try XCTUnwrap(engine.start(playlist, at: epoch))
        var result = [selection.item.wallpaperID]

        for step in 1 ..< count {
            selection = try XCTUnwrap(
                engine.advance(
                    playlist,
                    state: selection.state,
                    at: epoch.addingTimeInterval(Double(step))
                )
            )
            result.append(selection.item.wallpaperID)
        }
        return result
    }

    private func makePlaylist(
        order: PlaylistPlaybackOrder,
        interval: TimeInterval,
        seed: UInt64 = 1
    ) -> WallpaperPlaylist {
        WallpaperPlaylist(
            id: UUID(uuidString: "10000000-0000-0000-0000-000000000001")!,
            name: "Favorites",
            items: [
                WallpaperPlaylistItem(
                    id: UUID(uuidString: "20000000-0000-0000-0000-000000000001")!,
                    wallpaperID: "alpha"
                ),
                WallpaperPlaylistItem(
                    id: UUID(uuidString: "20000000-0000-0000-0000-000000000002")!,
                    wallpaperID: "bravo"
                ),
                WallpaperPlaylistItem(
                    id: UUID(uuidString: "20000000-0000-0000-0000-000000000003")!,
                    wallpaperID: "charlie"
                ),
            ],
            playbackOrder: order,
            rotationInterval: interval,
            shuffleSeed: seed
        )
    }
}
