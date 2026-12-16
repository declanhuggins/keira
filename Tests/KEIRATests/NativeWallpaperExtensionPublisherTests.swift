import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import KEIRA

final class NativeWallpaperExtensionPublisherTests: XCTestCase {
    func testOnlyLegacySceneSurfacesReceiveAlreadyFramedPixels() {
        let crop = WallpaperPresentation(scaling: .free, horizontalPosition: 1, verticalPosition: -1,
                                         zoom: 1.75, isFlippedHorizontally: true, imageFilter: .inkPrint,
                                         imageFilterStrength: 0.6, brightness: 0.25)
        func metadata(_ kind: String, legacy: Bool) -> WallpaperPresentation {
            NativeWallpaperExtensionPublisher.compositorPresentation(
                crop, kind: kind, framedScenePixels: legacy
            )
        }
        XCTAssertEqual(metadata("scene", legacy: true),
                       .init(scaling: .free, imageFilter: .inkPrint, imageFilterStrength: 0.6, brightness: 0.25))
        XCTAssertEqual(metadata("scene", legacy: false), crop)
        XCTAssertEqual(metadata("video", legacy: true), crop)
        XCTAssertEqual(metadata("image", legacy: true), crop)
    }

    func testNativeMetadataCarriesAndClearsTheSelectedFilter() throws {
        typealias Metadata = NativeWallpaperExtensionPublisher.EntryMetadata
        var entry = Metadata(id: "id", name: "name", filename: "still.png", kind: "image",
                             duration: 0, fps: 0, resolution: .zero, dateAdded: .distantPast, scaling: "fill")
        let original = entry
        entry.applyPresentation(.init(imageFilter: .hybridThermal, imageFilterStrength: 0.37))
        let saved = try JSONDecoder().decode(Metadata.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(saved.imageFilter, WallpaperImageFilter.hybridThermal.rawValue)
        XCTAssertEqual(saved.imageFilterStrength, 0.37)
        entry.applyPresentation(nil)
        XCTAssertEqual(entry, original)
    }

    func testRegistrationOutputRequiresTheCanonicalExtensionPath() {
        let extensionURL = URL(
            fileURLWithPath: "/Users/test/Library/Application Support/Keira/KeiraWallpaperProvider.app/Contents/Extensions/KeiraWallpaperExtension.appex"
        )
        let output = """
        +    com.keiraengine.keira.wallpaper-extension((null))
                    Path = /Users/test/Library/Application Support/Keira/KeiraWallpaperProvider.app/Contents/Extensions/KeiraWallpaperExtension.appex
                    UUID = AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE
        """

        XCTAssertTrue(NativeWallpaperExtensionPublisher.registrationOutput(
            output,
            containsExtensionAt: extensionURL
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.registrationOutput(
            output,
            containsExtensionAt: URL(fileURLWithPath: "/Applications/KEIRAWallpaperProvider.app/Contents/Extensions/KEIRAWallpaperExtension.appex")
        ))
    }

    func testRegistrationOutputRejectsCanonicalPathWhenDuplicateCopyExists() {
        let extensionURL = URL(
            fileURLWithPath: "/Users/test/Library/Application Support/Keira/KeiraWallpaperProvider.app/Contents/Extensions/KeiraWallpaperExtension.appex"
        )
        let output = """
        +    com.keiraengine.keira.wallpaper-extension((null))
                    Path = /Applications/KEIRAWallpaperProvider.app/Contents/Extensions/KEIRAWallpaperExtension.appex
                    UUID = 11111111-2222-3333-4444-555555555555
        +    com.keiraengine.keira.wallpaper-extension((null))
                    Path = /Users/test/Library/Application Support/Keira/KeiraWallpaperProvider.app/Contents/Extensions/KeiraWallpaperExtension.appex
                    UUID = AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE
        """

        XCTAssertEqual(NativeWallpaperExtensionPublisher.registeredExtensionPaths(in: output), [
            "/Applications/KEIRAWallpaperProvider.app/Contents/Extensions/KEIRAWallpaperExtension.appex",
            extensionURL.path,
        ])
        XCTAssertFalse(NativeWallpaperExtensionPublisher.registrationOutput(
            output,
            containsExtensionAt: extensionURL
        ))
    }

    func testOnlyEmbeddedProviderExecutableIsCurrentExtension() {
        let containingAppURL = URL(fileURLWithPath: "/Users/test/Library/Application Support/Keira/KeiraWallpaperProvider.app")
        XCTAssertTrue(NativeWallpaperExtensionPublisher.isCanonicalExtensionExecutablePath(
            "/Users/test/Library/Application Support/Keira/KeiraWallpaperProvider.app/Contents/Extensions/KeiraWallpaperExtension.appex/Contents/MacOS/KeiraWallpaperExtension",
            containingAppURL: containingAppURL
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.isCanonicalExtensionExecutablePath(
            "/Applications/KEIRAWallpaperProvider.app/Contents/Extensions/KEIRAWallpaperExtension.appex/Contents/MacOS/KEIRAWallpaperExtension",
            containingAppURL: containingAppURL
        ))
    }

    func testActiveProviderCheckIgnoresHistoricalDisplays() {
        let activeID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        let staleID = "11111111-2222-3333-4444-555555555555"
        let store: [String: Any] = [
            "Displays": [
                activeID: desktopRecord(provider: "com.apple.wallpaper.choice.image"),
                staleID: desktopRecord(provider: NativeWallpaperExtensionPublisher.extensionBundleIdentifier),
            ],
        ]

        XCTAssertFalse(NativeWallpaperExtensionPublisher.containsActiveExtensionProvider(
            store,
            activeDisplayIDs: [activeID]
        ))
    }

    func testActiveProviderCheckAcceptsCurrentSpace() {
        let activeID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        let store: [String: Any] = [
            "Spaces": [
                "": ["Displays": [activeID: desktopRecord(provider: NativeWallpaperExtensionPublisher.extensionBundleIdentifier)]],
            ],
        ]

        XCTAssertTrue(NativeWallpaperExtensionPublisher.containsActiveExtensionProvider(
            store,
            activeDisplayIDs: [activeID]
        ))
    }

    func testReadyFallbackAcceptsRootProviderWhenDisplayUUIDDrifts() {
        let staleOSIdentifier = "OLD-DISPLAY-ID"
        let currentNSScreenIdentifier = "NEW-DISPLAY-ID"
        let store: [String: Any] = [
            "Displays": [
                staleOSIdentifier: desktopRecord(
                    provider: NativeWallpaperExtensionPublisher.extensionBundleIdentifier
                ),
            ],
            "Spaces": [
                "": [
                    "Displays": [
                        currentNSScreenIdentifier: desktopRecord(
                            provider: "com.apple.wallpaper.choice.image"
                        ),
                    ],
                ],
            ],
        ]

        XCTAssertFalse(NativeWallpaperExtensionPublisher.containsActiveExtensionProvider(
            store,
            activeDisplayIDs: [currentNSScreenIdentifier]
        ))
        XCTAssertTrue(
            NativeWallpaperExtensionPublisher.containsCurrentOrRootExtensionProvider(store)
        )
    }

    func testReadyFallbackIgnoresProviderFoundOnlyInHistoricalNamedSpace() {
        let store: [String: Any] = [
            "Spaces": [
                "historical-space": [
                    "Displays": [
                        "OLD": desktopRecord(
                            provider: NativeWallpaperExtensionPublisher.extensionBundleIdentifier
                        ),
                    ],
                ],
            ],
        ]

        XCTAssertFalse(
            NativeWallpaperExtensionPublisher.containsCurrentOrRootExtensionProvider(store)
        )
    }

    func testReadyFallbackAcceptsPairedCurrentSpaceDefault() {
        let entryID = "AAAAAAAA-BBBB-5CCC-8DDD-EEEEEEEEEEEE"
        let store: [String: Any] = [
            "Spaces": [
                "": [
                    "Default": pairedRecord(
                        provider: NativeWallpaperExtensionPublisher.extensionBundleIdentifier,
                        entryID: entryID
                    ),
                ],
            ],
        ]

        XCTAssertTrue(
            NativeWallpaperExtensionPublisher.containsCurrentOrRootExtensionProviderPair(
                store,
                entryID: entryID
            )
        )
    }

    func testDesktopAndIdlePersistenceAreDetectedIndependently() {
        let store: [String: Any] = [
            "SystemDefault": [
                "Desktop": selectionRecord(
                    provider: "com.apple.wallpaper.choice.image",
                    entryID: nil
                ),
                "Idle": selectionRecord(
                    provider: NativeWallpaperExtensionPublisher.extensionBundleIdentifier,
                    entryID: "AAAAAAAA-BBBB-5CCC-8DDD-EEEEEEEEEEEE"
                ),
            ],
        ]

        XCTAssertFalse(
            NativeWallpaperExtensionPublisher.containsCurrentOrRootExtensionProvider(store)
        )
        XCTAssertTrue(
            NativeWallpaperExtensionPublisher.containsCurrentOrRootIdleExtensionProvider(store)
        )
        XCTAssertFalse(
            NativeWallpaperExtensionPublisher.containsCurrentOrRootExtensionProviderPair(store)
        )
    }

    func testReadinessRequiresCoherentPairAndExactCurrentLiveness() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let publishedEntryID = "AAAAAAAA-BBBB-5CCC-8DDD-EEEEEEEEEEEE"
        let stableSystemChoiceID = "11111111-2222-5333-8444-555555555555"
        let pairedStore: [String: Any] = [
            "Displays": [
                "ACTIVE": pairedRecord(
                    provider: NativeWallpaperExtensionPublisher.extensionBundleIdentifier,
                    entryID: stableSystemChoiceID
                ),
            ],
        ]
        let liveness = try nativeHostLivenessData(
            updatedAt: now,
            activeContextCount: 1,
            activeEntryIDs: [publishedEntryID],
            activeNonPreviewEntryIDs: [publishedEntryID],
            hostedScenes: []
        )

        XCTAssertTrue(NativeWallpaperExtensionPublisher.integrationIsReady(
            storeValue: pairedStore,
            publishedSelectionEntryID: publishedEntryID,
            livenessData: liveness,
            now: now,
            processIsCurrentExtension: { $0 == 4321 }
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.integrationIsReady(
            storeValue: pairedStore,
            publishedSelectionEntryID: publishedEntryID,
            livenessData: nil,
            now: now,
            processIsCurrentExtension: { _ in true }
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.integrationIsReady(
            storeValue: pairedStore,
            publishedSelectionEntryID: publishedEntryID,
            livenessData: liveness,
            now: now,
            processIsCurrentExtension: { _ in false }
        ))
    }

    func testReadinessRejectsDesktopOnlyAndSplitProviderRecords() throws {
        let entryID = "AAAAAAAA-BBBB-5CCC-8DDD-EEEEEEEEEEEE"
        let desktopOnlyStore: [String: Any] = [
            "Displays": [
                "ACTIVE": desktopRecord(
                    provider: NativeWallpaperExtensionPublisher.extensionBundleIdentifier,
                    entryID: entryID
                ),
            ],
        ]
        let splitStore: [String: Any] = [
            "Displays": [
                "STALE-DESKTOP": [
                    "Desktop": selectionRecord(
                        provider: NativeWallpaperExtensionPublisher.extensionBundleIdentifier,
                        entryID: entryID
                    ),
                    "Idle": selectionRecord(provider: "com.apple.idle", entryID: nil),
                ],
                "STALE-IDLE": [
                    "Desktop": selectionRecord(provider: "com.apple.desktop", entryID: nil),
                    "Idle": selectionRecord(
                        provider: NativeWallpaperExtensionPublisher.extensionBundleIdentifier,
                        entryID: entryID
                    ),
                ],
            ],
        ]

        XCTAssertFalse(
            NativeWallpaperExtensionPublisher.containsCurrentOrRootExtensionProviderPair(
                desktopOnlyStore
            )
        )
        XCTAssertFalse(
            NativeWallpaperExtensionPublisher.containsCurrentOrRootExtensionProviderPair(
                splitStore
            )
        )
    }

    func testDesktopReadinessDoesNotRequireNativeIdleProvider() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let entryID = "AAAAAAAA-BBBB-5CCC-8DDD-EEEEEEEEEEEE"
        let store: [String: Any] = [
            "SystemDefault": [
                "Desktop": selectionRecord(
                    provider: NativeWallpaperExtensionPublisher.extensionBundleIdentifier,
                    entryID: entryID
                ),
                "Idle": selectionRecord(
                    provider: KEIRAScreenSaverSelection.screenSaverProviderIdentifier,
                    entryID: nil
                ),
            ],
        ]
        let liveness = try nativeHostLivenessData(
            updatedAt: now,
            activeContextCount: 1,
            activeEntryIDs: [entryID],
            activeNonPreviewEntryIDs: [entryID],
            hostedScenes: []
        )

        XCTAssertTrue(NativeWallpaperExtensionPublisher.desktopIntegrationIsReady(
            storeValue: store,
            publishedSelectionEntryID: entryID,
            livenessData: liveness,
            now: now,
            processIsCurrentExtension: { $0 == 4321 }
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.integrationIsReady(
            storeValue: store,
            publishedSelectionEntryID: entryID,
            livenessData: liveness,
            now: now,
            processIsCurrentExtension: { $0 == 4321 }
        ))
    }

    func testPersistedSelectionDoesNotRequestSetupWhileHostReacquires() {
        typealias Publisher = NativeWallpaperExtensionPublisher
        let provider = Publisher.extensionBundleIdentifier
        let image = "com.apple.wallpaper.choice.image"
        for record in [
            pairedRecord(provider: provider),
            desktopRecord(provider: provider),
            ["Desktop": selectionRecord(provider: image, entryID: nil),
             "Idle": selectionRecord(provider: provider, entryID: nil)],
        ] {
            let store = ["Displays": ["ACTIVE": record]]
            XCTAssertEqual(Publisher.activationWithoutLiveHost(in: store), .selected)
        }
        XCTAssertEqual(Publisher.activationWithoutLiveHost(in: nil), .unconfirmed)
        XCTAssertEqual(Publisher.activationWithoutLiveHost(in: [:]), .unconfirmed)
        XCTAssertEqual(Publisher.activationWithoutLiveHost(in: [
            "Displays": ["ACTIVE": desktopRecord(provider: image)],
            "Spaces": ["old": ["Default": pairedRecord(provider: provider)]],
        ]), .activationRequired)
    }

    func testPublishedSelectionMustBeValidAndReferenceAvailableEntry() throws {
        let entryID = "AAAAAAAA-BBBB-5CCC-8DDD-EEEEEEEEEEEE"
        let data = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1,
            "entryID": entryID,
            "updatedAt": 123.0,
        ])

        XCTAssertEqual(
            NativeWallpaperExtensionPublisher.validPublishedSelectionEntryID(
                data: data,
                availableEntryIDs: [entryID]
            ),
            entryID
        )
        XCTAssertNil(
            NativeWallpaperExtensionPublisher.validPublishedSelectionEntryID(
                data: data,
                availableEntryIDs: []
            )
        )
    }

    func testNativeHostRoutingRequiresCurrentProcessContextAndExactEntry() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let entryID = "AAAAAAAA-BBBB-5CCC-8DDD-EEEEEEEEEEEE"
        let data = try nativeHostLivenessData(
            updatedAt: now,
            activeContextCount: 1,
            activeEntryIDs: [entryID],
            hostedScenes: []
        )

        XCTAssertTrue(NativeWallpaperExtensionPublisher.nativeHostCanPresent(
            entryID: entryID,
            livenessData: data,
            now: now,
            processIsCurrentExtension: { $0 == 4321 }
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.nativeHostCanPresent(
            entryID: "11111111-2222-5333-8444-555555555555",
            livenessData: data,
            now: now,
            processIsCurrentExtension: { _ in true }
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.nativeHostCanPresent(
            entryID: entryID,
            livenessData: data,
            now: now,
            processIsCurrentExtension: { _ in false }
        ))
    }

    func testNativeHostMediaAcknowledgementRequiresExactNonPreviewGeneration() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let entryID = "AAAAAAAA-BBBB-5CCC-8DDD-EEEEEEEEEEEE"
        let data = try nativeHostLivenessData(
            updatedAt: now,
            activeContextCount: 2,
            activeDesktopContextCount: 1,
            activeEntryIDs: [entryID],
            hostedMedia: [
                [
                    "entryID": entryID,
                    "filename": "wallpaper.NEW.mp4",
                    "isPreview": false,
                ],
                [
                    "entryID": entryID,
                    "filename": "wallpaper.PREVIEW.mp4",
                    "isPreview": true,
                ],
            ],
            hostedScenes: []
        )

        XCTAssertTrue(NativeWallpaperExtensionPublisher.nativeHostAcknowledgesMedia(
            entryID: entryID,
            filename: "wallpaper.NEW.mp4",
            livenessData: data,
            now: now,
            processIsCurrentExtension: { $0 == 4321 }
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.nativeHostAcknowledgesMedia(
            entryID: entryID,
            filename: "wallpaper.OLD.mp4",
            livenessData: data,
            now: now,
            processIsCurrentExtension: { _ in true }
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.nativeHostAcknowledgesMedia(
            entryID: entryID,
            filename: "wallpaper.PREVIEW.mp4",
            livenessData: data,
            now: now,
            processIsCurrentExtension: { _ in true }
        ))
    }

    func testLegacyLivenessBlocksOptimisticCleanupWithoutAcknowledgingMedia() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let entryID = "AAAAAAAA-BBBB-5CCC-8DDD-EEEEEEEEEEEE"
        let formatter = ISO8601DateFormatter()
        let legacyData = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1,
            "extensionPID": 4321,
            "updatedAt": formatter.string(from: now),
            "activeContextCount": 1,
            "activeEntryIDs": [entryID],
            "hostedScenes": [],
        ])

        XCTAssertTrue(NativeWallpaperExtensionPublisher.nativeHostHasAnyDesktopContext(
            livenessData: legacyData,
            now: now,
            processIsCurrentExtension: { $0 == 4321 }
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.nativeHostAcknowledgesMedia(
            entryID: entryID,
            filename: "wallpaper.NEW.mp4",
            livenessData: legacyData,
            now: now,
            processIsCurrentExtension: { $0 == 4321 }
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.nativeHostCanPresent(
            entryID: entryID,
            livenessData: legacyData,
            now: now,
            processIsCurrentExtension: { $0 == 4321 }
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.nativeHostHasAnyDesktopContext(
            livenessData: legacyData,
            now: now,
            processIsCurrentExtension: { _ in false }
        ))
    }

    func testNativeHostRoutingRejectsZeroContextsAndFutureReceipt() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let entryID = "AAAAAAAA-BBBB-5CCC-8DDD-EEEEEEEEEEEE"
        let zeroContextData = try nativeHostLivenessData(
            updatedAt: now,
            activeContextCount: 0,
            activeEntryIDs: [entryID],
            hostedScenes: []
        )
        let futureData = try nativeHostLivenessData(
            updatedAt: now.addingTimeInterval(301),
            activeContextCount: 1,
            activeEntryIDs: [entryID],
            hostedScenes: []
        )

        for data in [zeroContextData, futureData] {
            XCTAssertFalse(NativeWallpaperExtensionPublisher.nativeHostCanPresent(
                entryID: entryID,
                livenessData: data,
                now: now,
                processIsCurrentExtension: { _ in true }
            ))
        }
    }

    func testProviderDiscoveryAcceptsCurrentZeroContextProcess() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = try nativeHostLivenessData(
            updatedAt: now,
            activeContextCount: 0,
            activeDesktopContextCount: 0,
            activeEntryIDs: [],
            activeNonPreviewEntryIDs: [],
            hostedScenes: []
        )

        XCTAssertTrue(NativeWallpaperExtensionPublisher.providerProcessIsRunning(
            livenessData: data,
            now: now,
            processIsCurrentExtension: { $0 == 4321 }
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.providerProcessIsRunning(
            livenessData: data,
            now: now,
            processIsCurrentExtension: { _ in false }
        ))
    }

    func testPreviewEntryCannotBorrowAnotherEntrysDesktopLiveness() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let desktopEntryID = "AAAAAAAA-BBBB-5CCC-8DDD-EEEEEEEEEEEE"
        let previewEntryID = "11111111-2222-5333-8444-555555555555"
        let data = try nativeHostLivenessData(
            updatedAt: now,
            activeContextCount: 2,
            activeDesktopContextCount: 1,
            activeEntryIDs: [desktopEntryID, previewEntryID],
            activeNonPreviewEntryIDs: [desktopEntryID],
            hostedScenes: []
        )

        XCTAssertTrue(NativeWallpaperExtensionPublisher.nativeHostCanPresent(
            entryID: desktopEntryID,
            livenessData: data,
            now: now,
            processIsCurrentExtension: { $0 == 4321 }
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.nativeHostCanPresent(
            entryID: previewEntryID,
            livenessData: data,
            now: now,
            processIsCurrentExtension: { $0 == 4321 }
        ))
        XCTAssertTrue(NativeWallpaperExtensionPublisher.nativeHostHasAnyDesktopContext(
            livenessData: data,
            now: now,
            processIsCurrentExtension: { $0 == 4321 }
        ))
    }

    func testSceneAttachmentAcknowledgementRequiresExactSessionTuple() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let entryID = "AAAAAAAA-BBBB-5CCC-8DDD-EEEEEEEEEEEE"
        let data = try nativeHostLivenessData(
            updatedAt: now,
            activeContextCount: 1,
            activeEntryIDs: [entryID],
            hostedScenes: [[
                "entryID": entryID,
                "sessionToken": "session-token",
                "providerPID": 7654,
                "surfaceID": 42,
                "isPreview": false,
            ]]
        )

        XCTAssertTrue(NativeWallpaperExtensionPublisher.nativeHostAcknowledgesScene(
            entryID: entryID,
            sessionToken: "session-token",
            providerPID: 7654,
            livenessData: data,
            now: now,
            processIsCurrentExtension: { $0 == 4321 }
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.nativeHostAcknowledgesScene(
            entryID: entryID,
            sessionToken: "stale-token",
            providerPID: 7654,
            livenessData: data,
            now: now,
            processIsCurrentExtension: { _ in true }
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.nativeHostAcknowledgesScene(
            entryID: entryID,
            sessionToken: "session-token",
            providerPID: 9999,
            livenessData: data,
            now: now,
            processIsCurrentExtension: { _ in true }
        ))

        let previewOnlyData = try nativeHostLivenessData(
            updatedAt: now,
            activeContextCount: 1,
            activeDesktopContextCount: 0,
            activeEntryIDs: [entryID],
            hostedScenes: [[
                "entryID": entryID,
                "sessionToken": "session-token",
                "providerPID": 7654,
                "surfaceID": 42,
                "isPreview": true,
            ]]
        )
        XCTAssertFalse(NativeWallpaperExtensionPublisher.nativeHostAcknowledgesScene(
            entryID: entryID,
            sessionToken: "session-token",
            providerPID: 7654,
            livenessData: previewOnlyData,
            now: now,
            processIsCurrentExtension: { _ in true }
        ))
    }

    func testSceneFirstApplyPrepublishesOnlyWhenNativeEntryIsNotAlreadyLive() {
        XCTAssertTrue(NativeWallpaperExtensionPublisher.sceneRequiresPrepublication(
            syncScreenSaver: true,
            extensionIsAvailable: true,
            exactEntryHasLiveHost: false
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.sceneRequiresPrepublication(
            syncScreenSaver: true,
            extensionIsAvailable: true,
            exactEntryHasLiveHost: true
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.sceneRequiresPrepublication(
            syncScreenSaver: false,
            extensionIsAvailable: true,
            exactEntryHasLiveHost: false
        ))
        XCTAssertFalse(NativeWallpaperExtensionPublisher.sceneRequiresPrepublication(
            syncScreenSaver: true,
            extensionIsAvailable: false,
            exactEntryHasLiveHost: false
        ))
    }

    func testEveryNativeSceneRendererLaunchReceivesTheDeterministicEntry() {
        let expected = NativeWallpaperExtensionPublisher.entryID(for: "scene-project")

        XCTAssertEqual(
            NativeWallpaperExtensionPublisher.sceneSessionEntryID(
                projectID: "scene-project",
                syncScreenSaver: true,
                extensionIsAvailable: true
            ),
            expected
        )
        XCTAssertNil(NativeWallpaperExtensionPublisher.sceneSessionEntryID(
            projectID: "scene-project",
            syncScreenSaver: false,
            extensionIsAvailable: true
        ))
        XCTAssertNil(NativeWallpaperExtensionPublisher.sceneSessionEntryID(
            projectID: "scene-project",
            syncScreenSaver: true,
            extensionIsAvailable: false
        ))
    }

    func testSceneHostReadinessWaitRetriesUntilExactEntryIsLive() async throws {
        let probe = HostReadinessProbe(readyOnAttempt: 3)

        try await NativeWallpaperExtensionPublisher.waitUntilLiveHost(
            forEntryID: "scene-entry",
            attemptCount: 4,
            pollInterval: .zero,
            hasLiveHost: probe.check
        )

        XCTAssertEqual(probe.attemptCount, 3)
        XCTAssertEqual(probe.checkedEntryIDs, ["scene-entry", "scene-entry", "scene-entry"])
    }

    func testNativeHostReadinessWindowCoversObservedColdExtensionAcquisition() {
        XCTAssertEqual(
            NativeWallpaperExtensionPublisher.sceneHostReadinessPollIntervalMilliseconds,
            100
        )
        XCTAssertGreaterThanOrEqual(
            NativeWallpaperExtensionPublisher.sceneHostReadinessTimeoutMilliseconds,
            10_000
        )
    }

    func testFirstResultReturnsACompletedProbeBeforeItsDeadline() async throws {
        let result: Int? = try await NativeWallpaperExtensionPublisher.firstResult(
            before: .seconds(1)
        ) {
            42
        }

        XCTAssertEqual(result, 42)
    }

    func testFirstResultTimeoutDoesNotAwaitCancellationInsensitiveProbe() async throws {
        let startedAt = Date()
        let result: Bool? = try await NativeWallpaperExtensionPublisher.firstResult(
            before: .milliseconds(20)
        ) {
            // A checked continuation does not observe cancellation. Complete it
            // later so this specifically proves the timeout path does not join
            // the losing unstructured operation before returning.
            await withCheckedContinuation { continuation in
                Task.detached {
                    try? await Task.sleep(for: .seconds(1))
                    continuation.resume(returning: true)
                }
            }
        }

        XCTAssertNil(result)
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 0.5)
    }

    func testFirstResultPropagatesParentCancellationImmediately() async {
        let task = Task {
            try await NativeWallpaperExtensionPublisher.firstResult(
                before: .seconds(30)
            ) {
                await withCheckedContinuation { continuation in
                    Task.detached {
                        try? await Task.sleep(for: .seconds(1))
                        continuation.resume(returning: true)
                    }
                }
            }
        }
        await Task.yield()
        let startedAt = Date()
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("A cancelled first-result race unexpectedly succeeded")
        } catch is CancellationError {
            XCTAssertLessThan(Date().timeIntervalSince(startedAt), 0.5)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testChildProcessDeadlineReturnsAndRequestsNormalTermination() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["10"]
        let startedAt = Date()

        let status = try await NativeWallpaperExtensionPublisher.runChildProcess(
            process,
            timeout: .milliseconds(20)
        )

        XCTAssertNil(status)
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 0.5)
        for _ in 0..<50 where process.isRunning {
            try await Task.sleep(for: .milliseconds(10))
        }
        if process.isRunning {
            process.terminate()
        }
        XCTAssertFalse(process.isRunning, "The timed-out Keira child ignored normal termination")
    }

    func testSceneHostReadinessWaitTimesOutWithoutAHost() async {
        let probe = HostReadinessProbe(readyOnAttempt: .max)

        do {
            try await NativeWallpaperExtensionPublisher.waitUntilLiveHost(
                forEntryID: "scene-entry",
                attemptCount: 2,
                pollInterval: .zero,
                hasLiveHost: probe.check
            )
            XCTFail("A missing native host unexpectedly became ready")
        } catch let error as NativeWallpaperExtensionPublisher.PublisherError {
            guard case .sceneHostReadinessTimedOut = error else {
                return XCTFail("Unexpected publisher error: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(probe.attemptCount, 2)
    }

    func testProductionPathNeverMutatesOrPrivatelySelectsWallpaperStore() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let repositoryRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let publisherSource = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "Sources/KEIRA/Services/NativeWallpaperExtensionPublisher.swift"
            ),
            encoding: .utf8
        )

        XCTAssertFalse(publisherSource.contains("write(to: storeURL"))
        XCTAssertFalse(publisherSource.contains("WallpaperSettingsManager"))
        XCTAssertFalse(publisherSource.contains("updateDesktopWallpaperUserSettings"))
        XCTAssertFalse(publisherSource.contains("updateIdleWallpaperUserSettings"))
        XCTAssertFalse(publisherSource.contains("KEIRAWallpaperStoreSynchronizer"))
        XCTAssertFalse(publisherSource.contains("restartWallpaperAgent"))
        XCTAssertTrue(publisherSource.contains("case activationRequired"))
        XCTAssertTrue(publisherSource.contains("case selected"))

        let buildScript = try String(
            contentsOf: repositoryRoot.appendingPathComponent("script/build_and_run.sh"),
            encoding: .utf8
        )
        XCTAssertFalse(buildScript.contains("pkill -x"))
        XCTAssertFalse(buildScript.contains("build_wallpaper_store_synchronizer"))
        XCTAssertFalse(buildScript.contains("KEIRAWallpaperStoreSynchronizer"))
        XCTAssertTrue(buildScript.contains("Refusing to replace a live wallpaper graphics process"))

        let runtimeManagerSource = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "Sources/KEIRA/Services/SceneRuntimeManager.swift"
            ),
            encoding: .utf8
        )
        XCTAssertFalse(runtimeManagerSource.contains("Darwin.kill(runningProcess.processIdentifier, SIGKILL)"))
        XCTAssertTrue(runtimeManagerSource.contains("providerTerminationTimedOut"))

        let settingsProviderSource = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "NativeWallpaperExtension/Sources/SettingsProvider.swift"
            ),
            encoding: .utf8
        )
        XCTAssertTrue(settingsProviderSource.contains("library.refreshActiveSelectionEntry()"))
        XCTAssertFalse(settingsProviderSource.contains("library.scan()"))
        XCTAssertTrue(settingsProviderSource.contains("items: [item]"))
        XCTAssertTrue(settingsProviderSource.contains("id: identifier"))
        XCTAssertTrue(settingsProviderSource.contains(#"let keiraCurrentChoiceIdentifier = "com.keiraengine.keira.current""#))
        XCTAssertTrue(settingsProviderSource.contains(#"localizedName: "Keira""#))
        XCTAssertTrue(settingsProviderSource.contains("disposability: .none"))
        XCTAssertTrue(settingsProviderSource.contains("files: [mediaURL]"))
        XCTAssertTrue(settingsProviderSource.contains("configuration: Data(entry.id.utf8)"))
        XCTAssertTrue(settingsProviderSource.contains("screenSaver: viewModel"))
        XCTAssertTrue(settingsProviderSource.contains(
            "GroupID(id: \"com.keiraengine.keira.live-wallpapers\")"
        ))
        XCTAssertFalse(settingsProviderSource.contains("screenSaver: nil"))
        let videoLibrarySource = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "NativeWallpaperExtension/Sources/VideoLibrary.swift"
            ),
            encoding: .utf8
        )
        XCTAssertTrue(videoLibrarySource.contains("validatedThumbnailURL"))
        XCTAssertTrue(videoLibrarySource.contains("makeVideoPlaceholder"))
        XCTAssertTrue(videoLibrarySource.contains("isSymbolicLinkKey"))
    }

    func testDevelopmentSigningDoesNotRequireDistributionTimestamp() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let repositoryRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        for path in [
            "script/build_and_run.sh",
            "NativeWallpaperExtension/script/build.sh",
        ] {
            let buildScript = try String(
                contentsOf: repositoryRoot.appendingPathComponent(path),
                encoding: .utf8
            )
            XCTAssertTrue(buildScript.contains(
                #"$SIGNING_IDENTITY" != "Apple Development:"*"#
            ), "\(path) must reserve secure timestamps for distribution identities")
        }
    }

    func testProviderRegistrationFollowsInitialCatalogPublication() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let repositoryRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let publisherSource = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "Sources/KEIRA/Services/NativeWallpaperExtensionPublisher.swift"
            ),
            encoding: .utf8
        )

        let publishStart = try XCTUnwrap(publisherSource.range(
            of: "func publish(\n        project: WallpaperProject"
        ))
        let repairRegistrationStart = try XCTUnwrap(publisherSource.range(
            of: "    func repairBundledExtensionRegistration(",
            range: publishStart.upperBound..<publisherSource.endIndex
        ))
        let publishSource = publisherSource[
            publishStart.lowerBound..<repairRegistrationStart.lowerBound
        ]
        let selectionWrite = try XCTUnwrap(publishSource.range(
            of: "try writeActiveSelection(entryID: entryID)"
        ))
        let registration = try XCTUnwrap(publishSource.range(
            of: "try await registerBundledExtension()"
        ))

        XCTAssertLessThan(selectionWrite.lowerBound, registration.lowerBound)
        XCTAssertEqual(
            publishSource.components(separatedBy: "try await registerBundledExtension()").count - 1,
            1
        )
    }

    func testManagedSourceReplacementKeepsPreviousVariantUntilMetadataCanCommit() throws {
        try withTemporaryDirectory { root in
            let entryDirectory = root.appendingPathComponent("entry", isDirectory: true)
            try createDirectory(entryDirectory)
            let previousURL = entryDirectory.appendingPathComponent("wallpaper.jpg")
            let sourceURL = root.appendingPathComponent("replacement.png")
            let destinationURL = entryDirectory.appendingPathComponent("wallpaper.png")
            try writeUTF8("previous", to: previousURL)
            try writeUTF8("replacement", to: sourceURL)

            try NativeWallpaperExtensionPublisher.replaceManagedSource(
                in: entryDirectory,
                with: sourceURL,
                destinationURL: destinationURL,
                allowedRoot: root
            )

            XCTAssertEqual(try String(contentsOf: previousURL, encoding: .utf8), "previous")
            XCTAssertEqual(try String(contentsOf: destinationURL, encoding: .utf8), "replacement")

            NativeWallpaperExtensionPublisher.removeSupersededManagedSources(
                in: entryDirectory,
                keeping: destinationURL,
                allowedRoot: root
            )
            XCTAssertFalse(FileManager.default.fileExists(atPath: previousURL.path))
            XCTAssertEqual(try String(contentsOf: destinationURL, encoding: .utf8), "replacement")
        }
    }

    func testSameExtensionPublicationUsesImmutableGenerationPath() throws {
        try withTemporaryDirectory { root in
            let entryDirectory = root.appendingPathComponent("entry", isDirectory: true)
            try createDirectory(entryDirectory)
            let previousURL = entryDirectory.appendingPathComponent("wallpaper.OLD.mp4")
            let sourceURL = root.appendingPathComponent("replacement.mp4")
            try writeUTF8("last-known-good", to: previousURL)
            try writeUTF8("replacement", to: sourceURL)
            let destinationURL = NativeWallpaperExtensionPublisher.managedSourceDestinationURL(
                for: sourceURL,
                in: entryDirectory,
                generationID: try XCTUnwrap(UUID(uuidString: "01234567-89AB-CDEF-0123-456789ABCDEF"))
            )

            try NativeWallpaperExtensionPublisher.replaceManagedSource(
                in: entryDirectory,
                with: sourceURL,
                destinationURL: destinationURL,
                allowedRoot: root
            )

            XCTAssertEqual(
                destinationURL.lastPathComponent,
                "wallpaper.01234567-89AB-CDEF-0123-456789ABCDEF.mp4"
            )
            XCTAssertEqual(try String(contentsOf: previousURL), "last-known-good")
            XCTAssertEqual(try String(contentsOf: destinationURL), "replacement")
            XCTAssertNotEqual(previousURL, destinationURL)
        }
    }

    func testFailedPublicationRestoresExactCatalogAndSelectionBeforeRemovingNewSource() throws {
        try withTemporaryDirectory { root in
            let videosRoot = root.appendingPathComponent("videos", isDirectory: true)
            let entryID = UUID().uuidString
            let previousSelectionID = UUID().uuidString
            let entryDirectory = videosRoot.appendingPathComponent(entryID, isDirectory: true)
            let selectionURL = root.appendingPathComponent("active-selection.json")
            try NativeWallpaperExtensionPublisher.prepareManagedEntryDirectory(
                entryDirectory,
                allowedRoot: videosRoot
            )

            let previousSourceURL = entryDirectory.appendingPathComponent(
                "wallpaper.PREVIOUS.jpg"
            )
            let failedSourceURL = entryDirectory.appendingPathComponent(
                "wallpaper.FAILED.jpg"
            )
            try writeUTF8("last-known-good", to: previousSourceURL)
            try writeUTF8("failed-generation", to: failedSourceURL)
            let previousMetadata = NativeWallpaperExtensionPublisher.EntryMetadata(
                id: entryID,
                name: "Previous",
                filename: previousSourceURL.lastPathComponent,
                kind: "image",
                duration: 0,
                fps: 0,
                resolution: CGSize(width: 16, height: 9),
                dateAdded: Date(timeIntervalSince1970: 100),
                scaling: "fill",
                horizontalPosition: nil,
                verticalPosition: nil,
                zoom: nil,
                isFlippedHorizontally: nil,
                tintHex: nil,
                tintStrength: nil
            )
            let previousMetadataData = try JSONEncoder().encode(previousMetadata)
            let previousThumbnailData = try Self.makeJPEGData(red: 0.2, green: 0.4, blue: 0.8)
            let previousSelectionData = try JSONEncoder().encode(
                NativeWallpaperExtensionPublisher.ActiveSelection(
                    schemaVersion: 1,
                    entryID: previousSelectionID,
                    updatedAt: Date(timeIntervalSince1970: 200)
                )
            )
            let metadataURL = entryDirectory.appendingPathComponent("metadata.json")
            let thumbnailURL = entryDirectory.appendingPathComponent("thumbnail.jpg")
            try previousMetadataData.write(to: metadataURL)
            try previousThumbnailData.write(to: thumbnailURL)
            try previousSelectionData.write(to: selectionURL)

            let rollback = try NativeWallpaperExtensionPublisher
                .capturePublicationRollbackState(
                    entryID: entryID,
                    in: entryDirectory,
                    activeSelectionURL: selectionURL,
                    allowedRoot: videosRoot
                )
            XCTAssertEqual(rollback.previousSourceURL, previousSourceURL)

            var replacementMetadata = previousMetadata
            replacementMetadata.name = "Replacement"
            replacementMetadata.filename = failedSourceURL.lastPathComponent
            try JSONEncoder().encode(replacementMetadata).write(to: metadataURL, options: .atomic)
            try Self.makeJPEGData(red: 0.9, green: 0.1, blue: 0.1)
                .write(to: thumbnailURL, options: .atomic)
            try JSONEncoder().encode(
                NativeWallpaperExtensionPublisher.ActiveSelection(
                    schemaVersion: 1,
                    entryID: entryID,
                    updatedAt: Date(timeIntervalSince1970: 300)
                )
            ).write(to: selectionURL, options: .atomic)

            XCTAssertTrue(
                NativeWallpaperExtensionPublisher.restorePublicationRollbackState(
                    rollback,
                    in: entryDirectory,
                    activeSelectionURL: selectionURL,
                    restoreCatalog: true,
                    restoreSelection: true,
                    allowedRoot: videosRoot
                )
            )
            NativeWallpaperExtensionPublisher.removeUncommittedManagedSource(
                failedSourceURL,
                from: entryDirectory,
                allowedRoot: videosRoot
            )

            XCTAssertEqual(try Data(contentsOf: thumbnailURL), previousThumbnailData)
            XCTAssertEqual(try Data(contentsOf: metadataURL), previousMetadataData)
            XCTAssertEqual(try Data(contentsOf: selectionURL), previousSelectionData)
            XCTAssertEqual(
                try String(contentsOf: previousSourceURL, encoding: .utf8),
                "last-known-good"
            )
            XCTAssertFalse(FileManager.default.fileExists(atPath: failedSourceURL.path))
        }
    }

    func testRollbackWithoutPreviousCatalogRemovesPartialCatalogAndSelection() throws {
        try withTemporaryDirectory { root in
            let videosRoot = root.appendingPathComponent("videos", isDirectory: true)
            let entryID = UUID().uuidString
            let entryDirectory = videosRoot.appendingPathComponent(entryID, isDirectory: true)
            let selectionURL = root.appendingPathComponent("active-selection.json")
            try NativeWallpaperExtensionPublisher.prepareManagedEntryDirectory(
                entryDirectory,
                allowedRoot: videosRoot
            )
            let rollback = try NativeWallpaperExtensionPublisher
                .capturePublicationRollbackState(
                    entryID: entryID,
                    in: entryDirectory,
                    activeSelectionURL: selectionURL,
                    allowedRoot: videosRoot
                )

            for url in [
                entryDirectory.appendingPathComponent("metadata.json"),
                entryDirectory.appendingPathComponent("thumbnail.jpg"),
                selectionURL,
            ] {
                try writeUTF8("partial", to: url)
            }
            XCTAssertTrue(
                NativeWallpaperExtensionPublisher.restorePublicationRollbackState(
                    rollback,
                    in: entryDirectory,
                    activeSelectionURL: selectionURL,
                    restoreCatalog: true,
                    restoreSelection: true,
                    allowedRoot: videosRoot
                )
            )
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: entryDirectory.appendingPathComponent("metadata.json").path
            ))
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: entryDirectory.appendingPathComponent("thumbnail.jpg").path
            ))
            XCTAssertFalse(FileManager.default.fileExists(atPath: selectionURL.path))
        }
    }

    func testRollbackCaptureRejectsSymlinkedCatalogFiles() throws {
        try withTemporaryDirectory { root in
            let videosRoot = root.appendingPathComponent("videos", isDirectory: true)
            let entryID = UUID().uuidString
            let entryDirectory = videosRoot.appendingPathComponent(entryID, isDirectory: true)
            let outsideURL = root.appendingPathComponent("outside.json")
            let metadataURL = entryDirectory.appendingPathComponent("metadata.json")
            try NativeWallpaperExtensionPublisher.prepareManagedEntryDirectory(
                entryDirectory,
                allowedRoot: videosRoot
            )
            try writeUTF8("outside", to: outsideURL)
            try FileManager.default.createSymbolicLink(
                at: metadataURL,
                withDestinationURL: outsideURL
            )

            XCTAssertThrowsError(
                try NativeWallpaperExtensionPublisher.capturePublicationRollbackState(
                    entryID: entryID,
                    in: entryDirectory,
                    activeSelectionURL: root.appendingPathComponent("active-selection.json"),
                    allowedRoot: videosRoot
                )
            ) { error in
                guard let publisherError = error
                    as? NativeWallpaperExtensionPublisher.PublisherError,
                      case .unsafeSource = publisherError
                else { return XCTFail("Unexpected error: \(error)") }
            }
            XCTAssertEqual(try String(contentsOf: outsideURL, encoding: .utf8), "outside")
        }
    }

    func testRapidPublicationRevisionMakesOlderContinuationStale() {
        var revisions = NativeWallpaperExtensionPublisher.PublicationRevisionTracker()
        let first = revisions.begin()
        XCTAssertTrue(revisions.owns(first))

        let second = revisions.begin()
        XCTAssertFalse(revisions.owns(first))
        XCTAssertTrue(revisions.owns(second))
        XCTAssertNotEqual(first, second)
    }

    func testSupersededActorPublicationCannotRollbackNewerCatalog() async throws {
        try await withTemporaryDirectory { root in
            let videosRoot = root.appendingPathComponent("videos", isDirectory: true)
            let entryID = UUID().uuidString
            let entryDirectory = videosRoot.appendingPathComponent(entryID, isDirectory: true)
            let selectionURL = root.appendingPathComponent("active-selection.json")
            let metadataURL = entryDirectory.appendingPathComponent("metadata.json")
            let thumbnailURL = entryDirectory.appendingPathComponent("thumbnail.jpg")
            try NativeWallpaperExtensionPublisher.prepareManagedEntryDirectory(
                entryDirectory,
                allowedRoot: videosRoot
            )

            func metadata(filename: String, name: String) ->
                NativeWallpaperExtensionPublisher.EntryMetadata {
                NativeWallpaperExtensionPublisher.EntryMetadata(
                    id: entryID,
                    name: name,
                    filename: filename,
                    kind: "image",
                    duration: 0,
                    fps: 0,
                    resolution: CGSize(width: 4, height: 3),
                    dateAdded: Date(timeIntervalSince1970: 100),
                    scaling: "fill",
                    horizontalPosition: nil,
                    verticalPosition: nil,
                    zoom: nil,
                    isFlippedHorizontally: nil,
                    tintHex: nil,
                    tintStrength: nil
                )
            }

            let previousSourceURL = entryDirectory.appendingPathComponent(
                "wallpaper.PREVIOUS.jpg"
            )
            let firstSourceURL = entryDirectory.appendingPathComponent("wallpaper.FIRST.jpg")
            let secondSourceURL = entryDirectory.appendingPathComponent("wallpaper.SECOND.jpg")
            try writeUTF8("previous", to: previousSourceURL)
            try writeUTF8("first", to: firstSourceURL)
            try JSONEncoder().encode(metadata(
                filename: previousSourceURL.lastPathComponent,
                name: "Previous"
            )).write(to: metadataURL)
            let previousThumbnail = try Self.makeJPEGData(red: 0.1, green: 0.2, blue: 0.3)
            try previousThumbnail.write(to: thumbnailURL)
            let previousSelection = try JSONEncoder().encode(
                NativeWallpaperExtensionPublisher.ActiveSelection(
                    schemaVersion: 1,
                    entryID: entryID,
                    updatedAt: Date(timeIntervalSince1970: 100)
                )
            )
            try previousSelection.write(to: selectionURL)
            let baseline = try NativeWallpaperExtensionPublisher
                .capturePublicationRollbackState(
                    entryID: entryID,
                    in: entryDirectory,
                    activeSelectionURL: selectionURL,
                    allowedRoot: videosRoot
                )

            let publisher = NativeWallpaperExtensionPublisher()
            let firstRevision = try await publisher.beginPublication()
            try await publisher.installPublicationTransaction(
                revision: firstRevision,
                entryDirectory: entryDirectory,
                destinationURL: firstSourceURL,
                rollbackState: baseline,
                allowedRoot: videosRoot,
                activeSelectionURL: selectionURL
            )
            try await publisher.markCatalogMutationStarted(for: firstRevision)
            try await publisher.markSelectionMutationStarted(for: firstRevision)
            try JSONEncoder().encode(metadata(
                filename: firstSourceURL.lastPathComponent,
                name: "First"
            )).write(to: metadataURL, options: .atomic)
            try Self.makeJPEGData(red: 0.7, green: 0.1, blue: 0.1)
                .write(to: thumbnailURL, options: .atomic)

            // Beginning B uses the production supersession path: A is restored
            // before B captures its own rollback baseline.
            let secondRevision = try await publisher.beginPublication()
            XCTAssertFalse(FileManager.default.fileExists(atPath: firstSourceURL.path))
            XCTAssertEqual(try Data(contentsOf: thumbnailURL), previousThumbnail)
            XCTAssertEqual(try Data(contentsOf: selectionURL), previousSelection)
            let secondBaseline = try NativeWallpaperExtensionPublisher
                .capturePublicationRollbackState(
                    entryID: entryID,
                    in: entryDirectory,
                    activeSelectionURL: selectionURL,
                    allowedRoot: videosRoot
                )
            try writeUTF8("second", to: secondSourceURL)
            try await publisher.installPublicationTransaction(
                revision: secondRevision,
                entryDirectory: entryDirectory,
                destinationURL: secondSourceURL,
                rollbackState: secondBaseline,
                allowedRoot: videosRoot,
                activeSelectionURL: selectionURL
            )
            try await publisher.markCatalogMutationStarted(for: secondRevision)
            try await publisher.markSelectionMutationStarted(for: secondRevision)
            let secondMetadata = try JSONEncoder().encode(metadata(
                filename: secondSourceURL.lastPathComponent,
                name: "Second"
            ))
            let secondThumbnail = try Self.makeJPEGData(red: 0.1, green: 0.7, blue: 0.1)
            try secondMetadata.write(to: metadataURL, options: .atomic)
            try secondThumbnail.write(to: thumbnailURL, options: .atomic)

            let staleRollback = await publisher.rollbackActivePublication(
                ifOwnedBy: firstRevision
            )
            XCTAssertFalse(staleRollback)
            XCTAssertEqual(try Data(contentsOf: metadataURL), secondMetadata)
            XCTAssertEqual(try Data(contentsOf: thumbnailURL), secondThumbnail)
            XCTAssertTrue(FileManager.default.fileExists(atPath: secondSourceURL.path))

            let currentRollback = await publisher.rollbackActivePublication(
                ifOwnedBy: secondRevision
            )
            XCTAssertTrue(currentRollback)
            XCTAssertFalse(FileManager.default.fileExists(atPath: secondSourceURL.path))
            XCTAssertEqual(try Data(contentsOf: thumbnailURL), previousThumbnail)
            XCTAssertEqual(try Data(contentsOf: selectionURL), previousSelection)
        }
    }

    func testManagedSourceCopyFailurePreservesLastKnownGoodDestination() throws {
        try withTemporaryDirectory { root in
            let entryDirectory = root.appendingPathComponent("entry", isDirectory: true)
            try createDirectory(entryDirectory)
            let destinationURL = entryDirectory.appendingPathComponent("wallpaper.jpg")
            let missingSourceURL = root.appendingPathComponent("missing.jpg")
            try writeUTF8("last-known-good", to: destinationURL)

            XCTAssertThrowsError(try NativeWallpaperExtensionPublisher.replaceManagedSource(
                in: entryDirectory,
                with: missingSourceURL,
                destinationURL: destinationURL,
                allowedRoot: root
            ))

            XCTAssertEqual(
                try String(contentsOf: destinationURL, encoding: .utf8),
                "last-known-good"
            )
            let stagedFiles = try FileManager.default.contentsOfDirectory(
                at: entryDirectory,
                includingPropertiesForKeys: nil
            ).filter { $0.pathExtension == "stage" }
            XCTAssertTrue(stagedFiles.isEmpty)
        }
    }

    func testManagedEntryPreparationRejectsSymlinkedEntryDirectory() throws {
        try withTemporaryDirectory { root in
            let videosRoot = root.appendingPathComponent("videos", isDirectory: true)
            let outsideDirectory = root.appendingPathComponent("outside", isDirectory: true)
            let entryDirectory = videosRoot.appendingPathComponent("entry", isDirectory: true)
            try createDirectory(videosRoot)
            try createDirectory(outsideDirectory)
            try FileManager.default.createSymbolicLink(
                at: entryDirectory,
                withDestinationURL: outsideDirectory
            )

            XCTAssertThrowsError(
                try NativeWallpaperExtensionPublisher.prepareManagedEntryDirectory(
                    entryDirectory,
                    allowedRoot: videosRoot
                )
            ) { error in
                guard let publisherError = error
                    as? NativeWallpaperExtensionPublisher.PublisherError,
                      case .unsafeSource = publisherError
                else { return XCTFail("Unexpected error: \(error)") }
            }
        }
    }

    func testManagedSourceReplacementRejectsSymlinkedDestination() throws {
        try withTemporaryDirectory { root in
            let videosRoot = root.appendingPathComponent("videos", isDirectory: true)
            let entryDirectory = videosRoot.appendingPathComponent("entry", isDirectory: true)
            let sourceURL = root.appendingPathComponent("replacement.jpg")
            let outsideURL = root.appendingPathComponent("outside.jpg")
            let destinationURL = entryDirectory.appendingPathComponent("wallpaper.jpg")
            try createDirectory(entryDirectory)
            try writeUTF8("replacement", to: sourceURL)
            try writeUTF8("outside", to: outsideURL)
            try FileManager.default.createSymbolicLink(
                at: destinationURL,
                withDestinationURL: outsideURL
            )

            XCTAssertThrowsError(try NativeWallpaperExtensionPublisher.replaceManagedSource(
                in: entryDirectory,
                with: sourceURL,
                destinationURL: destinationURL,
                allowedRoot: videosRoot
            ))
            XCTAssertEqual(try String(contentsOf: outsideURL, encoding: .utf8), "outside")
            XCTAssertEqual(
                try FileManager.default.destinationOfSymbolicLink(atPath: destinationURL.path),
                outsideURL.path
            )
        }
    }

    func testManagedSourceCleanupRefusesSymlinkedEntryDirectory() throws {
        try withTemporaryDirectory { root in
            let videosRoot = root.appendingPathComponent("videos", isDirectory: true)
            let outsideDirectory = root.appendingPathComponent("outside", isDirectory: true)
            let entryDirectory = videosRoot.appendingPathComponent("entry", isDirectory: true)
            let outsideKeptURL = outsideDirectory.appendingPathComponent("wallpaper.jpg")
            let outsideOldURL = outsideDirectory.appendingPathComponent("wallpaper.png")
            try createDirectory(videosRoot)
            try createDirectory(outsideDirectory)
            try writeUTF8("kept", to: outsideKeptURL)
            try writeUTF8("old", to: outsideOldURL)
            try FileManager.default.createSymbolicLink(
                at: entryDirectory,
                withDestinationURL: outsideDirectory
            )

            XCTAssertFalse(
                NativeWallpaperExtensionPublisher.removeSupersededManagedSources(
                    in: entryDirectory,
                    keeping: entryDirectory.appendingPathComponent("wallpaper.jpg"),
                    allowedRoot: videosRoot
                )
            )
            XCTAssertEqual(try String(contentsOf: outsideOldURL, encoding: .utf8), "old")
        }
    }

    func testPlayableVideoPublicationKeepsOriginalMedia() throws {
        let videoURL = URL(fileURLWithPath: "/tmp/wallpaper.mp4")
        let representativeURL = URL(fileURLWithPath: "/tmp/representative.jpg")

        let source = try NativeWallpaperExtensionPublisher.videoPublicationSource(
            entryURL: videoURL,
            videoIsPlayable: true,
            representativeImageURL: representativeURL,
            previewURL: nil,
            isUsableImage: { _ in true }
        )

        XCTAssertEqual(source, .init(url: videoURL, kind: nil))
    }

    func testRemoteVideoMustBeResolvedLocallyBeforeNativePublication() throws {
        let remoteURL = try XCTUnwrap(URL(
            string: "https://sylvan.apple.com/itunes-assets/Aerials126/Yosemite.mov"
        ))
        let representativeURL = URL(fileURLWithPath: "/tmp/representative.jpg")

        let source = try NativeWallpaperExtensionPublisher.videoPublicationSource(
            entryURL: remoteURL,
            videoIsPlayable: true,
            representativeImageURL: representativeURL,
            previewURL: nil,
            isUsableImage: { $0 == representativeURL }
        )

        XCTAssertEqual(source, .init(url: representativeURL, kind: "image"))
    }

    func testUnchangedMediaReusesCommittedImmutableGeneration() throws {
        try withTemporaryDirectory { root in
            let videosRoot = root.appendingPathComponent("videos", isDirectory: true)
            let entryID = UUID().uuidString
            let entryDirectory = videosRoot.appendingPathComponent(entryID, isDirectory: true)
            try NativeWallpaperExtensionPublisher.prepareManagedEntryDirectory(
                entryDirectory,
                allowedRoot: videosRoot
            )
            let originalURL = root.appendingPathComponent("original.mov")
            try Data(repeating: 0x42, count: 4_096).write(to: originalURL)
            let fingerprint = try NativeWallpaperExtensionPublisher.sourceFingerprint(
                for: originalURL
            )
            let committedURL = entryDirectory.appendingPathComponent("wallpaper.STABLE.mov")
            try Data(repeating: 0x42, count: 4_096).write(to: committedURL)
            let metadata = NativeWallpaperExtensionPublisher.EntryMetadata(
                id: entryID,
                name: "Aerial",
                filename: committedURL.lastPathComponent,
                kind: nil,
                duration: 120,
                fps: 60,
                resolution: CGSize(width: 3_840, height: 2_160),
                dateAdded: Date(timeIntervalSince1970: 100),
                scaling: "fill",
                horizontalPosition: nil,
                verticalPosition: nil,
                zoom: nil,
                isFlippedHorizontally: nil,
                tintHex: nil,
                tintStrength: nil,
                sourceFingerprint: fingerprint
            )
            try JSONEncoder().encode(metadata).write(
                to: entryDirectory.appendingPathComponent("metadata.json")
            )
            try Self.makeJPEGData(red: 0.2, green: 0.4, blue: 0.8).write(
                to: entryDirectory.appendingPathComponent("thumbnail.jpg")
            )

            let reusable = NativeWallpaperExtensionPublisher.reusablePublication(
                entryID: entryID,
                sourceFingerprint: fingerprint,
                kind: nil,
                in: entryDirectory,
                allowedRoot: videosRoot
            )

            XCTAssertEqual(reusable?.sourceURL, committedURL)
            XCTAssertEqual(reusable?.metadata.resolution, CGSize(width: 3_840, height: 2_160))
            XCTAssertNil(NativeWallpaperExtensionPublisher.reusablePublication(
                entryID: entryID,
                sourceFingerprint: "changed",
                kind: nil,
                in: entryDirectory,
                allowedRoot: videosRoot
            ))
        }
    }

    func testUnplayableVideoPrefersFullRepresentativeImage() throws {
        let videoURL = URL(fileURLWithPath: "/tmp/wallpaper.webm")
        let representativeURL = URL(fileURLWithPath: "/tmp/full-resolution.jpg")
        let previewURL = URL(fileURLWithPath: "/tmp/preview.jpg")

        let source = try NativeWallpaperExtensionPublisher.videoPublicationSource(
            entryURL: videoURL,
            videoIsPlayable: false,
            representativeImageURL: representativeURL,
            previewURL: previewURL,
            isUsableImage: { _ in true }
        )

        XCTAssertEqual(source, .init(url: representativeURL, kind: "image"))
    }

    func testUnplayableVideoUsesAuthoredPreviewForLockScreenOnlySync() throws {
        let videoURL = URL(fileURLWithPath: "/tmp/wallpaper.wmv")
        let previewURL = URL(fileURLWithPath: "/tmp/preview.jpg")

        let source = try NativeWallpaperExtensionPublisher.videoPublicationSource(
            entryURL: videoURL,
            videoIsPlayable: false,
            representativeImageURL: nil,
            previewURL: previewURL,
            isUsableImage: { $0 == previewURL }
        )

        XCTAssertEqual(source, .init(url: previewURL, kind: "image"))
    }

    func testUnplayableVideoSkipsUnreadableRepresentativeBeforePreview() throws {
        let videoURL = URL(fileURLWithPath: "/tmp/wallpaper.wmv")
        let unreadableRepresentativeURL = URL(fileURLWithPath: "/tmp/broken.jpg")
        let previewURL = URL(fileURLWithPath: "/tmp/preview.jpg")

        let source = try NativeWallpaperExtensionPublisher.videoPublicationSource(
            entryURL: videoURL,
            videoIsPlayable: false,
            representativeImageURL: unreadableRepresentativeURL,
            previewURL: previewURL,
            isUsableImage: { $0 == previewURL }
        )

        XCTAssertEqual(source, .init(url: previewURL, kind: "image"))
    }

    func testUnplayableVideoWithoutStaticFallbackFailsExplicitly() {
        XCTAssertThrowsError(try NativeWallpaperExtensionPublisher.videoPublicationSource(
            entryURL: URL(fileURLWithPath: "/tmp/wallpaper.wmv"),
            videoIsPlayable: false,
            representativeImageURL: nil,
            previewURL: nil,
            isUsableImage: { _ in false }
        )) { error in
            guard let publisherError = error as? NativeWallpaperExtensionPublisher.PublisherError,
                  case .unplayableVideoWithoutFallback = publisherError else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testRenderedSceneFallbackCommitsFullResolutionAndCatalogThumbnail() throws {
        try withTemporaryDirectory { root in
            let videosRoot = root.appendingPathComponent("videos", isDirectory: true)
            let entryID = UUID().uuidString
            let entryDirectory = videosRoot.appendingPathComponent(entryID, isDirectory: true)
            try NativeWallpaperExtensionPublisher.prepareManagedEntryDirectory(
                entryDirectory,
                allowedRoot: videosRoot
            )
            let metadataURL = entryDirectory.appendingPathComponent("metadata.json")
            let previousSourceURL = entryDirectory.appendingPathComponent(
                "wallpaper.PREVIOUS.jpg"
            )
            let metadata = """
            {"id":"\(entryID)","name":"Scene","filename":"wallpaper.PREVIOUS.jpg","kind":"scene","duration":0,"fps":0,"resolution":[4,3],"dateAdded":0,"scaling":"fill"}
            """
            try Data(metadata.utf8).write(to: metadataURL)
            let previousJPEG = try Self.makeJPEGData(red: 0.8, green: 0.2, blue: 0.1)
            try previousJPEG.write(to: previousSourceURL)
            let legacyURL = entryDirectory.appendingPathComponent("last-frame.jpg")
            try previousJPEG.write(to: legacyURL)

            let width = 12
            let height = 8
            let context = try XCTUnwrap(CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let image = try XCTUnwrap(context.makeImage())

            let fallbackURL = try NativeWallpaperExtensionPublisher.persistSceneFallbackImage(
                image,
                entryID: entryID,
                directory: entryDirectory,
                allowedRoot: videosRoot,
                generationID: try XCTUnwrap(
                    UUID(uuidString: "01234567-89AB-CDEF-0123-456789ABCDEF")
                )
            )

            XCTAssertEqual(
                fallbackURL.lastPathComponent,
                "wallpaper.01234567-89AB-CDEF-0123-456789ABCDEF.jpg"
            )
            XCTAssertNotEqual(fallbackURL, previousSourceURL)
            let committed = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: Data(contentsOf: metadataURL))
                    as? [String: Any]
            )
            XCTAssertEqual(committed["filename"] as? String, fallbackURL.lastPathComponent)
            XCTAssertEqual(
                (committed["resolution"] as? [NSNumber])?.map(\.intValue),
                [width, height]
            )
            for imageURL in [
                fallbackURL,
                entryDirectory.appendingPathComponent("thumbnail.jpg"),
            ] {
                let source = try XCTUnwrap(CGImageSourceCreateWithURL(imageURL as CFURL, nil))
                let properties = try XCTUnwrap(
                    CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                )
                XCTAssertGreaterThan(
                    (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0,
                    0
                )
                XCTAssertGreaterThan(
                    (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0,
                    0
                )
                XCTAssertEqual(
                    (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                    width
                )
                XCTAssertEqual(
                    (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                    height
                )
            }
            XCTAssertEqual(
                NativeWallpaperExtensionPublisher.cachedSceneFallbackURL(
                    entryID: entryID,
                    in: entryDirectory,
                    allowedRoot: videosRoot
                ),
                fallbackURL
            )

            XCTAssertTrue(
                NativeWallpaperExtensionPublisher.removeSupersededSceneFallbackSources(
                    in: entryDirectory,
                    keeping: fallbackURL,
                    allowedRoot: videosRoot
                )
            )
            XCTAssertFalse(FileManager.default.fileExists(atPath: previousSourceURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: fallbackURL.path))
        }
    }

    func testRenderedSceneFallbackLateFailureRestoresLastKnownGoodCatalog() throws {
        enum ExpectedFailure: Error { case metadataCommit }

        try withTemporaryDirectory { root in
            let videosRoot = root.appendingPathComponent("videos", isDirectory: true)
            let entryID = UUID().uuidString
            let entryDirectory = videosRoot.appendingPathComponent(entryID, isDirectory: true)
            try NativeWallpaperExtensionPublisher.prepareManagedEntryDirectory(
                entryDirectory,
                allowedRoot: videosRoot
            )
            let previousSourceURL = entryDirectory.appendingPathComponent(
                "wallpaper.PREVIOUS.jpg"
            )
            let metadataURL = entryDirectory.appendingPathComponent("metadata.json")
            let thumbnailURL = entryDirectory.appendingPathComponent("thumbnail.jpg")
            let previousMetadata = """
            {"id":"\(entryID)","name":"Scene","filename":"wallpaper.PREVIOUS.jpg","kind":"scene","duration":0,"fps":0,"resolution":[4,3],"dateAdded":0,"scaling":"fill"}
            """
            let previousMetadataData = Data(previousMetadata.utf8)
            let previousThumbnailData = try Self.makeJPEGData(
                red: 0.1,
                green: 0.7,
                blue: 0.2
            )
            try previousThumbnailData.write(to: previousSourceURL)
            try previousThumbnailData.write(to: thumbnailURL)
            try previousMetadataData.write(to: metadataURL)

            let context = try XCTUnwrap(CGContext(
                data: nil,
                width: 9,
                height: 6,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.2, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 9, height: 6))
            let image = try XCTUnwrap(context.makeImage())
            let failedGeneration = try XCTUnwrap(
                UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
            )
            let failedURL = entryDirectory.appendingPathComponent(
                "wallpaper.\(failedGeneration.uuidString).jpg"
            )

            XCTAssertThrowsError(try NativeWallpaperExtensionPublisher
                .persistSceneFallbackImage(
                    image,
                    entryID: entryID,
                    directory: entryDirectory,
                    allowedRoot: videosRoot,
                    generationID: failedGeneration,
                    beforeMetadataCommit: { throw ExpectedFailure.metadataCommit }
                )) { error in
                    guard case ExpectedFailure.metadataCommit = error else {
                        return XCTFail("Unexpected error: \(error)")
                    }
                }

            XCTAssertEqual(try Data(contentsOf: metadataURL), previousMetadataData)
            XCTAssertEqual(try Data(contentsOf: thumbnailURL), previousThumbnailData)
            XCTAssertTrue(FileManager.default.fileExists(atPath: previousSourceURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: failedURL.path))
            XCTAssertEqual(
                NativeWallpaperExtensionPublisher.cachedSceneFallbackURL(
                    entryID: entryID,
                    in: entryDirectory,
                    allowedRoot: videosRoot
                ),
                previousSourceURL
            )
        }
    }

    func testRenderedSceneFallbackRejectsMismatchedMetadataBeforeReplacingLastGoodFrame() throws {
        try withTemporaryDirectory { root in
            let videosRoot = root.appendingPathComponent("videos", isDirectory: true)
            let entryID = UUID().uuidString
            let entryDirectory = videosRoot.appendingPathComponent(entryID, isDirectory: true)
            try NativeWallpaperExtensionPublisher.prepareManagedEntryDirectory(
                entryDirectory,
                allowedRoot: videosRoot
            )
            let metadata = """
            {"id":"different-entry","name":"Scene","filename":"wallpaper.gif","kind":"scene","duration":0,"fps":0,"resolution":[205,205],"dateAdded":0,"scaling":"fill"}
            """
            try Data(metadata.utf8).write(
                to: entryDirectory.appendingPathComponent("metadata.json")
            )
            let fallbackURL = entryDirectory.appendingPathComponent("last-frame.jpg")
            let sentinel = Data("last-known-good".utf8)
            try sentinel.write(to: fallbackURL)
            let context = try XCTUnwrap(CGContext(
                data: nil,
                width: 2,
                height: 2,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            let image = try XCTUnwrap(context.makeImage())

            XCTAssertThrowsError(try NativeWallpaperExtensionPublisher.persistSceneFallbackImage(
                image,
                entryID: entryID,
                directory: entryDirectory,
                allowedRoot: videosRoot
            ))
            XCTAssertEqual(try Data(contentsOf: fallbackURL), sentinel)
        }
    }

    private func desktopRecord(provider: String, entryID: String? = nil) -> [String: Any] {
        ["Desktop": selectionRecord(provider: provider, entryID: entryID)]
    }

    private func pairedRecord(provider: String, entryID: String? = nil) -> [String: Any] {
        [
            "Desktop": selectionRecord(provider: provider, entryID: entryID),
            "Idle": selectionRecord(provider: provider, entryID: entryID),
        ]
    }

    private func selectionRecord(provider: String, entryID: String?) -> [String: Any] {
        var choice: [String: Any] = ["Provider": provider]
        if let entryID {
            choice["Configuration"] = Data(entryID.utf8)
        }
        return ["Content": ["Choices": [choice]]]
    }

    private final class HostReadinessProbe: @unchecked Sendable {
        private let lock = NSLock()
        private let readyOnAttempt: Int
        private var attempts = 0
        private var entries: [String] = []

        init(readyOnAttempt: Int) {
            self.readyOnAttempt = readyOnAttempt
        }

        func check(_ entryID: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            attempts += 1
            entries.append(entryID)
            return attempts >= readyOnAttempt
        }

        var attemptCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return attempts
        }

        var checkedEntryIDs: [String] {
            lock.lock()
            defer { lock.unlock() }
            return entries
        }
    }

    private func nativeHostLivenessData(
        updatedAt: Date,
        activeContextCount: Int,
        activeDesktopContextCount: Int? = nil,
        activeEntryIDs: [String],
        activeNonPreviewEntryIDs: [String]? = nil,
        hostedMedia: [[String: Any]] = [],
        hostedScenes: [[String: Any]]
    ) throws -> Data {
        let formatter = ISO8601DateFormatter()
        return try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 2,
            "extensionPID": 4321,
            "updatedAt": formatter.string(from: updatedAt),
            "activeContextCount": activeContextCount,
            "activeDesktopContextCount": activeDesktopContextCount ?? activeContextCount,
            "activeEntryIDs": activeEntryIDs,
            "activeNonPreviewEntryIDs": activeNonPreviewEntryIDs ?? activeEntryIDs,
            "hostedMedia": hostedMedia,
            "hostedScenes": hostedScenes,
        ])
    }

    private nonisolated static func makeJPEGData(
        red: CGFloat,
        green: CGFloat,
        blue: CGFloat
    ) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 4,
            height: 3,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 3))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            output,
            "public.jpeg" as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    func testTestHostDoesNotAdvertiseBundledNativeExtension() {
        XCTAssertFalse(
            NativeWallpaperExtensionPublisher.isBundledAndSupported,
            "SwiftPM/XCTest hosts must not create Scene capability files in the real extension container"
        )
    }

    func testEntryIDIsDeterministicSafeAndProjectSpecific() throws {
        let first = NativeWallpaperExtensionPublisher.entryID(for: "steam:431960:12345")
        let repeated = NativeWallpaperExtensionPublisher.entryID(for: "steam:431960:12345")
        let other = NativeWallpaperExtensionPublisher.entryID(for: "steam:431960:54321")

        XCTAssertEqual(first, repeated)
        XCTAssertNotEqual(first, other)
        XCTAssertNotNil(UUID(uuidString: first))
        XCTAssertEqual(first, first.uppercased())
        XCTAssertFalse(first.contains("/"))
        XCTAssertFalse(first.contains(".."))
    }

    func testDesktopOwnershipIsNonNativeOnlyWhenEveryActiveDisplayResolves() {
        let store: [String: Any] = [
            "Displays": [
                "DISPLAY-A": desktopRecord(provider: "com.apple.wallpaper.choice.image"),
            ],
            "Spaces": [
                "": [
                    "Displays": [
                        "display-b": desktopRecord(provider: "com.apple.wallpaper.choice.aerial"),
                    ],
                ],
            ],
        ]

        XCTAssertEqual(
            NativeWallpaperExtensionPublisher.desktopOwnership(
                in: store,
                activeDisplayIDs: ["display-a", "DISPLAY-B"]
            ),
            .nonNative
        )
        XCTAssertEqual(
            NativeWallpaperExtensionPublisher.desktopOwnership(
                in: store,
                activeDisplayIDs: ["DISPLAY-A", "MISSING"]
            ),
            .unknown
        )
    }

    func testDesktopOwnershipPreservesAnyActiveNativeRecord() {
        let store: [String: Any] = [
            "Displays": [
                "ACTIVE": desktopRecord(provider: "com.apple.wallpaper.choice.image"),
            ],
            "Spaces": [
                "": [
                    "Displays": [
                        "ACTIVE": desktopRecord(
                            provider: NativeWallpaperExtensionPublisher.extensionBundleIdentifier
                        ),
                    ],
                ],
            ],
        ]

        XCTAssertEqual(
            NativeWallpaperExtensionPublisher.desktopOwnership(
                in: store,
                activeDisplayIDs: ["ACTIVE"]
            ),
            .native
        )
    }

    func testAnimatedDesktopProviderDetectionDistinguishesStaticImageProvider() {
        let staticStore: [String: Any] = [
            "Displays": [
                "ACTIVE": desktopRecord(provider: "com.apple.wallpaper.choice.image"),
            ],
        ]
        let appleAnimatedStore: [String: Any] = [
            "Displays": [
                "ACTIVE": desktopRecord(provider: "com.apple.wallpaper.choice.aerial"),
            ],
        ]
        let legacyAnimatedStore: [String: Any] = [
            "Displays": [
                "ACTIVE": desktopRecord(provider: "app.wallforge.macos.wallpaper-extension"),
            ],
        ]

        XCTAssertFalse(
            NativeWallpaperExtensionPublisher.containsCurrentOrRootAnimatedDesktopProvider(
                staticStore
            )
        )
        XCTAssertTrue(
            NativeWallpaperExtensionPublisher.containsCurrentOrRootAnimatedDesktopProvider(
                appleAnimatedStore
            )
        )
        XCTAssertTrue(
            NativeWallpaperExtensionPublisher.containsCurrentOrRootAnimatedDesktopProvider(
                legacyAnimatedStore
            )
        )
    }

    func testUpdateMarkerRequestsOneRefreshWithoutWaitingForALiveSurface() throws {
        try withTemporaryDirectory { root in
            let marker = root.appendingPathComponent("pending")
            try Data().write(to: marker)
            var refreshCount = 0
            for _ in 0..<2 {
                try NativeWallpaperExtensionPublisher.consumeProviderUpdateMarker(at: marker) {
                    refreshCount += 1
                }
            }
            XCTAssertEqual(refreshCount, 1)
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))

            try createDirectory(marker)
            try NativeWallpaperExtensionPublisher.consumeProviderUpdateMarker(at: marker) {
                XCTFail("An unexpected directory is not an update marker")
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        }
    }

    func testProviderUpdatePreservesSelectionBeforeAndAfterLateReceipt() throws {
        typealias Publisher = NativeWallpaperExtensionPublisher
        let store = ["Displays": ["ACTIVE": pairedRecord(provider: Publisher.extensionBundleIdentifier)]]
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let entryID = "AAAAAAAA-BBBB-5CCC-8DDD-EEEEEEEEEEEE"
        let receipt = try nativeHostLivenessData(
            updatedAt: now, activeContextCount: 1, activeEntryIDs: [entryID],
            activeNonPreviewEntryIDs: [entryID], hostedScenes: []
        )
        for live in [false, true] {
            let preserve = Publisher.shouldPreserveAnimatedDesktop(
                in: store, activeDisplayIDs: ["ACTIVE"], hasLiveNativeDesktop: live
            )
            XCTAssertEqual(WallpaperStore.systemIntegrationActions(
                syncSystemWallpaper: true, syncScreenSaver: true,
                extensionIsAvailable: true, preserveNativeDesktop: preserve
            ), [.publishNative])
            XCTAssertEqual(Publisher.integrationIsReady(
                storeValue: store, publishedSelectionEntryID: entryID,
                livenessData: live ? receipt : nil, now: now,
                processIsCurrentExtension: { $0 == 4321 }
            ), live)
        }
    }

    func testStaticSyncRequiresConfirmedImageOwnershipWithoutLiveHost() {
        func preserve(_ store: Any?, live: Bool = false) -> Bool {
            NativeWallpaperExtensionPublisher.shouldPreserveAnimatedDesktop(
                in: store, activeDisplayIDs: ["ACTIVE"], hasLiveNativeDesktop: live
            )
        }

        let image = desktopRecord(provider: "com.apple.wallpaper.choice.image")
        let animated = desktopRecord(provider: "com.apple.wallpaper.choice.aerial")
        let store = ["Displays": ["ACTIVE": image]]
        XCTAssertFalse(preserve(store))
        XCTAssertFalse(preserve(["AllSpacesAndDisplays": image]))
        XCTAssertFalse(preserve(["Spaces": ["": ["Default": image]]]))
        XCTAssertTrue(preserve(store, live: true))
        XCTAssertTrue(preserve(nil))
        XCTAssertTrue(preserve(["Displays": ["MISSING": image]]))
        XCTAssertTrue(preserve(["Displays": ["ACTIVE": animated]]))
        XCTAssertTrue(preserve(["Displays": ["ACTIVE": image], "Spaces": ["": ["Default": animated]]]))
    }

    func testDormantGenerationCleanupRetainsOnlyCurrentAndRollback() throws {
        try withTemporaryDirectory { root in
            let videosRoot = root.appendingPathComponent("videos", isDirectory: true)
            let entryDirectory = videosRoot.appendingPathComponent("entry", isDirectory: true)
            try NativeWallpaperExtensionPublisher.prepareManagedEntryDirectory(
                entryDirectory,
                allowedRoot: videosRoot
            )
            let generations = (0..<6).map {
                entryDirectory.appendingPathComponent("wallpaper.\($0).jpg")
            }
            for (index, url) in generations.enumerated() {
                try writeUTF8("generation \(index)", to: url)
            }

            XCTAssertTrue(NativeWallpaperExtensionPublisher.removeManagedSourcesExceedingRetention(
                in: entryDirectory,
                keeping: generations[5],
                additionalProtectedURL: generations[4],
                maximumRetainedCount: 2,
                allowedRoot: videosRoot
            ))

            XCTAssertEqual(
                Set(try FileManager.default.contentsOfDirectory(atPath: entryDirectory.path)),
                Set([generations[4].lastPathComponent, generations[5].lastPathComponent])
            )
        }
    }

    func testCatalogStorageReconciliationBoundsEveryValidEntry() throws {
        try withTemporaryDirectory { root in
            let videosRoot = root.appendingPathComponent("videos", isDirectory: true)
            try createDirectory(videosRoot)
            for _ in 0..<2 {
                let entryID = UUID().uuidString
                let entryDirectory = videosRoot.appendingPathComponent(entryID, isDirectory: true)
                try NativeWallpaperExtensionPublisher.prepareManagedEntryDirectory(
                    entryDirectory,
                    allowedRoot: videosRoot
                )
                let generations = (0..<5).map {
                    entryDirectory.appendingPathComponent("wallpaper.\($0).jpg")
                }
                for (index, url) in generations.enumerated() {
                    try writeUTF8("generation \(index)", to: url)
                }
                let metadata = """
                {"id":"\(entryID)","name":"Entry","filename":"wallpaper.4.jpg","kind":"image","duration":0,"fps":0,"resolution":[1,1],"dateAdded":0,"scaling":"fill"}
                """
                try Data(metadata.utf8).write(
                    to: entryDirectory.appendingPathComponent("metadata.json")
                )
            }

            XCTAssertEqual(
                NativeWallpaperExtensionPublisher.reconcileManagedPublicationStorage(
                    in: videosRoot
                ),
                2
            )
            for entry in try FileManager.default.contentsOfDirectory(
                at: videosRoot,
                includingPropertiesForKeys: nil
            ) {
                let managed = try FileManager.default.contentsOfDirectory(atPath: entry.path)
                    .filter { $0.hasPrefix("wallpaper.") }
                XCTAssertEqual(managed.count, 2)
                XCTAssertTrue(managed.contains("wallpaper.4.jpg"))
            }
        }
    }
}
