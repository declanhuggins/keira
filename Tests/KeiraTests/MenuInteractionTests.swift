import AppKit
import SwiftUI
import Observation
import os
import XCTest
@testable import Keira

final class MenuInteractionTests: XCTestCase {
    @MainActor
    func testPrismMenuBarIconUsesTemplateAtStatusItemSize() throws {
        let icon = KeiraMenuBarIcon.image
        XCTAssertTrue(icon.isTemplate)
        XCTAssertEqual(icon.size, NSSize(width: 20, height: 20))
        let bitmap = try XCTUnwrap(icon.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        func alpha(_ x: Int, _ y: Int) -> CGFloat? {
            bitmap.colorAt(x: x * bitmap.pixelsWide / 20, y: y * bitmap.pixelsHigh / 20)?.alphaComponent
        }
        // The capstone runs across the top. The gap between the legs stays open.
        XCTAssertGreaterThan(try XCTUnwrap(alpha(9, 3)), 0.8)
        XCTAssertLessThan(try XCTUnwrap(alpha(8, 17)), 0.1)
    }

    @MainActor
    func testRotationButtonsKeepTheirSizeAcrossSelections() throws {
        try withMenuStore { store, _, _ in
            let playing = try XCTUnwrap(store.activePlaylist)
            let other = WallpaperPlaylist(name: "Another Collection", items: [])
            for collection in [playing, other, nil] {
                let controls = MenuRotationControls(store: store, collection: collection, hasChoices: collection != nil)
                XCTAssertEqual(NSHostingView(rootView: controls).fittingSize, CGSize(width: 104, height: 32))
            }
        }
    }

    @MainActor
    func testFavoritesFollowCurrentOrderAndWrap() {
        let items = ["b", "a", "c"].map {
            WallpaperProject(id: $0, directoryURL: URL(fileURLWithPath: "/fixture"), title: $0, kind: .image)
        }
        XCTAssertEqual(WallpaperStore.nextFavorite(after: "b", in: items)?.id, "a")
        XCTAssertEqual(WallpaperStore.nextFavorite(after: "c", in: items)?.id, "b")
        XCTAssertEqual(WallpaperStore.nextFavorite(after: "removed", in: items)?.id, "b")
        XCTAssertNil(WallpaperStore.nextFavorite(after: "b", in: []))
    }

    @MainActor
    func testEmptyFavoritesPreserveCollectionAndEndExhaustedRotation() throws {
        try withMenuStore { store, _, playlists in
            let playing = try XCTUnwrap(store.activePlaylist)
            store.startFavoritesRotation()
            XCTAssertEqual(store.activePlaylistID, playing.id)
            store.stopPlaylist(showNotice: false)
            store.rotatingFavoriteID = "removed"
            XCTAssertTrue(store.canStopPlayback)
            store.advanceActivePlaylist()
            XCTAssertNil(store.activeRotationName)
            XCTAssertFalse(store.canStopPlayback)
            XCTAssertEqual(try playlists.load().playlists, [playing])
        }
    }

    @MainActor
    func testPanelActionsAndMenusKeepStableHitTargets() {
        let expected = CGSize(width: 32, height: 32)
        let gear = Button("Settings…", systemImage: "gearshape") {}.panelControl(.footerIcon)
        XCTAssertEqual(NSHostingView(rootView: gear).fittingSize, expected)
        let audio = Button {} label: {
            Label { Text("Unmute") } icon: { PanelSpeakerIcon(muted: true) }
        }.panelControl(.playback)
        let resume = Button("Resume", systemImage: "play.fill") {}.panelControl(.playback)
        for size in [NSHostingView(rootView: audio).fittingSize, NSHostingView(rootView: resume).fittingSize] {
            XCTAssertEqual(size.height, expected.height)
            XCTAssertLessThanOrEqual(size.width, 112, "Leave room for More and both gaps in the 328 pt row")
        }
        let menuSize = CGSize(width: 48, height: 32)
        let menu = Menu("Library", systemImage: "square.grid.2x2") { Button("Command") {} }.panelActionMenu()
        XCTAssertEqual(NSHostingView(rootView: menu).fittingSize, menuSize)
        XCTAssertEqual(NSHostingView(rootView: menu.disabled(true)).fittingSize, menuSize)
        let open = Button("Open Keira") {}.panelControl(.open)
        XCTAssertEqual(NSHostingView(rootView: open).fittingSize.height, expected.height)
        let quit = Button("Quit Keira", systemImage: "power") {}.panelControl(.footerIcon)
        XCTAssertEqual(NSHostingView(rootView: quit).fittingSize, expected)
        let showAll = Button("Show All") {}.buttonStyle(.borderless).fixedSize()
        let hover = showAll.controlHoverHighlight(in: .rect(cornerRadius: 6).inset(by: -3))
        XCTAssertEqual(NSHostingView(rootView: hover).fittingSize, NSHostingView(rootView: showAll).fittingSize)
    }

    @MainActor
    func testMuteKeepsSpeakerBodyAligned() throws {
        // The first opaque pixel on the centerline is the back of the
        // speaker in both glyphs. The slash and waves are farther right.
        func speakerEdge(muted: Bool, scale: CGFloat) throws -> Int {
            let renderer = ImageRenderer(content: PanelSpeakerIcon(muted: muted)
                .frame(width: 18, height: 18).environment(\.displayScale, scale))
            renderer.scale = scale
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            return try XCTUnwrap((0..<bitmap.pixelsWide).first {
                (bitmap.colorAt(x: $0, y: bitmap.pixelsHigh / 2)?.alphaComponent ?? 0) > 0.5
            })
        }
        for scale: CGFloat in [1, 2, 4] {
            XCTAssertEqual(try speakerEdge(muted: true, scale: scale),
                           try speakerEdge(muted: false, scale: scale), "Speaker moved at \(scale)x")
        }
    }

    func testAutomaticPauseOffersForcePlayOnlyWhenPermitted() {
        let automatic = MenuPlaybackControl.automatic
        XCTAssertEqual(automatic.primaryAction(canForcePlay: true), .forcePlay)
        XCTAssertEqual(automatic.primaryAction(canForcePlay: true).title, "Resume")
        XCTAssertEqual(automatic.primaryAction(canForcePlay: true).symbol, "play.fill")
        XCTAssertTrue(automatic.primaryAction(canForcePlay: true).isEnabled)
        XCTAssertEqual(automatic.primaryAction(canForcePlay: false).title, "Resume")
        XCTAssertFalse(automatic.primaryAction(canForcePlay: false).isEnabled)
        for control: MenuPlaybackControl in [.idle, .stopped, .starting, .playing, .manual] {
            XCTAssertEqual(control.primaryAction(canForcePlay: true), .control(control))
        }
    }

    @MainActor
    func testIdleMenuMuteCannotChangePlaybackDefaults() throws {
        try withMenuStore { store, _, _ in
            store.settings.muteAudio = true
            XCTAssertNil(store.appliedProjectID)
            XCTAssertFalse(store.menuMuteBinding.wrappedValue)
            store.menuMuteBinding.wrappedValue = false
            XCTAssertTrue(store.settings.muteAudio)
        }
    }

    @MainActor
    func testSingleUnsubscribeWarnsAboutFilesAndHasSafeKeyboardDefaults() {
        let alert = SteamWorkshopSubscriptionMenuState.unsubscribeAlert(title: "City Lights")
        XCTAssertTrue(alert.messageText.contains("City Lights"))
        XCTAssertTrue(alert.informativeText.contains("downloaded files"))
        XCTAssertEqual(alert.buttons.map(\.title), ["Cancel", "Unsubscribe"])
        XCTAssertEqual(alert.buttons.first?.keyEquivalent, "\u{1b}")
        XCTAssertEqual(alert.buttons.last?.keyEquivalent, "")
        XCTAssertEqual(alert.buttons.last?.hasDestructiveAction, true)
    }

    @MainActor
    func testProfileNameFeedbackUsesTheSaveAndRenameRules() throws {
        try withMenuStore { store, _, _ in
            let desk = try XCTUnwrap(store.saveDisplayProfile(named: "Büro"))
            let other = try XCTUnwrap(store.saveDisplayProfile(named: "Travel"))
            XCTAssertTrue(store.hasDisplayProfile(named: "  BURO "))
            XCTAssertFalse(store.hasDisplayProfile(named: "  BURO ", excluding: desk))
            XCTAssertTrue(store.hasDisplayProfile(named: "  BURO ", excluding: other))
            XCTAssertNil(store.saveDisplayProfile(named: "  BURO "))
            XCTAssertFalse(store.renameDisplayProfile(id: other, to: "  BURO "))
            XCTAssertTrue(store.renameDisplayProfile(id: desk, to: "  BURO "))
            XCTAssertEqual(store.displayProfiles.map(\.name), ["BURO", "Travel"])
        }
    }

    func testMenuPlaybackStatusDistinguishesAutomaticPausesAndTemporaryOverrides() {
        XCTAssertEqual(MenuPlaybackControl.playing.title, "Pause")
        XCTAssertEqual(MenuPlaybackControl.playing.status(action: .play, reason: .normalPlayback, forced: false), "Playing")
        XCTAssertEqual(MenuPlaybackControl.playing.status(action: .play, reason: .normalPlayback, forced: true),
                       "Playing until the rule ends")
        XCTAssertEqual(MenuPlaybackControl.manual.status(action: .pause, reason: .manualPause, forced: false), "Paused")
        XCTAssertEqual(MenuPlaybackControl.automatic.status(action: .pause, reason: .visibleApplication, forced: false),
                       "Paused for another app")
        XCTAssertEqual(MenuPlaybackControl.automatic.status(action: .stopAndRelease, reason: .batteryPower, forced: false),
                       "Paused on battery")
        XCTAssertEqual(MenuPlaybackControl.playing.status(action: .mute, reason: .applicationAudio, forced: false),
                       "Muted for other audio")
    }

    func testPauseControlDistinguishesRulesFromUserIntent() {
        func control(_ action: PlaybackPolicyAction, manual: Bool = false) -> MenuPlaybackControl {
            MenuPlaybackControl(hasWallpaper: true, loading: false, manuallyPaused: manual, action: action)
        }
        XCTAssertEqual(MenuPlaybackControl.stopped.title, "Play")
        XCTAssertTrue(MenuPlaybackControl.stopped.canToggle)
        XCTAssertEqual(control(.play), .playing)
        XCTAssertEqual(control(.mute), .playing)
        XCTAssertEqual(control(.pause), .automatic)
        XCTAssertEqual(control(.stopAndRelease), .automatic)
        XCTAssertEqual(control(.pause).title, "Resume")
        XCTAssertEqual(control(.pause, manual: true), .manual)
        XCTAssertEqual(control(.pause, manual: true).title, "Resume")
        XCTAssertFalse(MenuPlaybackControl(hasWallpaper: false, loading: false,
                                          manuallyPaused: false, action: .play).canToggle)
        XCTAssertFalse(MenuPlaybackControl(hasWallpaper: true, loading: true,
                                          manuallyPaused: false, action: .play).canToggle)
    }

    @MainActor
    func testForcePlayClearsOnRuleEndStopAndManualPause() {
        let covered = OSAllocatedUnfairLock(initialState: true)
        let monitor = PlaybackPolicyMonitor(
            preferences: PlaybackPreferences(visibleApplicationBehavior: .pause,
                                            batteryPowerBehavior: .keepRunning,
                                            lowPowerModeBehavior: .keepRunning),
            applicationSnapshotProvider: {
                .init(ruleState: .init(), isFrontmostApplicationFullscreen: false,
                      displayCoverages: [.init(displayID: 1, displayName: "Test",
                                               coveredFraction: covered.withLock { $0 ? 1 : 0 })])
            }, audioActivityProvider: { false })
        monitor.refresh()
        XCTAssertEqual(monitor.decision.action, .pause)
        monitor.setForcePlay(true)
        monitor.refresh()
        XCTAssertTrue(monitor.decision.isForced)
        XCTAssertEqual(monitor.decision.action(forDisplayID: 1), .play)
        monitor.setForcePlay(false)
        XCTAssertEqual(monitor.decision.action, .pause)
        monitor.setForcePlay(true)
        covered.withLock { $0 = false }
        monitor.refresh()
        XCTAssertFalse(monitor.decision.isForced)
        covered.withLock { $0 = true }
        monitor.refresh()
        XCTAssertEqual(monitor.decision.action, .pause)
        monitor.setForcePlay(true)
        monitor.setManuallyPaused(true)
        XCTAssertEqual(monitor.decision.reason, .manualPause)
        monitor.setForcePlay(true)
        XCTAssertFalse(monitor.decision.isForced)
        monitor.setManuallyPaused(false)
        monitor.setForcePlay(true)
        monitor.stop()
        XCTAssertFalse(monitor.decision.isForced)
        monitor.setForcePlay(true)
        monitor.setScreenLocked(true)
        XCTAssertFalse(monitor.decision.isForced)
        XCTAssertFalse(monitor.decision.canForcePlay)
    }

    func testMenuTitlesStayOnOneLineAndPreserveComposedCharacters() {
        XCTAssertEqual(MenuTitle.compact("   First\n\tSecond  "), "First Second")
        XCTAssertEqual(MenuTitle.compact("  "), "Untitled")
        let title = String(repeating: "👩🏽‍💻", count: 31)
        XCTAssertEqual(MenuTitle.compact(title), String(title.prefix(29)) + "…")
    }

    @MainActor
    func testRepeatedPlaybackPollsDoNotInvalidateOpenMenuContent() throws {
        var visible = false
        try withMenuStore(snapshot: {
            visible.toggle()
            return ApplicationPlaybackSnapshot(ruleState: .init(), isAnyOtherApplicationVisible: visible,
                                               isFrontmostApplicationFullscreen: false)
        }) { store, _, _ in
            let panel = MenuBarView(store: store, navigation: MenuNavigation())
            store.refreshPlaybackCoverageForSettings()
            let invalidated = OSAllocatedUnfairLock(initialState: false)
            withObservationTracking {
                _ = panel.body
                _ = PlaylistMenuActions(store: store).body
            } onChange: {
                invalidated.withLock { $0 = true }
            }
            for _ in 0..<8 {
                let previous = store.playbackDecision.isAnotherApplicationVisible
                store.refreshPlaybackCoverageForSettings()
                XCTAssertNotEqual(store.playbackDecision.isAnotherApplicationVisible, previous)
            }
            XCTAssertFalse(invalidated.withLock { $0 }, "Playback polling invalidated the panel or its playlist menu")
        }
    }

    @MainActor
    func testMenuMutePersistsAndStopCancelsRotationWithoutSettingsWindow() throws {
        try withMenuStore { store, defaults, playlists in
            let playlist = try XCTUnwrap(store.activePlaylist)
            let muted = store.settings.muteAudio
            store.wallpaperMuteBinding.wrappedValue = !muted
            XCTAssertEqual(UserSettings(defaults: defaults).muteAudio, !muted)
            XCTAssertEqual(store.activePlaylistID, playlist.id)
            store.clearWallpaper()
            XCTAssertEqual(store.menuControl, .idle)
            XCTAssertFalse(store.canStopPlayback)
            store.performMenuPlaybackAction()
            XCTAssertNil(store.appliedProjectID)
            XCTAssertNil(store.activePlaylistID)
            XCTAssertNil(try playlists.load().activePlaylistID)
            XCTAssertEqual(store.playlists, [playlist])
        }
    }

    @MainActor
    func testRemovedWorkshopSelectionSurvivesReconciliationUntilAnotherSelection() throws {
        try withMenuStore { store, _, _ in
            let project = WallpaperProject(id: "456", directoryURL: URL(fileURLWithPath: "/fixture"),
                                           title: "Removed", kind: .image, workshopID: "456",
                                           contentRating: .everyone)
            store.selectedProjectID = project.id
            store.retainWorkshopSelection(project)
            store.ensureVisibleProjectIsSelected()
            XCTAssertEqual(store.selectedProjectID, project.id)
            XCTAssertEqual(store.removedWorkshopSelection, project)
            XCTAssertNil(store.selectedProject, "A deleted installation must never be offered for playback")

            store.selectedProjectID = "other"
            XCTAssertNil(store.removedWorkshopSelection)
            store.retainWorkshopSelection(project)
            XCTAssertNil(store.removedWorkshopSelection, "An old request must not replace a newer selection")
            store.selectedProjectID = project.id
            XCTAssertNil(store.removedWorkshopSelection)
        }
    }

    @MainActor
    func testRemovedWorkshopSelectionRespectsContentSafetyAndFailedUnsubscribe() throws {
        try withMenuStore { store, _, _ in
            let project = WallpaperProject(id: "456", directoryURL: URL(fileURLWithPath: "/fixture"),
                                           title: "Restricted", kind: .image, workshopID: "456",
                                           contentRating: .mature)
            store.selectedProjectID = project.id
            store.settings.showsMatureContent = true
            store.retainWorkshopSelection(project)
            XCTAssertEqual(store.removedWorkshopSelection, project)
            store.settings.showsMatureContent = false
            XCTAssertNil(store.removedWorkshopSelection)
            store.settings.showsMatureContent = true
            store.releaseWorkshopSelection("456")
            XCTAssertNil(store.removedWorkshopSelection)
        }
    }

    @MainActor
    func testBulkUnsubscribeFiltersAndRetriesOnlyFailures() async throws {
        var fixture: WallpaperStore?
        try withMenuStore { store, _, _ in fixture = store }
        let library = try XCTUnwrap(fixture)
        let session = SteamWorkshopSubscriptionMenuState()
        let ids = ["12", "12", "invalid", "0", "23", "34", "45"]
        let ledger: Set<String> = ["12", "23", "34"]
        let targets = session.unsubscribeTargets(ids, subscribed: ledger)
        XCTAssertEqual(targets, ["12", "23", "34"])
        var sent: [String] = []
        await session.unsubscribe(targets, library: library, isCurrentSession: { true }) { id in
            XCTAssertTrue(session.unsubscribeTargets(ids, subscribed: ledger).isEmpty)
            sent.append(id)
            if id == "23" { throw SteamWorkshopAPIError.server(statusCode: 500) }
        }
        XCTAssertEqual(sent, targets)
        XCTAssertEqual(library.notice?.style, .warning)
        XCTAssertNotNil(session.errors["23"])
        XCTAssertTrue(session.changingItemIDs.isEmpty)
        XCTAssertEqual(session.unsubscribeTargets(ids, subscribed: ledger), ["23"])
        await session.unsubscribe(targets, library: library, isCurrentSession: { true }) { sent.append($0) }
        XCTAssertEqual(sent, targets + ["23"])
        XCTAssertTrue(session.errors.isEmpty)
        XCTAssertTrue(session.unsubscribeTargets(ids, subscribed: ledger).isEmpty)
        XCTAssertEqual(library.notice?.style, .success)
    }

    @MainActor
    func testBulkUnsubscribeStopsOnAccountChangeOrRateLimit() async throws {
        var fixture: WallpaperStore?
        try withMenuStore { store, _, _ in fixture = store }
        let library = try XCTUnwrap(fixture)
        for rateLimited in [true, false] {
            let session = SteamWorkshopSubscriptionMenuState()
            var sent: [String] = []
            await session.unsubscribe(["12", "23"], library: library, isCurrentSession: { sent.isEmpty }) { id in
                sent.append(id)
                if rateLimited { throw SteamWorkshopAPIError.rateLimited }
            }
            XCTAssertEqual(sent, ["12"])
            XCTAssertTrue(session.changingItemIDs.isEmpty)
            XCTAssertNil(session.overrides["23"])
            XCTAssertEqual(library.notice?.style, .warning)
        }
    }

    @MainActor
    private func withMenuStore(
        snapshot: @escaping PlaybackPolicyMonitor.ApplicationSnapshotProvider = { .empty },
        _ test: (WallpaperStore, UserDefaults, PlaylistPersistence) throws -> Void
    ) throws {
        try withTemporaryDirectory { root in
            let suite = "Keira.MenuTests.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let playlists = PlaylistPersistence(fileURL: root.appendingPathComponent("playlists.json"))
            let playlist = WallpaperPlaylist(name: "Evening", items: [.init(wallpaperID: "one")])
            try playlists.save(.init(playlists: [playlist], activePlaylistID: playlist.id))
            let store = WallpaperStore(
                settings: UserSettings(defaults: defaults),
                screenSaverHandoff: ScreenSaverHandoffWriter(fileURL: root.appendingPathComponent("handoff.json")),
                playbackMonitor: PlaybackPolicyMonitor(applicationSnapshotProvider: snapshot,
                                                       audioActivityProvider: { false }),
                startsAutomatically: false,
                propertyPersistence: WallpaperPropertyPersistence(fileURL: root.appendingPathComponent("properties.json")),
                presentationPersistence: WallpaperPresentationPersistence(fileURL: root.appendingPathComponent("presentation.json")),
                applicationRulesPersistence: ApplicationRulesPersistence(fileURL: root.appendingPathComponent("rules.json")),
                favoritesPersistence: WallpaperFavoritesPersistence(fileURL: root.appendingPathComponent("favorites.json")),
                hiddenPersistence: WallpaperHiddenPersistence(fileURL: root.appendingPathComponent("hidden.json")),
                playlistPersistence: playlists
            )
            try test(store, defaults, playlists)
        }
    }
}
