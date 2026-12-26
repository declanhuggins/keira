import Darwin
import Foundation
import XCTest
@testable import Keira

@MainActor
final class SceneRuntimeManagerTests: XCTestCase {
    func testMirroredScenePlaysOneMixAndLockScreenStaysSilent() {
        var audio = SceneAudioRouting(locked: false)
        XCTAssertFalse(audio.suppress("a", action: .pause))
        XCTAssertFalse(audio.suppress("a", action: .mute))
        XCTAssertFalse(audio.suppress("a", action: .play))
        XCTAssertTrue(audio.suppress("a", action: .play))
        XCTAssertFalse(audio.suppress("b", action: .play))
        var locked = SceneAudioRouting(locked: true)
        XCTAssertTrue(locked.suppress("a", action: .play))
    }

    func testPreparationQueueIsBoundedAndHonorsPolicy() {
        var prep = DesktopScenePreparation()
        for id in ["A", "B", "C", "D", "E"] { prep.enqueue(id, priority: false) }
        prep.enqueue("C", priority: true)
        prep.enqueue("E", priority: true)
        XCTAssertEqual(prep.queue, ["E", "C", "A", "B"])
        XCTAssertEqual(prep.next(), "E")
        prep.invalidate()
        XCTAssertNil(prep.next())
        XCTAssertTrue(DesktopScenePreparation.allowed(.init(), thermal: .nominal))
        XCTAssertFalse(DesktopScenePreparation.allowed(.init(isScreenLocked: true), thermal: .nominal))
        XCTAssertFalse(DesktopScenePreparation.allowed(.init(isOnBatteryPower: true), thermal: .nominal))
        XCTAssertFalse(DesktopScenePreparation.allowed(.init(), thermal: .serious))
    }

    func testAsyncSnapshotOnlyHandedOffForMatchingProject() async throws {
        try await withTemporaryDirectory { home in
            let launches = home.appendingPathComponent("launch.log")
            let project = try makeSceneProject(in: home, directoryName: "project")
            let data = try XCTUnwrap(Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            ))
            let app = try makeProviderApplication(in: home, marked: true, behavior: ProviderBehavior(
                launchLogURL: launches, fallbackSnapshotData: data, asyncSnapshot: true
            ))
            let manager = SceneRuntimeManager(locator: SceneRuntimeLocator(homeDirectory: home))
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launches)
            }
            try await apply(project, to: manager, runtimePath: app.path, assetsPath: makeAssets(in: home).path)
            XCTAssertNil(manager.takeRenderedSnapshotData())
            let wrong = await manager.renderedSnapshot(for: "wrong-project")
            XCTAssertNil(wrong)
            let frame = await manager.renderedSnapshot(for: project.id)
            XCTAssertEqual(frame, data)
            let repeated = await manager.renderedSnapshot(for: project.id)
            XCTAssertNil(repeated)
            try assertNoTemporaryRendererSnapshots(in: KeiraFileSystemPaths(homeDirectory: home).systemWallpaperSnapshotsDirectory)
        }
    }

    func testNativeRouteRetryPolicySuppressesRepeatedTimeoutsForCurrentSession() {
        var policy = SceneNativeRouteRetryPolicy()

        XCTAssertTrue(policy.permitsNativeRoute)

        policy.recordAttachmentTimeout()

        XCTAssertFalse(policy.permitsNativeRoute)
        XCTAssertTrue(policy.didTimeOutInCurrentSession)
        XCTAssertTrue(
            SceneNativeRouteRetryPolicy().permitsNativeRoute,
            "a new app-session manager must probe the native host again"
        )
    }

    func testReadyNativeSessionUsesShorterDeadlineThanHostAcquisition() {
        XCTAssertEqual(SceneRuntimeManager.nativeHostAttachmentTimeoutMilliseconds, 2_000)
        XCTAssertLessThan(
            SceneRuntimeManager.nativeHostAttachmentTimeoutMilliseconds,
            NativeWallpaperExtensionPublisher.sceneHostReadinessTimeoutMilliseconds
        )
        XCTAssertEqual(
            SceneRuntimeManager.nativeHostAttachmentTimeoutMilliseconds
                % SceneRuntimeManager.nativeHostAttachmentPollIntervalMilliseconds,
            0
        )
    }

    func testFreeScalingPreservesAuthoredCanvasInProvider() {
        XCTAssertEqual(SceneRuntimeManager.providerScalingMode(for: .stretch), 0)
        XCTAssertEqual(SceneRuntimeManager.providerScalingMode(for: .free), 1)
        XCTAssertEqual(SceneRuntimeManager.providerScalingMode(for: .fit), 1)
        XCTAssertEqual(SceneRuntimeManager.providerScalingMode(for: .center), 1)
        XCTAssertEqual(SceneRuntimeManager.providerScalingMode(for: .fill), 2)
    }

    func testColdStartReadinessBudgetCoversComplexSceneShaderWarmup() {
        XCTAssertGreaterThanOrEqual(
            SceneRuntimeManager.initialReadinessTimeoutMilliseconds,
            120_000
        )
        XCTAssertGreaterThan(
            SceneRuntimeManager.initialReadinessTimeoutMilliseconds,
            SceneRuntimeManager.providerReadinessTimeoutMilliseconds,
            "cold package loading, shader compilation, and snapshot export need a larger budget than a warm project switch"
        )
        XCTAssertEqual(
            SceneRuntimeManager.initialReadinessTimeoutMilliseconds
                % SceneRuntimeManager.initialReadinessPollIntervalMilliseconds,
            0
        )
    }

    func testLiveProjectSwitchKeepsFullProviderReadinessBudget() {
        XCTAssertGreaterThanOrEqual(
            SceneRuntimeManager.providerReadinessTimeoutMilliseconds,
            30_000
        )
        XCTAssertEqual(
            SceneRuntimeManager.providerReadinessTimeoutMilliseconds
                % SceneRuntimeManager.projectSwitchReadinessPollIntervalMilliseconds,
            0
        )
    }

    func testProviderQualityTiersLeaveMSAAToExplicitSceneOptions() {
        for quality in PlaybackQuality.allCases {
            let environment = SceneRuntimeManager.providerQualityEnvironment(for: quality)
            XCTAssertEqual(environment["KEIRA_SCENE_MSAA"], "1",
                "\(quality.rawValue) should not override the independent anti-aliasing setting"
            )
            XCTAssertEqual(environment["KEIRA_SCENE_QUALITY"], quality.rawValue)
            let expectedKeys = Set([
                "QUALITY", "METALFX", "METALFX_SCALE", "AGGRESSIVE_OPTIMIZATION",
                "DISTORTION_QUALITY", "MASK_QUALITY", "DYNAMIC_RESOLUTION", "MSAA",
            ].map { "KEIRA_SCENE_\($0)" })
            XCTAssertEqual(Set(environment.keys), expectedKeys)
        }
    }

    func testProviderResolutionModesSeparateAdaptiveAndFixedScaling() {
        let automatic = SceneRuntimeManager.providerResolutionEnvironment(for: .automatic)
        XCTAssertEqual(automatic["KEIRA_SCENE_DYNAMIC_RESOLUTION"], "1")
        XCTAssertEqual(automatic["KEIRA_SCENE_METALFX"], "0")
        XCTAssertEqual(automatic["KEIRA_SCENE_METALFX_SCALE"], "1.0")

        let half = SceneRuntimeManager.providerResolutionEnvironment(for: .half)
        XCTAssertEqual(half["KEIRA_SCENE_DYNAMIC_RESOLUTION"], "0")
        XCTAssertEqual(half["KEIRA_SCENE_METALFX"], "1")
        XCTAssertEqual(half["KEIRA_SCENE_METALFX_SCALE"], "0.5")

        let native = SceneRuntimeManager.providerResolutionEnvironment(for: .native)
        XCTAssertEqual(native["KEIRA_SCENE_DYNAMIC_RESOLUTION"], "0")
        XCTAssertEqual(native["KEIRA_SCENE_METALFX"], "0")
        XCTAssertEqual(native["KEIRA_SCENE_METALFX_SCALE"], "1.0")

        XCTAssertEqual(
            Set(automatic.keys),
            Set(["DYNAMIC_RESOLUTION", "METALFX", "METALFX_SCALE"].map {
                "KEIRA_SCENE_\($0)"
            })
        )
    }

    func testExplicitSceneQualityOptionsMapToRendererWork() {
        let options = SceneQualityOptions(
            antiAliasing: .msaa8x,
            postProcessing: false,
            textureQuality: .medium,
            shadows: false,
            volumetricLighting: false,
            reflections: false
        )
        let environment = SceneRuntimeManager.providerSceneQualityEnvironment(for: options)
        XCTAssertEqual(environment["KEIRA_SCENE_MSAA"], "8")
        XCTAssertEqual(environment["KEIRA_SCENE_POST_PROCESSING"], "0")
        XCTAssertEqual(environment["KEIRA_SCENE_HDR_POST_PROCESSING"], "0")
        XCTAssertEqual(SceneRuntimeManager.providerSceneQualityEnvironment(for: .init())["KEIRA_SCENE_HDR_POST_PROCESSING"], "1")
        XCTAssertEqual(environment["KEIRA_SCENE_TEXTURE_MAX_DIMENSION"], "4096")
        XCTAssertEqual(environment["KEIRA_SCENE_SHADOWS"], "0")
        XCTAssertEqual(environment["KEIRA_SCENE_VOLUMETRIC_LIGHTING"], "0")
        XCTAssertEqual(environment["KEIRA_SCENE_REFLECTIONS"], "0")
    }

    func testRendererSnapshotValidationAcceptsOnlyBoundedDirectImageFiles() throws {
        try withTemporaryDirectory { directory in
            let root = directory.appendingPathComponent("SystemWallpaper", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let validURL = root.appendingPathComponent("capture.png", isDirectory: false)
            let validData = try XCTUnwrap(Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            ))
            try validData.write(to: validURL)

            XCTAssertEqual(
                SceneRuntimeManager.validatedRendererSnapshotData(
                    at: validURL,
                    allowedRoot: root
                ),
                validData
            )

            let outsideURL = directory.appendingPathComponent("outside.png", isDirectory: false)
            try validData.write(to: outsideURL)
            let symlinkURL = root.appendingPathComponent("symlink.png", isDirectory: false)
            try FileManager.default.createSymbolicLink(
                at: symlinkURL,
                withDestinationURL: outsideURL
            )
            XCTAssertNil(SceneRuntimeManager.validatedRendererSnapshotData(
                at: symlinkURL,
                allowedRoot: root
            ))

            let corruptURL = root.appendingPathComponent("corrupt.png", isDirectory: false)
            try Data("not a PNG".utf8).write(to: corruptURL)
            XCTAssertNil(SceneRuntimeManager.validatedRendererSnapshotData(
                at: corruptURL,
                allowedRoot: root
            ))

            let oversizedURL = root.appendingPathComponent("oversized.png", isDirectory: false)
            XCTAssertTrue(FileManager.default.createFile(
                atPath: oversizedURL.path,
                contents: Data()
            ))
            let handle = try FileHandle(forWritingTo: oversizedURL)
            try handle.truncate(atOffset: UInt64(128 * 1_024 * 1_024 + 1))
            try handle.close()
            XCTAssertNil(SceneRuntimeManager.validatedRendererSnapshotData(
                at: oversizedURL,
                allowedRoot: root
            ))
        }
    }

    func testReadyProviderHandsOffFirstFrameSnapshotOnceAndRemovesTemporaryFile() async throws {
        try await withTemporaryDirectory { home in
            let launchLogURL = home.appendingPathComponent("provider-launches.log")
            let firstProject = try makeSceneProject(in: home, directoryName: "project-a")
            let secondProject = try makeSceneProject(in: home, directoryName: "project-b")
            let snapshotData = try XCTUnwrap(Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            ))
            let applicationURL = try makeProviderApplication(
                in: home,
                marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launchLogURL,
                    fallbackSnapshotData: snapshotData,
                    fallbackSnapshotManifestURL: firstProject.directoryURL
                        .appendingPathComponent("project.json", isDirectory: false)
                )
            )
            let assetsURL = try makeAssets(in: home)
            let storagePaths = KeiraFileSystemPaths(homeDirectory: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home),
                storagePaths: storagePaths
            )
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launchLogURL)
            }

            try await apply(
                firstProject,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )

            XCTAssertEqual(manager.takeRenderedSnapshotData(), snapshotData)
            XCTAssertNil(
                manager.takeRenderedSnapshotData(),
                "a consumed renderer snapshot must not be exposed twice"
            )
            try assertNoTemporaryRendererSnapshots(in: storagePaths.systemWallpaperSnapshotsDirectory)

            try await apply(
                secondProject,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )

            XCTAssertNil(
                manager.takeRenderedSnapshotData(),
                "an apply without a new renderer snapshot must not reuse the previous frame"
            )
            try assertNoTemporaryRendererSnapshots(in: storagePaths.systemWallpaperSnapshotsDirectory)
        }
    }

    func testLocatorRequiresProtocolMarkerAndFindsSteamAssets() throws {
        try withTemporaryDirectory { home in
            let applicationURL = try makeProviderApplication(in: home, marked: false)
            let assetsURL = try makeAssets(in: home)
            let locator = SceneRuntimeLocator(homeDirectory: home)

            XCTAssertNil(locator.resolveRuntimeApplication(explicitPath: applicationURL.path))
            XCTAssertEqual(
                locator.resolveAssetsDirectory(
                    explicitPath: assetsURL.path,
                    customLibraryRoots: []
                ),
                assetsURL.resolvingSymlinksInPath()
            )

            try writeUTF8(
                "1\n",
                to: applicationURL
                    .appendingPathComponent("Contents/Resources", isDirectory: true)
                    .appendingPathComponent(SceneRuntimeLocator.protocolMarkerName)
            )
            XCTAssertEqual(
                locator.resolveRuntimeApplication(explicitPath: applicationURL.path),
                applicationURL.resolvingSymlinksInPath()
            )
        }
    }

    private func writeNativeManifest(in application: URL) throws {
        try writeJSON([
            "schemaVersion": 2, "protocolVersion": 1, "implementation": "KeiraRenderer",
            "componentIdentifier": SceneRendererComponentManifest.componentIdentifier,
            "componentVersion": "0.1.0", "license": "MIT",
        ], to: application.appendingPathComponent("Contents/Resources/KeiraSceneRenderer.json"))
    }

    func testBundledNativeProviderCanLaunchWithoutSteamAndPrefersAvailableAssets() async throws {
        try await withTemporaryDirectory { home in
            let host = home.appendingPathComponent("Keira.app")
            let launches = home.appendingPathComponent("launches")
            let roots = home.appendingPathComponent("asset-roots")
            var behavior = ProviderBehavior(launchLogURL: launches)
            behavior.assetsLogURL = roots
            let provider = try makeProviderApplication(
                in: host.appendingPathComponent("Contents/Helpers"), marked: true, behavior: behavior
            )
            try writeNativeManifest(in: provider)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home, applicationBundleURL: host),
                storagePaths: KeiraFileSystemPaths(homeDirectory: home)
            )
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launches)
            }
            let state = manager.availability(runtimePath: "", assetsPath: "", customLibraryRoots: [])
            XCTAssertTrue(state.isReady)
            XCTAssertNil(state.assetsDirectoryURL)
            let project = try makeSceneProject(in: home, directoryName: "standalone")
            try await apply(project, to: manager, runtimePath: "", assetsPath: "")
            XCTAssertEqual(try String(contentsOf: roots, encoding: .utf8), "unset\n")
            let assets = try makeAssets(in: home)
            let second = try makeSceneProject(in: home, directoryName: "with-assets")
            try await apply(second, to: manager, runtimePath: "", assetsPath: assets.path)
            XCTAssertEqual(try String(contentsOf: roots, encoding: .utf8),
                           "unset\n\(assets.resolvingSymlinksInPath().path)\n")
        }
    }

    func testUnbundledAndLegacyProvidersStillRequireAssets() throws {
        try withTemporaryDirectory { home in
            let host = home.appendingPathComponent("Keira.app")
            let provider = try makeProviderApplication(in: host.appendingPathComponent("Contents/Helpers"), marked: true)
            let bundled = SceneRuntimeLocator(homeDirectory: home, applicationBundleURL: host)
            XCTAssertEqual(bundled.availability(runtimePath: "", assetsPath: "", customLibraryRoots: []).setupError,
                           .assetsNotFound)
            try writeJSON(rendererComponentManifestObject(),
                          to: provider.appendingPathComponent("Contents/Resources/KeiraSceneRenderer.json"))
            XCTAssertEqual(bundled.availability(runtimePath: "", assetsPath: "", customLibraryRoots: []).setupError,
                           .assetsNotFound)
            let external = try makeProviderApplication(in: home, marked: true)
            try writeNativeManifest(in: external)
            let locator = SceneRuntimeLocator(homeDirectory: home, applicationBundleURL: nil)
            XCTAssertEqual(locator.availability(runtimePath: external.path, assetsPath: "", customLibraryRoots: []).setupError,
                           .assetsNotFound)
            let assets = try makeAssets(in: home)
            XCTAssertTrue(locator.availability(runtimePath: external.path, assetsPath: assets.path,
                                               customLibraryRoots: []).isReady)
        }
    }

    func testMissingSceneResourcesKeepFilenameAndOfferRecovery() {
        let reason = SceneRuntimeError.providerRejected("Missing scene resource fonts/test.ttf.").localizedDescription
        XCTAssertTrue(reason.contains("fonts/test.ttf"))
        XCTAssertTrue(reason.contains("Settings → Scene Wallpapers"))
        XCTAssertFalse(SceneRuntimeError.providerRejected("Invalid scene package.").localizedDescription.contains("Settings"))
    }

    func testLocatorSurfacesStructurallyValidRendererBuildMetadata() throws {
        try withTemporaryDirectory { home in
            let applicationURL = try makeProviderApplication(in: home, marked: true)
            let assetsURL = try makeAssets(in: home)
            try writeJSON(
                rendererComponentManifestObject(),
                to: applicationURL
                    .appendingPathComponent("Contents/Resources", isDirectory: true)
                    .appendingPathComponent(SceneRendererComponentManifest.resourceName)
            )

            let availability = SceneRuntimeLocator(homeDirectory: home).availability(
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path,
                customLibraryRoots: []
            )

            XCTAssertEqual(
                availability.runtimeApplicationURL,
                applicationURL.resolvingSymlinksInPath()
            )
            XCTAssertEqual(
                availability.rendererComponent?.componentIdentifier,
                SceneRendererComponentManifest.componentIdentifier
            )
            XCTAssertEqual(availability.rendererComponent?.componentVersion, "1")
            XCTAssertEqual(availability.rendererComponent?.patches?.count, 8)
            XCTAssertEqual(availability.rendererComponent?.abbreviatedGlslangCommit, "b775500a")
            XCTAssertEqual(availability.rendererComponent?.abbreviatedSpirvCrossCommit, "ad4d0222")
        }
    }

    func testLegacyManifestStillRequiresValidation() throws {
        try withTemporaryDirectory { home in
            let application = try makeProviderApplication(in: home, marked: true)
            let manifest = application.appendingPathComponent("Contents/Resources/KEIRASceneRenderer.json")
            let locator = SceneRuntimeLocator(homeDirectory: home)
            try writeJSON(rendererComponentManifestObject(), to: manifest)
            XCTAssertEqual(locator.rendererComponentManifest(for: application)?.schemaVersion, 1)
            try writeUTF8("{}", to: manifest)
            XCTAssertNil(locator.resolveRuntimeApplication(explicitPath: application.path))
        }
    }

    func testLocatorExplainsProviderRejectedForInvalidRendererManifest() throws {
        try withTemporaryDirectory { home in
            let applicationURL = try makeProviderApplication(in: home, marked: true)
            let assetsURL = try makeAssets(in: home)
            var manifest = rendererComponentManifestObject()
            manifest["schemaVersion"] = 2
            try writeJSON(
                manifest,
                to: applicationURL
                    .appendingPathComponent("Contents/Resources", isDirectory: true)
                    .appendingPathComponent(SceneRendererComponentManifest.resourceName)
            )

            let locator = SceneRuntimeLocator(homeDirectory: home)
            XCTAssertNil(locator.resolveRuntimeApplication(explicitPath: applicationURL.path))

            let availability = locator.availability(
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path,
                customLibraryRoots: []
            )
            XCTAssertNil(availability.runtimeApplicationURL)
            XCTAssertNil(availability.rendererComponent)
            XCTAssertEqual(
                availability.runtimeRejectionReason,
                .invalidRendererComponentManifest
            )
        }
    }

    func testLocatorUsesKeiraDefaultStorage() throws {
        try withTemporaryDirectory { home in
            let paths = KeiraFileSystemPaths(homeDirectory: home)
            let canonicalApplication = try makeProviderApplication(
                in: paths.sceneRuntimeDirectory,
                marked: true
            )
            let locator = SceneRuntimeLocator(homeDirectory: home)

            XCTAssertEqual(
                locator.resolveRuntimeApplication(explicitPath: ""),
                canonicalApplication.resolvingSymlinksInPath()
            )
        }
    }

    func testLocatorPrefersBundledRendererOverExternalOverride() throws {
        try withTemporaryDirectory { home in
            let applicationBundleURL = home.appendingPathComponent("Keira.app", isDirectory: true)
            let helpersURL = applicationBundleURL.appendingPathComponent(
                "Contents/Helpers",
                isDirectory: true
            )
            let stagedProviderURL = try makeProviderApplication(in: helpersURL, marked: true)
            let bundledProviderURL = helpersURL.appendingPathComponent(
                "KeiraSceneRenderer.app",
                isDirectory: true
            )
            try FileManager.default.moveItem(at: stagedProviderURL, to: bundledProviderURL)
            let externalProviderURL = try makeProviderApplication(
                in: home.appendingPathComponent("external", isDirectory: true),
                marked: true
            )

            let locator = SceneRuntimeLocator(
                homeDirectory: home,
                applicationBundleURL: applicationBundleURL
            )

            XCTAssertEqual(
                locator.resolveRuntimeApplication(explicitPath: externalProviderURL.path),
                bundledProviderURL.resolvingSymlinksInPath()
            )
        }
    }

    func testManagerWaitsForProviderHandshakeAndControlsExactChild() async throws {
        try await withTemporaryDirectory { home in
            let applicationURL = try makeProviderApplication(in: home, marked: true)
            let assetsURL = try makeAssets(in: home)
            let projectURL = home.appendingPathComponent("project", isDirectory: true)
            try writeUTF8(
                #"{"title":"Fixture","type":"scene","file":"scene.json"}"#,
                to: projectURL.appendingPathComponent("project.json")
            )
            try writeUTF8("PKGV0001", to: projectURL.appendingPathComponent("scene.pkg"))
            let project = try ProjectParser().parse(directoryURL: projectURL)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )

            try await manager.apply(
                project: project,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path,
                customLibraryRoots: [],
                frameRate: 30,
                quality: .high,
                scaling: .fill,
                muted: true,
                allowsInteraction: false,
                allowsAudioResponse: false,
                allowsSceneScripts: false,
                userProperties: [:]
            )

            XCTAssertTrue(manager.isRunning)
            manager.pause()
            manager.play()
            XCTAssertTrue(manager.isRunning)
            manager.stopAndRelease()
            XCTAssertFalse(manager.isRunning)
        }
    }

    func testProviderLaunchesUseIsolatedDiagnosticLogs() async throws {
        try await withTemporaryDirectory { home in
            let applicationURL = try makeProviderApplication(in: home, marked: true)
            let assetsURL = try makeAssets(in: home)
            let project = try makeSceneProject(in: home, directoryName: "project")
            let storagePaths = KeiraFileSystemPaths(homeDirectory: home)
            let firstManager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home),
                storagePaths: storagePaths
            )
            let secondManager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home),
                storagePaths: storagePaths
            )
            defer {
                firstManager.stopAndRelease()
                secondManager.stopAndRelease()
            }

            try await apply(
                project,
                to: firstManager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )
            try await apply(
                project,
                to: secondManager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )

            let logURLs = try FileManager.default.contentsOfDirectory(
                at: storagePaths.sceneRuntimeLogsDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
            )
            XCTAssertEqual(logURLs.count, 2)
            XCTAssertEqual(Set(logURLs.map(\.lastPathComponent)).count, 2)
            for logURL in logURLs {
                let values = try logURL.resourceValues(forKeys: [
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                ])
                XCTAssertTrue(logURL.lastPathComponent.hasPrefix("scene-runtime-"))
                XCTAssertEqual(logURL.pathExtension, "log")
                XCTAssertEqual(values.isRegularFile, true)
                XCTAssertNotEqual(values.isSymbolicLink, true)
            }
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: storagePaths.sceneLogURL.path),
                "new providers must not share and truncate the legacy log file"
            )
        }
    }

    func testManagerAcceptsManifestSelectedGIFScenePackage() async throws {
        try await withTemporaryDirectory { home in
            let project = try makeSceneProject(
                in: home,
                directoryName: "gif-project",
                entryFile: "gifscene.json",
                packageFile: "gifscene.pkg"
            )
            let applicationURL = try makeProviderApplication(in: home, marked: true)
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer { manager.stopAndRelease() }

            try await apply(
                project,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )

            XCTAssertTrue(manager.isRunning)
        }
    }

    func testManagerAcceptsLooseSceneOnlyWhenMatchingPackageIsAbsent() async throws {
        try await withTemporaryDirectory { home in
            let project = try makeSceneProject(in: home, directoryName: "unpacked", entryFile: "loose.json")
            let entry = try XCTUnwrap(project.entryURL)
            try writeUTF8(#"{"objects":[]}"#, to: entry)
            XCTAssertTrue(project.canApply)
            let applicationURL = try makeProviderApplication(in: home, marked: true)
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(locator: SceneRuntimeLocator(homeDirectory: home))
            defer { manager.stopAndRelease() }
            try await apply(project, to: manager, runtimePath: applicationURL.path, assetsPath: assetsURL.path)
            XCTAssertTrue(manager.isRunning)
            let package = try XCTUnwrap(project.scenePackageURL)
            try FileManager.default.createSymbolicLink(at: package, withDestinationURL: entry)
            XCTAssertFalse(project.canApply)
        }
    }

    func testManagerRequiresPackageMatchingManifestSelectedEntry() async throws {
        try await withTemporaryDirectory { home in
            let project = try makeSceneProject(
                in: home,
                directoryName: "mismatched-project",
                entryFile: "gifscene.json",
                packageFile: "scene.pkg"
            )
            let applicationURL = try makeProviderApplication(in: home, marked: true)
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer { manager.stopAndRelease() }

            do {
                try await apply(
                    project,
                    to: manager,
                    runtimePath: applicationURL.path,
                    assetsPath: assetsURL.path
                )
                XCTFail("a non-matching Scene package was accepted")
            } catch {
                XCTAssertEqual(
                    error as? SceneRuntimeError,
                    .invalidProject("gifscene.pkg is missing or is a symbolic link")
                )
            }
            XCTAssertFalse(manager.isRunning)
        }
    }

    func testManagerRejectsSymlinkedManifestSelectedPackage() async throws {
        try await withTemporaryDirectory { home in
            let projectURL = home.appendingPathComponent("symlink-project", isDirectory: true)
            try writeUTF8(
                #"{"title":"Fixture","type":"scene","file":"gifscene.json"}"#,
                to: projectURL.appendingPathComponent("project.json")
            )
            let packageTargetURL = home.appendingPathComponent("outside.pkg")
            try writeUTF8("PKGV0001", to: packageTargetURL)
            try FileManager.default.createSymbolicLink(
                at: projectURL.appendingPathComponent("gifscene.pkg"),
                withDestinationURL: packageTargetURL
            )
            let project = try ProjectParser().parse(directoryURL: projectURL)
            let applicationURL = try makeProviderApplication(in: home, marked: true)
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer { manager.stopAndRelease() }

            do {
                try await apply(
                    project,
                    to: manager,
                    runtimePath: applicationURL.path,
                    assetsPath: assetsURL.path
                )
                XCTFail("a symlinked Scene package was accepted")
            } catch {
                XCTAssertEqual(
                    error as? SceneRuntimeError,
                    .invalidProject("gifscene.pkg is missing or is a symbolic link")
                )
            }
            XCTAssertFalse(manager.isRunning)
        }
    }

    func testManagerRejectsManifestSelectedEntryOutsideProjectDirectory() async throws {
        try await withTemporaryDirectory { home in
            let projectURL = home.appendingPathComponent("escaping-project", isDirectory: true)
            try writeUTF8(
                #"{"title":"Fixture","type":"scene","file":"../outside.json"}"#,
                to: projectURL.appendingPathComponent("project.json")
            )
            let project = WallpaperProject(
                id: "escaping-project",
                directoryURL: projectURL,
                title: "Fixture",
                kind: .scene
            )
            let applicationURL = try makeProviderApplication(in: home, marked: true)
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer { manager.stopAndRelease() }

            do {
                try await apply(
                    project,
                    to: manager,
                    runtimePath: applicationURL.path,
                    assetsPath: assetsURL.path
                )
                XCTFail("an escaping manifest entry was accepted")
            } catch {
                XCTAssertEqual(
                    error as? SceneRuntimeError,
                    .invalidProject("project.json does not select a safe Scene entry file")
                )
            }
            XCTAssertFalse(manager.isRunning)
        }
    }

    func testLivePropertyCommandsReachTheReadyProviderWithoutRelaunching() async throws {
        try await withTemporaryDirectory { home in
            let launchLogURL = home.appendingPathComponent("provider-launches.log")
            let commandLogURL = home.appendingPathComponent("provider-commands.log")
            let project = try makeSceneProject(in: home, directoryName: "project")
            let applicationURL = try makeProviderApplication(
                in: home,
                marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launchLogURL,
                    livePropertyCommandLogURL: commandLogURL
                )
            )
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launchLogURL)
            }

            try await apply(
                project,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )
            let originalLaunch = try XCTUnwrap(launchRecords(at: launchLogURL).first)
            XCTAssertTrue(SceneRuntimeManager.activeProviderPIDs.contains(originalLaunch.pid))
            XCTAssertTrue(manager.supportsLiveUserProperties)

            XCTAssertTrue(manager.applyUserProperties([
                "brightness": .number(0.25),
                "mode": .number(1),
                "meteor": .bool(false),
                "name": .string("Zoë Finch"),
                "caption": .string(""),
                "unsafe-key": .string("ignored"),
            ]))
            try await waitUntil("a live property command reaches provider stdin") {
                (try? String(contentsOf: commandLogURL, encoding: .utf8).isEmpty == false) == true
            }

            let line = try XCTUnwrap(
                String(contentsOf: commandLogURL, encoding: .utf8)
                    .split(separator: "\n")
                    .first
            )
            let command = try JSONDecoder().decode(
                LivePropertyCommand.self,
                from: Data(line.utf8)
            )
            XCTAssertEqual(command.command, "set-user-properties-v1")
            XCTAssertEqual(command.properties, [
                "brightness": "0.25",
                "mode": "1",
                "meteor": "false",
                "name": "Zoë Finch",
                "caption": "",
            ])
            XCTAssertEqual(launchRecords(at: launchLogURL).count, 1)
            XCTAssertTrue(processIsRunning(originalLaunch.pid))
        }
    }

    func testLegacyProviderDeclinesLivePropertyUpdates() async throws {
        try await withTemporaryDirectory { home in
            let applicationURL = try makeProviderApplication(in: home, marked: true)
            let assetsURL = try makeAssets(in: home)
            let project = try makeSceneProject(in: home, directoryName: "project")
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer { manager.stopAndRelease() }

            try await apply(
                project,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )

            XCTAssertFalse(manager.supportsLiveUserProperties)
            XCTAssertFalse(manager.applyUserProperties(["meteor": .bool(false)]))
        }
    }

    func testEightScenesWithDifferentFramingReuseOneProviderAndResetTheLastCrop() async throws {
        try await withTemporaryDirectory { home in
            let launches = home.appendingPathComponent("launches")
            let commands = home.appendingPathComponent("commands")
            var behavior = ProviderBehavior(launchLogURL: launches, liveProjectSwitchCommandLogURL: commands)
            behavior.advertisesLivePresentation = true
            let app = try makeProviderApplication(in: home, marked: true, behavior: behavior)
            let assets = try makeAssets(in: home)
            let manager = SceneRuntimeManager(locator: SceneRuntimeLocator(homeDirectory: home))
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launches)
            }
            for i in 0..<8 {
                let scene = try makeSceneProject(in: home, directoryName: "project-\(i)")
                let frame = i == 7 ? WallpaperPresentation.default :
                    WallpaperPresentation(scaling: .free, horizontalPosition: Double(i) / 10, zoom: 1.5,
                                          imageFilter: .neonTrace, imageFilterStrength: 0.42)
                try await apply(scene, to: manager, runtimePath: app.path, assetsPath: assets.path,
                                scaling: frame.scaling, presentation: frame)
            }
            let lines = try String(contentsOf: commands, encoding: .utf8).split(separator: "\n")
            XCTAssertEqual(lines.count, 7, "Each switch should carry its own framing")
            let frames = try lines.map { line in
                let load = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
                XCTAssertEqual(load["command"] as? String, "load-project-v1")
                return try XCTUnwrap(load["presentation"] as? [String: Any])
            }
            XCTAssertEqual(frames.first?["horizontalPosition"] as? Double, 0.1)
            XCTAssertEqual(frames.first?["imageFilter"] as? String, WallpaperImageFilter.neonTrace.rawValue)
            XCTAssertEqual(frames.first?["imageFilterStrength"] as? Double, 0.42)
            let reset = try XCTUnwrap(frames.last)
            XCTAssertEqual(reset["imageFilter"] as? String, "none")
            XCTAssertEqual(reset["imageFilterStrength"] as? Double, 1)
            XCTAssertEqual(reset["freeFraming"] as? Bool, false)
            XCTAssertEqual(reset["zoom"] as? Double, 1)
            XCTAssertEqual(launchRecords(at: launches).count, 1)
        }
    }

    func testEditorSwitchUsesReplacementPreviewSurface() async throws {
        try await withTemporaryDirectory { home in
            let launches = home.appendingPathComponent("launches.log")
            let commands = home.appendingPathComponent("switches.log")
            let provider = try makeProviderApplication(in: home, marked: true,
                behavior: ProviderBehavior(launchLogURL: launches, liveProjectSwitchCommandLogURL: commands))
            let assets = try makeAssets(in: home)
            let manager = SceneRuntimeManager(locator: SceneRuntimeLocator(homeDirectory: home))
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launches)
            }
            for (directory, expected) in [("preview-a", UInt32(101)), ("preview-b", UInt32(102))] {
                let project = try makeSceneProject(in: home, directoryName: directory)
                try await manager.apply(project: project, runtimePath: provider.path, assetsPath: assets.path,
                    customLibraryRoots: [], frameRate: 30, quality: .high, scaling: .fill, muted: true,
                    allowsInteraction: false, allowsAudioResponse: false, allowsSceneScripts: false,
                    userProperties: [:], presentation: .default, renditionPixelSize: CGSize(width: 640, height: 360),
                    previewSurface: true)
                XCTAssertEqual(manager.previewSurfaceID, expected)
            }
            XCTAssertEqual(launchRecords(at: launches).count, 1)
        }
    }

    func testSecondApplyUsesLiveProjectSwitchWithoutRelaunching() async throws {
        try await withTemporaryDirectory { home in
            let launchLogURL = home.appendingPathComponent("provider-launches.log")
            let commandLogURL = home.appendingPathComponent("provider-switches.log")
            let firstProject = try makeSceneProject(in: home, directoryName: "project-a")
            let secondProject = try makeSceneProject(in: home, directoryName: "project-b")
            let applicationURL = try makeProviderApplication(
                in: home,
                marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launchLogURL,
                    liveProjectSwitchCommandLogURL: commandLogURL
                )
            )
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launchLogURL)
            }

            try await apply(
                firstProject,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )
            let originalLaunch = try XCTUnwrap(launchRecords(at: launchLogURL).first)

            try await apply(
                secondProject,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path,
                scaling: .fit
            )

            let line = try XCTUnwrap(
                String(contentsOf: commandLogURL, encoding: .utf8)
                    .split(separator: "\n")
                    .last
            )
            let command = try JSONDecoder().decode(
                LiveProjectSwitchCommand.self,
                from: Data(line.utf8)
            )
            XCTAssertEqual(command.command, "load-project-v1")
            XCTAssertEqual(
                command.projectManifestPath,
                secondProject.directoryURL.appendingPathComponent("project.json").path
            )
            XCTAssertFalse(command.requestToken.isEmpty)
            XCTAssertTrue(command.muted)
            XCTAssertEqual(command.outputScalingMode, 1)
            XCTAssertEqual(command.properties, [:])
            XCTAssertEqual(launchRecords(at: launchLogURL).count, 1)
            XCTAssertTrue(processIsRunning(originalLaunch.pid))

            manager.pause()
            manager.play()
            XCTAssertTrue(manager.isRunning)
        }
    }

    func testIncompatibleRenderSettingsUseExactChildRelaunchFallback() async throws {
        try await withTemporaryDirectory { home in
            let launchLogURL = home.appendingPathComponent("provider-launches.log")
            let commandLogURL = home.appendingPathComponent("provider-switches.log")
            let firstProject = try makeSceneProject(in: home, directoryName: "project-a")
            let secondProject = try makeSceneProject(in: home, directoryName: "project-b")
            let applicationURL = try makeProviderApplication(
                in: home,
                marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launchLogURL,
                    liveProjectSwitchCommandLogURL: commandLogURL
                )
            )
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launchLogURL)
            }

            try await apply(
                firstProject,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )
            let originalLaunch = try XCTUnwrap(launchRecords(at: launchLogURL).first)
            try await apply(
                secondProject,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path,
                quality: .low
            )

            XCTAssertEqual(launchRecords(at: launchLogURL).count, 2)
            XCTAssertFalse(processIsRunning(originalLaunch.pid))
            XCTAssertFalse(FileManager.default.fileExists(atPath: commandLogURL.path))
            XCTAssertTrue(manager.isRunning)
        }
    }

    func testDisplayTopologyChangeRelaunchesProviderWithFreshWindowGeometry() async throws {
        try await withTemporaryDirectory { home in
            let launchLogURL = home.appendingPathComponent("provider-launches.log")
            let commandLogURL = home.appendingPathComponent("provider-switches.log")
            let project = try makeSceneProject(in: home, directoryName: "project")
            let applicationURL = try makeProviderApplication(
                in: home,
                marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launchLogURL,
                    liveProjectSwitchCommandLogURL: commandLogURL
                )
            )
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launchLogURL)
            }

            try await apply(
                project,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )
            let originalLaunch = try XCTUnwrap(launchRecords(at: launchLogURL).first)

            manager.displayTopologyDidChange()
            try await apply(
                project,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )

            XCTAssertEqual(launchRecords(at: launchLogURL).count, 2)
            XCTAssertFalse(processIsRunning(originalLaunch.pid))
            XCTAssertFalse(FileManager.default.fileExists(atPath: commandLogURL.path))
            XCTAssertTrue(manager.isRunning)
        }
    }

    func testBatteryLimitsApplyOnResumeAndRestorePriorSceneSettingsOnAC() async throws {
        try await withTemporaryDirectory { home in
            let launchLogURL = home.appendingPathComponent("provider-launches.log")
            let limitsLogURL = home.appendingPathComponent("render-limits.log")
            let signalsLogURL = home.appendingPathComponent("playback-signals.log")
            let project = try makeSceneProject(in: home, directoryName: "project")
            let applicationURL = try makeProviderApplication(
                in: home,
                marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launchLogURL,
                    signalLogURL: signalsLogURL,
                    renderLimitsLogURL: limitsLogURL
                )
            )
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(locator: SceneRuntimeLocator(homeDirectory: home))
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launchLogURL)
            }

            try await apply(
                project,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path,
                frameRate: .fps120
            )
            let originalLaunch = try XCTUnwrap(launchRecords(at: launchLogURL).first)
            manager.pause()
            manager.batteryRenderLimits = BatteryRenderLimits()
            try await waitUntil("the original provider pauses") {
                signalRecords(at: signalsLogURL).contains("pause")
            }
            XCTAssertEqual(launchRecords(at: launchLogURL).count, 1)

            manager.play()
            try await waitUntil("the provider resumes with the battery cap") {
                launchRecords(at: launchLogURL).count == 2
                    && signalRecords(at: signalsLogURL).suffix(1) == ["resume"][...]
            }
            XCTAssertFalse(processIsRunning(originalLaunch.pid))

            manager.batteryRenderLimits = nil
            manager.play()
            try await waitUntil("the provider restores AC settings") {
                signalRecords(at: limitsLogURL).count == 3
            }
            XCTAssertEqual(signalRecords(at: limitsLogURL), ["120|1.0|1", "15|0.5|0", "120|1.0|1"])
            XCTAssertEqual(
                Set(launchRecords(at: launchLogURL).map(\.manifestPath)),
                [originalLaunch.manifestPath]
            )
        }
    }

    func testProviderRejectedLiveSwitchPreservesOriginalProcess() async throws {
        try await withTemporaryDirectory { home in
            let launchLogURL = home.appendingPathComponent("provider-launches.log")
            let commandLogURL = home.appendingPathComponent("provider-switches.log")
            let firstProject = try makeSceneProject(in: home, directoryName: "project-a")
            let rejectedProject = try makeSceneProject(in: home, directoryName: "project-b")
            let applicationURL = try makeProviderApplication(
                in: home,
                marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launchLogURL,
                    liveProjectSwitchCommandLogURL: commandLogURL,
                    projectSwitchErrorMessage: "fixture rejected replacement"
                )
            )
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launchLogURL)
            }

            try await apply(
                firstProject,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )
            let originalLaunch = try XCTUnwrap(launchRecords(at: launchLogURL).first)

            do {
                try await apply(
                    rejectedProject,
                    to: manager,
                    runtimePath: applicationURL.path,
                    assetsPath: assetsURL.path
                )
                XCTFail("provider-rejected live switch unexpectedly succeeded")
            } catch {
                XCTAssertEqual(
                    error as? SceneRuntimeError,
                    .providerRejected("fixture rejected replacement")
                )
            }

            XCTAssertEqual(launchRecords(at: launchLogURL).count, 1)
            XCTAssertTrue(processIsRunning(originalLaunch.pid))
            manager.play()
            XCTAssertTrue(manager.isRunning)
        }
    }

    func testPauseIntentDuringRejectedLiveSwitchIsNotRolledBack() async throws {
        try await withTemporaryDirectory { home in
            let launchLogURL = home.appendingPathComponent("provider-launches.log")
            let commandLogURL = home.appendingPathComponent("provider-switches.log")
            let signalLogURL = home.appendingPathComponent("provider-signals.log")
            let switchGateURL = home.appendingPathComponent("allow-live-switch")
            let firstProject = try makeSceneProject(in: home, directoryName: "project-a")
            let rejectedProject = try makeSceneProject(in: home, directoryName: "project-b")
            let applicationURL = try makeProviderApplication(
                in: home,
                marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launchLogURL,
                    signalLogURL: signalLogURL,
                    liveProjectSwitchCommandLogURL: commandLogURL,
                    liveProjectSwitchReadinessGateURL: switchGateURL,
                    projectSwitchErrorMessage: "fixture rejected replacement"
                )
            )
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer {
                try? writeUTF8("release\n", to: switchGateURL)
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launchLogURL)
            }

            try await apply(
                firstProject,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )
            let originalLaunch = try XCTUnwrap(launchRecords(at: launchLogURL).first)
            let rejectedApply = Task { @MainActor in
                try await self.apply(
                    rejectedProject,
                    to: manager,
                    runtimePath: applicationURL.path,
                    assetsPath: assetsURL.path
                )
            }
            try await waitUntil("the provider receives the rejected live switch") {
                self.commandLog(at: commandLogURL).contains("\"command\":\"load-project-v1\"")
            }

            manager.pause()
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertFalse(signalRecords(at: signalLogURL).contains("pause"))
            try writeUTF8("release\n", to: switchGateURL)

            let result = await rejectedApply.result
            guard case .failure(let error) = result else {
                return XCTFail("provider-rejected live switch unexpectedly succeeded")
            }
            XCTAssertEqual(
                error as? SceneRuntimeError,
                .providerRejected("fixture rejected replacement")
            )
            try await waitUntil("the deferred pause survives provider rejection") {
                self.signalRecords(at: signalLogURL).contains("pause")
            }
            XCTAssertTrue(processIsRunning(originalLaunch.pid))
            XCTAssertTrue(manager.isRunning)
        }
    }

    func testRapidSelectionKeepsOnlyTheLatestSceneAndReusesAnIssuedSwitch() async throws {
        try await withTemporaryDirectory { home in
            let suite = "Keira.SceneBrowsing.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let launches = home.appendingPathComponent("launches.log")
            let commands = home.appendingPathComponent("commands.log")
            let gate = home.appendingPathComponent("allow-switch")
            let first = try makeSceneProject(in: home, directoryName: "first")
            let second = try makeSceneProject(in: home, directoryName: "second")
            let third = try makeSceneProject(in: home, directoryName: "third")
            let app = try makeProviderApplication(
                in: home, marked: true,
                behavior: ProviderBehavior(launchLogURL: launches, liveProjectSwitchCommandLogURL: commands,
                                           liveProjectSwitchReadinessGateURL: gate)
            )
            let manager = SceneRuntimeManager(locator: SceneRuntimeLocator(homeDirectory: home))
            let settings = UserSettings(defaults: defaults)
            settings.showsMatureContent = true
            settings.enablesExperimentalSceneRuntime = true
            settings.sceneRuntimeApplicationPath = app.path
            settings.sceneAssetsDirectoryPath = try makeAssets(in: home).path
            settings.displayMode = .primaryDisplay
            settings.appliesWallpaperOnSelection = true
            settings.syncScreenSaver = false
            settings.syncSystemWallpaper = false
            let store = WallpaperStore(
                settings: settings,
                screenSaverHandoff: ScreenSaverHandoffWriter(fileURL: home.appendingPathComponent("handoff.json")),
                playbackMonitor: PlaybackPolicyMonitor(applicationSnapshotProvider: { .empty },
                                                       audioActivityProvider: { false }),
                sceneRuntime: SceneRuntimeCoordinator(primary: manager),
                startsAutomatically: false,
                propertyPersistence: WallpaperPropertyPersistence(fileURL: home.appendingPathComponent("properties.json")),
                presentationPersistence: WallpaperPresentationPersistence(fileURL: home.appendingPathComponent("presentation.json")),
                applicationRulesPersistence: ApplicationRulesPersistence(fileURL: home.appendingPathComponent("rules.json")),
                favoritesPersistence: WallpaperFavoritesPersistence(fileURL: home.appendingPathComponent("favorites.json")),
                hiddenPersistence: WallpaperHiddenPersistence(fileURL: home.appendingPathComponent("hidden.json")),
                playlistPersistence: PlaylistPersistence(fileURL: home.appendingPathComponent("playlists.json"))
            )
            defer {
                store.clearWallpaper()
                terminateFixtureProcesses(recordedIn: launches)
            }
            @MainActor func switches() -> [String] {
                commandLog(at: commands).split(separator: "\n").compactMap {
                    try? JSONDecoder().decode(LiveProjectSwitchCommand.self, from: Data($0.utf8)).projectManifestPath
                }
            }
            store.selectFromPlaylist(project: first)
            try await waitUntil("initial wallpaper") { store.appliedProjectID == first.id }
            // A quick round trip should never reach the renderer. Allow the main
            // actor to process the selection before returning to the active scene.
            store.selectFromPlaylist(project: third)
            XCTAssertEqual(store.applyingSceneProjectID, third.id)
            await Task.yield()
            store.selectFromPlaylist(project: first)
            XCTAssertEqual(store.applyLifecycle, .active(projectID: first.id))
            XCTAssertNil(store.applyingSceneProjectID)
            XCTAssertTrue(switches().isEmpty)

            let selectedAt = ContinuousClock.now
            store.selectFromPlaylist(project: second)
            try await waitUntil("switch issued") { switches().count == 1 }
            XCTAssertGreaterThanOrEqual(selectedAt.duration(to: .now), .milliseconds(250))
            store.selectFromPlaylist(project: third)
            store.selectFromPlaylist(project: second)
            store.applyFromPlaylistDoubleClick(second)
            try writeUTF8("", to: gate)
            try await waitUntil("second wallpaper") { store.appliedProjectID == second.id }
            XCTAssertEqual(switches(), [second.directoryURL.appendingPathComponent("project.json").path])

            try FileManager.default.removeItem(at: gate)
            store.selectFromPlaylist(project: third)
            try await waitUntil("next switch issued") { switches().last?.contains("/third/") == true }
            store.selectFromPlaylist(project: second)
            XCTAssertEqual(store.applyingSceneProjectID, second.id)
            // Hold the response beyond the cold-launch grace period. Cancelling
            // the warm command here would remove the only desktop window.
            try await Task.sleep(for: .seconds(1))
            XCTAssertTrue(manager.isRunning)
            XCTAssertTrue(store.isApplyingScene)
            try writeUTF8("", to: gate)
            try await waitUntil("returned to second wallpaper") { !store.isApplyingScene }
            XCTAssertEqual(store.applyLifecycle, .active(projectID: second.id))
            XCTAssertEqual(manager.configuredProjectID, second.id)
            XCTAssertEqual(settings.lastAppliedProjectID, second.id)
            XCTAssertEqual(launchRecords(at: launches).count, 1)

            // Return to a previously visited wallpaper whose manifest has
            // disappeared while the switch to the third wallpaper is in flight.
            try FileManager.default.removeItem(at: gate)
            let previousCount = switches().count
            store.selectFromPlaylist(project: third)
            try await waitUntil("switch before failed selection") { switches().count > previousCount }
            store.selectFromPlaylist(project: first)
            XCTAssertEqual(store.applyingSceneProjectID, first.id)
            try FileManager.default.removeItem(at: first.directoryURL.appendingPathComponent("project.json"))
            try writeUTF8("", to: gate)
            try await waitUntil("invalid replacement rejected") { !store.isApplyingScene }
            guard case .failed(let projectID, _) = store.applyLifecycle else {
                return XCTFail("Missing manifest should fail the queued switch")
            }
            XCTAssertEqual(projectID, first.id)
            XCTAssertEqual(store.appliedProjectID, third.id)
            XCTAssertEqual(settings.lastAppliedProjectID, third.id)
            XCTAssertEqual(manager.configuredProjectID, third.id)
            XCTAssertEqual(launchRecords(at: launches).count, 1)
        }
    }

    func testMenuMuteTogglesUseLiveCommandsWithoutReloadingScene() async throws {
        try await withTemporaryDirectory { home in
            let suite = "Keira.MenuMute.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let launches = home.appendingPathComponent("launches.log")
            let commands = home.appendingPathComponent("commands.log")
            let project = try makeSceneProject(in: home, directoryName: "scene")
            let app = try makeProviderApplication(
                in: home, marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launches,
                    liveProjectSwitchCommandLogURL: commands,
                    advertisesLiveMuted: true
                )
            )
            let manager = SceneRuntimeManager(locator: SceneRuntimeLocator(homeDirectory: home))
            let coordinator = SceneRuntimeCoordinator(primary: manager)
            let settings = UserSettings(defaults: defaults)
            settings.muteAudio = true
            settings.syncScreenSaver = false
            settings.syncSystemWallpaper = false
            let store = WallpaperStore(
                settings: settings,
                screenSaverHandoff: ScreenSaverHandoffWriter(fileURL: home.appendingPathComponent("handoff.json")),
                playbackMonitor: PlaybackPolicyMonitor(applicationSnapshotProvider: { .empty },
                                                       audioActivityProvider: { false }),
                sceneRuntime: coordinator,
                startsAutomatically: false,
                propertyPersistence: WallpaperPropertyPersistence(fileURL: home.appendingPathComponent("properties.json")),
                presentationPersistence: WallpaperPresentationPersistence(fileURL: home.appendingPathComponent("presentation.json")),
                applicationRulesPersistence: ApplicationRulesPersistence(fileURL: home.appendingPathComponent("rules.json")),
                favoritesPersistence: WallpaperFavoritesPersistence(fileURL: home.appendingPathComponent("favorites.json")),
                hiddenPersistence: WallpaperHiddenPersistence(fileURL: home.appendingPathComponent("hidden.json")),
                playlistPersistence: PlaylistPersistence(fileURL: home.appendingPathComponent("playlists.json"))
            )
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launches)
            }

            // A display can own a provider even without a default library selection.
            try await apply(project, to: manager, runtimePath: app.path, assetsPath: makeAssets(in: home).path)
            let original = try XCTUnwrap(launchRecords(at: launches).first)
            try await waitUntil("initial mute") { self.mutedCommands(at: commands).last?.muted == true }
            store.wallpaperMuteBinding.wrappedValue = false
            store.wallpaperMuteBinding.wrappedValue = true
            store.wallpaperMuteBinding.wrappedValue = false
            try await waitUntil("three menu toggles") {
                self.mutedCommands(at: commands).suffix(3).map(\.muted) == [false, true, false]
            }

            manager.mute()
            store.wallpaperMuteBinding.wrappedValue = true
            store.wallpaperMuteBinding.wrappedValue = false
            manager.play()
            try await waitUntil("policy mute and restore") {
                self.mutedCommands(at: commands).count >= 6
            }
            XCTAssertEqual(mutedCommands(at: commands).map(\.muted), [true, false, true, false, true, false])

            _ = coordinator.applyPresentation(.init(audioVolume: 0), muted: false, for: project)
            store.wallpaperMuteBinding.wrappedValue = true
            store.wallpaperMuteBinding.wrappedValue = false
            try await waitUntil("zero volume stays silent") {
                self.mutedCommands(at: commands).count >= 9
            }
            XCTAssertEqual(mutedCommands(at: commands).suffix(3).map(\.muted), [true, true, true])
            XCTAssertTrue(mutedCommands(at: commands).allSatisfy { $0.command == "set-muted-v1" })
            XCTAssertFalse(commandLog(at: commands).contains("load-project-v1"))
            XCTAssertEqual(launchRecords(at: launches).count, 1)
            XCTAssertTrue(processIsRunning(original.pid))
        }
    }

    func testUserMuteIntentDuringRejectedLiveSwitchIsNotRolledBack() async throws {
        try await withTemporaryDirectory { home in
            let launchLogURL = home.appendingPathComponent("provider-launches.log")
            let commandLogURL = home.appendingPathComponent("provider-switches.log")
            let switchGateURL = home.appendingPathComponent("allow-live-switch")
            let firstProject = try makeSceneProject(in: home, directoryName: "project-a")
            let rejectedProject = try makeSceneProject(in: home, directoryName: "project-b")
            let applicationURL = try makeProviderApplication(
                in: home,
                marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launchLogURL,
                    liveProjectSwitchCommandLogURL: commandLogURL,
                    liveProjectSwitchReadinessGateURL: switchGateURL,
                    projectSwitchErrorMessage: "fixture rejected replacement",
                    advertisesLiveMuted: true
                )
            )
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer {
                try? writeUTF8("release\n", to: switchGateURL)
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launchLogURL)
            }

            try await apply(
                firstProject,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )
            let originalLaunch = try XCTUnwrap(launchRecords(at: launchLogURL).first)
            let rejectedApply = Task { @MainActor in
                try await self.apply(
                    rejectedProject,
                    to: manager,
                    runtimePath: applicationURL.path,
                    assetsPath: assetsURL.path
                )
            }
            try await waitUntil("the provider receives the rejected live switch") {
                self.commandLog(at: commandLogURL).contains("\"command\":\"load-project-v1\"")
            }

            manager.setUserMuted(false)
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertFalse(mutedCommands(at: commandLogURL).contains { !$0.muted })
            try writeUTF8("release\n", to: switchGateURL)

            let result = await rejectedApply.result
            guard case .failure(let error) = result else {
                return XCTFail("provider-rejected live switch unexpectedly succeeded")
            }
            XCTAssertEqual(
                error as? SceneRuntimeError,
                .providerRejected("fixture rejected replacement")
            )
            try await waitUntil("the updated mute intent survives provider rejection") {
                self.mutedCommands(at: commandLogURL).contains { !$0.muted }
            }
            XCTAssertTrue(processIsRunning(originalLaunch.pid))
            XCTAssertTrue(manager.isRunning)
        }
    }

    func testOversizedLiveSwitchIsRejectedBeforeTheHealthyProviderIsTouched() async throws {
        try await withTemporaryDirectory { home in
            let launchLogURL = home.appendingPathComponent("provider-launches.log")
            let commandLogURL = home.appendingPathComponent("provider-switches.log")
            let firstProject = try makeSceneProject(in: home, directoryName: "project-a")
            let replacementProject = try makeSceneProject(in: home, directoryName: "project-b")
            let applicationURL = try makeProviderApplication(
                in: home,
                marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launchLogURL,
                    liveProjectSwitchCommandLogURL: commandLogURL
                )
            )
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launchLogURL)
            }

            try await apply(
                firstProject,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )
            let originalLaunch = try XCTUnwrap(launchRecords(at: launchLogURL).first)
            let tooManyProperties = Dictionary(uniqueKeysWithValues: (0 ..< 513).map {
                ("property_\($0)", JSONValue.string("value"))
            })

            do {
                try await apply(
                    replacementProject,
                    to: manager,
                    runtimePath: applicationURL.path,
                    assetsPath: assetsURL.path,
                    userProperties: tooManyProperties
                )
                XCTFail("oversized live switch unexpectedly succeeded")
            } catch {
                guard case .providerRejected = error as? SceneRuntimeError else {
                    return XCTFail("unexpected error: \(error)")
                }
            }

            XCTAssertEqual(launchRecords(at: launchLogURL).count, 1)
            XCTAssertTrue(processIsRunning(originalLaunch.pid))
            XCTAssertTrue(manager.isRunning)
            XCTAssertFalse(FileManager.default.fileExists(atPath: commandLogURL.path))
        }
    }

    func testPauseDuringLiveSwitchIsDeferredUntilFirstFrameReadiness() async throws {
        try await withTemporaryDirectory { home in
            let launchLogURL = home.appendingPathComponent("provider-launches.log")
            let commandLogURL = home.appendingPathComponent("provider-switches.log")
            let signalLogURL = home.appendingPathComponent("provider-signals.log")
            let switchGateURL = home.appendingPathComponent("allow-live-switch")
            let firstProject = try makeSceneProject(in: home, directoryName: "project-a")
            let replacementProject = try makeSceneProject(in: home, directoryName: "project-b")
            let applicationURL = try makeProviderApplication(
                in: home,
                marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launchLogURL,
                    signalLogURL: signalLogURL,
                    liveProjectSwitchCommandLogURL: commandLogURL,
                    liveProjectSwitchReadinessGateURL: switchGateURL
                )
            )
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launchLogURL)
            }

            try await apply(
                firstProject,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )
            let replacementTask = Task { @MainActor in
                try await self.apply(
                    replacementProject,
                    to: manager,
                    runtimePath: applicationURL.path,
                    assetsPath: assetsURL.path
                )
            }
            try await waitUntil("the provider receives the pending live switch") {
                (try? String(contentsOf: commandLogURL, encoding: .utf8).isEmpty == false) == true
            }

            manager.pause()
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertFalse(signalRecords(at: signalLogURL).contains("pause"))

            try writeUTF8("ready\n", to: switchGateURL)
            try await replacementTask.value
            try await waitUntil("the deferred pause reaches the ready replacement") {
                signalRecords(at: signalLogURL).contains("pause")
            }
            XCTAssertTrue(manager.isRunning)
        }
    }

    func testNewApplyCancelsPendingLiveSwitchWithoutOrphaningReplacement() async throws {
        try await withTemporaryDirectory { home in
            let launchLogURL = home.appendingPathComponent("provider-launches.log")
            let commandLogURL = home.appendingPathComponent("provider-switches.log")
            let neverReleaseSwitchURL = home.appendingPathComponent("allow-live-switch")
            let firstProject = try makeSceneProject(in: home, directoryName: "project-a")
            let supersededProject = try makeSceneProject(in: home, directoryName: "project-b")
            let finalProject = try makeSceneProject(in: home, directoryName: "project-c")
            let applicationURL = try makeProviderApplication(
                in: home,
                marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launchLogURL,
                    liveProjectSwitchCommandLogURL: commandLogURL,
                    liveProjectSwitchReadinessGateURL: neverReleaseSwitchURL
                )
            )
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launchLogURL)
            }

            try await apply(
                firstProject,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )
            let originalLaunch = try XCTUnwrap(launchRecords(at: launchLogURL).first)
            let supersededApply = Task { @MainActor in
                try await self.apply(
                    supersededProject,
                    to: manager,
                    runtimePath: applicationURL.path,
                    assetsPath: assetsURL.path
                )
            }
            try await waitUntil("the persistent provider receives the superseded switch") {
                (try? String(contentsOf: commandLogURL, encoding: .utf8).isEmpty == false) == true
            }

            try await apply(
                finalProject,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )
            let supersededResult = await supersededApply.result
            guard case .failure = supersededResult else {
                return XCTFail("superseded live switch unexpectedly completed")
            }

            XCTAssertEqual(
                launchRecords(at: launchLogURL).map(\.manifestPath),
                [
                    firstProject.directoryURL.appendingPathComponent("project.json").path,
                    finalProject.directoryURL.appendingPathComponent("project.json").path,
                ]
            )
            XCTAssertFalse(processIsRunning(originalLaunch.pid))
            XCTAssertTrue(manager.isRunning)
        }
    }

    func testPlayDuringReplacementTerminationCannotRelaunchSupersededChild() async throws {
        try await withTemporaryDirectory { home in
            let launchLogURL = home.appendingPathComponent("provider-launches.log")
            let terminationObservedURL = home.appendingPathComponent("termination-observed")
            let terminationReleaseURL = home.appendingPathComponent("allow-termination")
            let replacementReadinessURL = home.appendingPathComponent("allow-replacement-ready")
            let firstProject = try makeSceneProject(in: home, directoryName: "project-a")
            let replacementProject = try makeSceneProject(in: home, directoryName: "project-b")
            let replacementManifestURL = replacementProject.directoryURL
                .appendingPathComponent("project.json")
            let applicationURL = try makeProviderApplication(
                in: home,
                marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launchLogURL,
                    terminationObservedURL: terminationObservedURL,
                    terminationReleaseURL: terminationReleaseURL,
                    readinessGateURL: replacementReadinessURL,
                    gatedManifestURL: replacementManifestURL
                )
            )
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launchLogURL)
            }

            try await apply(
                firstProject,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )
            let firstLaunch = try XCTUnwrap(launchRecords(at: launchLogURL).first)

            let replacementTask = Task { @MainActor in
                try await self.apply(
                    replacementProject,
                    to: manager,
                    runtimePath: applicationURL.path,
                    assetsPath: assetsURL.path
                )
            }

            try await waitUntil("the first provider receives replacement termination") {
                FileManager.default.fileExists(atPath: terminationObservedURL.path)
            }

            // Keep applying the policy's play decision across the exact period
            // in which the old Process exits and apply() resumes its bounded
            // termination wait. This previously allowed the ready, superseded
            // configuration to launch a second orphan child.
            let policyPlayTask = Task { @MainActor in
                while !Task.isCancelled {
                    manager.play()
                    try? await Task.sleep(for: .milliseconds(1))
                }
            }
            try writeUTF8("release\n", to: terminationReleaseURL)

            try await waitUntil("the replacement provider launches", timeout: 4) {
                launchRecords(at: launchLogURL).contains {
                    $0.manifestPath == replacementManifestURL.path
                }
            }
            try writeUTF8("ready\n", to: replacementReadinessURL)
            try await replacementTask.value
            policyPlayTask.cancel()
            await policyPlayTask.value
            try await Task.sleep(for: .milliseconds(100))

            let launches = launchRecords(at: launchLogURL)
            XCTAssertEqual(
                launches.map(\.manifestPath),
                [
                    firstProject.directoryURL.appendingPathComponent("project.json").path,
                    replacementManifestURL.path,
                ]
            )
            XCTAssertEqual(launches.count, 2)
            XCTAssertFalse(processIsRunning(firstLaunch.pid), "superseded provider was orphaned")
            XCTAssertTrue(manager.isRunning)
        }
    }

    func testSuspendDuringReplacementTerminationRevokesPendingApply() async throws {
        try await assertReleaseDuringReplacementTerminationRevokesPendingApply { manager in
            manager.suspendAndRelease()
        }
    }

    func testStopDuringReplacementTerminationRevokesPendingApply() async throws {
        try await assertReleaseDuringReplacementTerminationRevokesPendingApply { manager in
            manager.stopAndRelease()
        }
    }

    func testSuspendDuringInitialReadinessClearsUncommittedConfiguration() async throws {
        try await assertInitialReadinessInterruptionDoesNotRelaunch { manager in
            manager.suspendAndRelease()
        }
    }

    func testStopDuringInitialReadinessClearsUncommittedConfiguration() async throws {
        try await assertInitialReadinessInterruptionDoesNotRelaunch { manager in
            manager.stopAndRelease()
        }
    }

    func testProviderExitWithLoadingStatusEndsPreviewWait() async throws {
        try await withTemporaryDirectory { home in
            let project = try makeSceneProject(in: home, directoryName: "project")
            var behavior = ProviderBehavior()
            behavior.exitWhileLoading = true
            let app = try makeProviderApplication(in: home, marked: true, behavior: behavior)
            let assets = try makeAssets(in: home)
            let manager = SceneRuntimeManager(locator: SceneRuntimeLocator(homeDirectory: home))
            defer { manager.stopAndRelease() }
            let task = Task { try await apply(project, to: manager, runtimePath: app.path, assetsPath: assets.path) }
            let deadline = Task {
                try await Task.sleep(for: .seconds(4))
                task.cancel()
            }
            defer { deadline.cancel() }
            do {
                try await task.value
                XCTFail("An exited provider cannot present a frame")
            } catch SceneRuntimeError.launchFailed { }
        }
    }

    private func makeProviderApplication(
        in root: URL,
        marked: Bool,
        behavior: ProviderBehavior = ProviderBehavior()
    ) throws -> URL {
        let applicationURL = root.appendingPathComponent("KeiraSceneRenderer.app", isDirectory: true)
        let executableURL = applicationURL.appendingPathComponent(
            "Contents/MacOS/KeiraSceneRenderer",
            isDirectory: false
        )
        let assetsCheck: String
        if let log = behavior.assetsLogURL {
            assetsCheck = "print -r -- \"${KEIRA_SCENE_ASSETS_DIRECTORY-unset}\" >> \(shellLiteral(log.path))"
        } else {
            assetsCheck = #"[[ -n "$KEIRA_SCENE_ASSETS_DIRECTORY" ]] || exit 94"#
        }
        let launchLogging: String
        if let launchLogURL = behavior.launchLogURL {
            launchLogging = "printf '%d|%s\\n' $$ \"$SCENE_GUI_PROJECT\" >> \(shellLiteral(launchLogURL.path))"
        } else {
            launchLogging = ":"
        }
        let renderLimitsLogging: String
        if let limitsLogURL = behavior.renderLimitsLogURL {
            renderLimitsLogging = """
            printf '%s|%s|%s\\n' "$SCENE_GUI_MAX_FPS" "$KEIRA_SCENE_METALFX_SCALE" \
              "$KEIRA_SCENE_DYNAMIC_RESOLUTION" >> \(shellLiteral(limitsLogURL.path))
            """
        } else {
            renderLimitsLogging = ":"
        }
        let terminationHandling: String
        if let terminationObservedURL = behavior.terminationObservedURL,
           let terminationReleaseURL = behavior.terminationReleaseURL {
            terminationHandling = """
            on_terminate() {
              : > \(shellLiteral(terminationObservedURL.path))
              while [[ ! -e \(shellLiteral(terminationReleaseURL.path)) ]]; do /bin/sleep 0.01; done
              exit 0
            }
            trap on_terminate TERM INT
            """
        } else {
            terminationHandling = "trap 'exit 0' TERM INT"
        }
        let readinessDelay: String
        if behavior.exitWhileLoading {
            readinessDelay = """
            printf '{"status":"loading","pid":%d,"token":"%s","protocolVersion":1}' $$ "$KEIRA_SCENE_STATUS_TOKEN" > "$KEIRA_SCENE_STATUS_FILE"
            exit 1
            """
        } else if let readinessGateURL = behavior.readinessGateURL {
            let condition: String
            if let gatedManifestURL = behavior.gatedManifestURL {
                condition = "[[ \"$SCENE_GUI_PROJECT\" == \(shellLiteral(gatedManifestURL.path)) ]]"
            } else {
                condition = "true"
            }
            readinessDelay = """
            if \(condition); then
              while [[ ! -e \(shellLiteral(readinessGateURL.path)) ]]; do /bin/sleep 0.01; done
            fi
            """
        } else {
            readinessDelay = ":"
        }
        let fallbackSnapshotWriting: String
        if let snapshotData = behavior.fallbackSnapshotData {
            let condition: String
            if let manifestURL = behavior.fallbackSnapshotManifestURL {
                condition = "[[ \"$SCENE_GUI_PROJECT\" == \(shellLiteral(manifestURL.path)) ]]"
            } else {
                condition = "true"
            }
            fallbackSnapshotWriting = """
            if \(condition); then
              # Match the renderer's atomic rename. A reader polling after
              # readiness must never observe the decoder's empty output file.
              printf '%s' \(shellLiteral(snapshotData.base64EncodedString())) | /usr/bin/base64 -D > "$KEIRA_SCENE_FALLBACK_SNAPSHOT_PATH.tmp"
              mv "$KEIRA_SCENE_FALLBACK_SNAPSHOT_PATH.tmp" "$KEIRA_SCENE_FALLBACK_SNAPSHOT_PATH"
            fi
            """
        } else {
            fallbackSnapshotWriting = ":"
        }
        var advertisedCapabilities: [String] = []
        if behavior.asyncSnapshot { advertisedCapabilities.append("async-snapshot-v1") }
        if behavior.livePropertyCommandLogURL != nil {
            advertisedCapabilities.append("live-user-properties-v1")
        }
        if behavior.liveProjectSwitchCommandLogURL != nil {
            advertisedCapabilities.append("live-project-switch-v1")
        }
        if behavior.advertisesLivePresentation {
            advertisedCapabilities.append("live-presentation-v1")
            advertisedCapabilities.append("switch-presentation-v1")
        }
        if behavior.advertisesLiveMuted {
            advertisedCapabilities.append("live-muted-v1")
        }
        let capabilities = advertisedCapabilities.isEmpty
            ? ""
            : #","capabilities":["#
                + advertisedCapabilities.map { #""\#($0)""# }.joined(separator: ",")
                + "]"
        let projectSwitchStatus = behavior.projectSwitchErrorMessage == nil ? "ready" : "error"
        let projectSwitchMessage = behavior.projectSwitchErrorMessage.map {
            ",\"message\":\"\($0)\""
        } ?? ""
        let projectSwitchGate: String
        if let gateURL = behavior.liveProjectSwitchReadinessGateURL {
            projectSwitchGate = "while [[ ! -e \(shellLiteral(gateURL.path)) ]]; do /bin/sleep 0.01; done"
        } else {
            projectSwitchGate = ":"
        }
        let commandLoop: String
        if let commandLogURL = behavior.liveProjectSwitchCommandLogURL {
            commandLoop = """
            while IFS= read -r line; do
              printf '%s\\n' "$line" >> \(shellLiteral(commandLogURL.path))
              if [[ "$line" == *'"command":"load-project-v1"'* ]]; then
                request_token="$(printf '%s' "$line" | /usr/bin/sed -E 's/^.*"requestToken":"([^"]+)".*$/\\1/')"
                \(projectSwitchGate)
                temporary_status="$KEIRA_SCENE_STATUS_FILE.tmp"
                printf '{"status":"\(projectSwitchStatus)","pid":%d,"token":"%s","protocolVersion":%s\(capabilities)\(projectSwitchMessage),"requestToken":"%s","previewSurfaceID":102}' \\
                  $$ "$KEIRA_SCENE_STATUS_TOKEN" "$KEIRA_SCENE_PROTOCOL_VERSION" "$request_token" > "$temporary_status"
                mv "$temporary_status" "$KEIRA_SCENE_STATUS_FILE"
              fi
            done
            """
        } else if let commandLogURL = behavior.livePropertyCommandLogURL {
            commandLoop = "while IFS= read -r line; do printf '%s\\n' \"$line\" >> \(shellLiteral(commandLogURL.path)); done"
        } else {
            commandLoop = "while true; do /bin/sleep 0.05; done"
        }
        let playbackSignalHandling: String
        if let signalLogURL = behavior.signalLogURL {
            playbackSignalHandling = """
            on_pause() { printf 'pause\\n' >> \(shellLiteral(signalLogURL.path)); }
            on_resume() { printf 'resume\\n' >> \(shellLiteral(signalLogURL.path)); }
            trap on_pause USR1
            trap on_resume USR2
            """
        } else {
            playbackSignalHandling = "trap ':' USR1 USR2"
        }
        try writeUTF8(
            """
            #!/bin/zsh
            \(playbackSignalHandling)
            \(terminationHandling)
            \(launchLogging)
            \(renderLimitsLogging)
            \(readinessDelay)
            # The provider contract uses the KEIRA_SCENE_* namespace.
            [[ -n "$KEIRA_SCENE_STATUS_FILE" ]] || exit 90
            [[ -n "$KEIRA_SCENE_STATUS_TOKEN" ]] || exit 91
            [[ "$KEIRA_SCENE_PROTOCOL_VERSION" == "1" ]] || exit 92
            [[ "$KEIRA_SCENE_PROVIDER" == "1" ]] || exit 93
            \(assetsCheck)
            [[ -n "$KEIRA_SCENE_OUTPUT_SCALING" ]] || exit 95
            [[ -n "$KEIRA_SCENE_INTERACTION" ]] || exit 96
            [[ -n "$KEIRA_SCENE_FALLBACK_SNAPSHOT_PATH" ]] || exit 97
            \(behavior.asyncSnapshot ? ":" : fallbackSnapshotWriting)
            temporary_status="$KEIRA_SCENE_STATUS_FILE.tmp"
            printf '{"status":"ready","pid":%d,"token":"%s","protocolVersion":%s\(capabilities),"previewSurfaceID":101}' \
              $$ "$KEIRA_SCENE_STATUS_TOKEN" "$KEIRA_SCENE_PROTOCOL_VERSION" > "$temporary_status"
            mv "$temporary_status" "$KEIRA_SCENE_STATUS_FILE"
            \(behavior.asyncSnapshot ? fallbackSnapshotWriting : ":")
            \(commandLoop)
            """,
            to: executableURL
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: executableURL.path
        )
        if marked {
            try writeUTF8(
                "1\n",
                to: applicationURL
                    .appendingPathComponent("Contents/Resources", isDirectory: true)
                    .appendingPathComponent(SceneRuntimeLocator.protocolMarkerName)
            )
        }
        return applicationURL
    }

    private func rendererComponentManifestObject() -> [String: Any] {
        [
            "schemaVersion": 1,
            "componentIdentifier": "com.keiraengine.keira.scene-renderer",
            "componentVersion": "1",
            "protocolVersion": 1,
            "providerRepository": "https://example.org/renderer",
            "providerCommit": "89f49d671122c5e5ea66b90d98efc7ac1a96feed",
            "glslangRepository": "https://example.org/compiler",
            "glslangCommit": "b775500a153f5ceb0e4b6f366b79c4c57521bb62",
            "spirvCrossRepository": "https://example.org/translator",
            "spirvCrossCommit": "ad4d02220b01c1800e5a4e6671d6d8ca8ab07783",
            "patches": (1...8).map { "change-\($0).patch" },
        ]
    }

    private func assertReleaseDuringReplacementTerminationRevokesPendingApply(
        _ release: @MainActor (SceneRuntimeManager) -> Void
    ) async throws {
        try await withTemporaryDirectory { home in
            let launchLogURL = home.appendingPathComponent("provider-launches.log")
            let terminationObservedURL = home.appendingPathComponent("termination-observed")
            let terminationReleaseURL = home.appendingPathComponent("allow-termination")
            let firstProject = try makeSceneProject(in: home, directoryName: "project-a")
            let replacementProject = try makeSceneProject(in: home, directoryName: "project-b")
            let applicationURL = try makeProviderApplication(
                in: home,
                marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launchLogURL,
                    terminationObservedURL: terminationObservedURL,
                    terminationReleaseURL: terminationReleaseURL
                )
            )
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer {
                try? writeUTF8("release\n", to: terminationReleaseURL)
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launchLogURL)
            }

            try await apply(
                firstProject,
                to: manager,
                runtimePath: applicationURL.path,
                assetsPath: assetsURL.path
            )
            let replacementTask = Task { @MainActor in
                try await self.apply(
                    replacementProject,
                    to: manager,
                    runtimePath: applicationURL.path,
                    assetsPath: assetsURL.path
                )
            }

            try await waitUntil("the first provider enters replacement termination") {
                FileManager.default.fileExists(atPath: terminationObservedURL.path)
            }
            release(manager)
            try writeUTF8("release\n", to: terminationReleaseURL)

            let result = await replacementTask.result
            guard case .failure(let error) = result else {
                return XCTFail("replacement apply succeeded after the runtime was released")
            }
            XCTAssertTrue(error is CancellationError, "unexpected apply error: \(error)")
            XCTAssertFalse(manager.isRunning)

            manager.play()
            try await Task.sleep(for: .milliseconds(200))

            XCTAssertFalse(manager.isRunning)
            XCTAssertEqual(
                launchRecords(at: launchLogURL).map(\.manifestPath),
                [firstProject.directoryURL.appendingPathComponent("project.json").path],
                "a released apply launched or later resurrected its replacement"
            )
        }
    }

    private func assertInitialReadinessInterruptionDoesNotRelaunch(
        _ interrupt: @MainActor (SceneRuntimeManager) -> Void
    ) async throws {
        try await withTemporaryDirectory { home in
            let launchLogURL = home.appendingPathComponent("provider-launches.log")
            let readinessGateURL = home.appendingPathComponent("allow-ready")
            let project = try makeSceneProject(in: home, directoryName: "project")
            let applicationURL = try makeProviderApplication(
                in: home,
                marked: true,
                behavior: ProviderBehavior(
                    launchLogURL: launchLogURL,
                    readinessGateURL: readinessGateURL,
                    gatedManifestURL: project.directoryURL.appendingPathComponent("project.json")
                )
            )
            let assetsURL = try makeAssets(in: home)
            let manager = SceneRuntimeManager(
                locator: SceneRuntimeLocator(homeDirectory: home)
            )
            defer {
                manager.stopAndRelease()
                terminateFixtureProcesses(recordedIn: launchLogURL)
            }

            let applyTask = Task { @MainActor in
                try await self.apply(
                    project,
                    to: manager,
                    runtimePath: applicationURL.path,
                    assetsPath: assetsURL.path
                )
            }
            try await waitUntil("the provider enters initial readiness") {
                launchRecords(at: launchLogURL).count == 1
            }

            interrupt(manager)
            let result = await applyTask.result
            guard case .failure = result else {
                return XCTFail("apply unexpectedly succeeded after readiness was interrupted")
            }
            XCTAssertFalse(manager.isRunning)

            manager.play()
            try await Task.sleep(for: .milliseconds(200))

            XCTAssertFalse(manager.isRunning)
            XCTAssertEqual(
                launchRecords(at: launchLogURL).count,
                1,
                "play relaunched a configuration that never reached readiness"
            )
        }
    }

    private func makeSceneProject(
        in root: URL,
        directoryName: String,
        entryFile: String = "scene.json",
        packageFile: String = "scene.pkg"
    ) throws -> WallpaperProject {
        let projectURL = root.appendingPathComponent(directoryName, isDirectory: true)
        try writeUTF8(
            """
            {"title":"Fixture","type":"scene","file":"\(entryFile)"}
            """,
            to: projectURL.appendingPathComponent("project.json")
        )
        try writeUTF8("PKGV0001", to: projectURL.appendingPathComponent(packageFile))
        return try ProjectParser().parse(directoryURL: projectURL)
    }

    private func apply(
        _ project: WallpaperProject,
        to manager: SceneRuntimeManager,
        runtimePath: String,
        assetsPath: String,
        frameRate: PlaybackFrameRate = .fps30,
        quality: PlaybackQuality = .high,
        scaling: WallpaperScaling = .fill,
        presentation: WallpaperPresentation = .default,
        userProperties: [String: JSONValue] = [:]
    ) async throws {
        try await manager.apply(
            project: project,
            runtimePath: runtimePath,
            assetsPath: assetsPath,
            customLibraryRoots: [],
            frameRate: frameRate.framesPerSecond,
            quality: quality,
            scaling: scaling,
            muted: true,
            allowsInteraction: false,
            allowsAudioResponse: false,
            allowsSceneScripts: false,
            userProperties: userProperties,
            presentation: presentation
        )
    }

    private func waitUntil(
        _ description: String,
        timeout: TimeInterval = 2,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw FixtureError.timedOut(description)
    }

    private func launchRecords(at url: URL) -> [ProviderLaunchRecord] {
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return contents.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let pid = Int32(parts[0]) else { return nil }
            return ProviderLaunchRecord(pid: pid, manifestPath: String(parts[1]))
        }
    }

    private func signalRecords(at url: URL) -> [String] {
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return contents.split(separator: "\n").map(String.init)
    }

    private func commandLog(at url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    private func mutedCommands(at url: URL) -> [LiveMutedCommand] {
        commandLog(at: url).split(separator: "\n").compactMap { line in
            try? JSONDecoder().decode(LiveMutedCommand.self, from: Data(line.utf8))
        }
    }

    private func terminateFixtureProcesses(recordedIn url: URL) {
        for record in launchRecords(at: url) where processIsRunning(record.pid) {
            _ = Darwin.kill(record.pid, SIGKILL)
        }
    }

    private func processIsRunning(_ pid: Int32) -> Bool {
        Darwin.kill(pid, 0) == 0 || errno == EPERM
    }

    private func assertNoTemporaryRendererSnapshots(
        in directoryURL: URL,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let temporarySnapshots = try FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix(".scene-first-frame-") }
        XCTAssertTrue(
            temporarySnapshots.isEmpty,
            "temporary renderer snapshots were not removed: \(temporarySnapshots)",
            file: file,
            line: line
        )
    }

    private func shellLiteral(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func makeAssets(in root: URL) throws -> URL {
        let assetsURL = root.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(
            at: assetsURL.appendingPathComponent("materials", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: assetsURL.appendingPathComponent("shaders", isDirectory: true),
            withIntermediateDirectories: true
        )
        return assetsURL
    }
}

private struct ProviderBehavior {
    var assetsLogURL: URL?
    var exitWhileLoading = false
    var launchLogURL: URL?
    var signalLogURL: URL?
    var terminationObservedURL: URL?
    var terminationReleaseURL: URL?
    var readinessGateURL: URL?
    var gatedManifestURL: URL?
    var livePropertyCommandLogURL: URL?
    var liveProjectSwitchCommandLogURL: URL?
    var liveProjectSwitchReadinessGateURL: URL?
    var projectSwitchErrorMessage: String?
    var advertisesLivePresentation = false
    var advertisesLiveMuted: Bool
    var asyncSnapshot: Bool
    var fallbackSnapshotData: Data?
    var fallbackSnapshotManifestURL: URL?
    var renderLimitsLogURL: URL?

    init(
        launchLogURL: URL? = nil,
        signalLogURL: URL? = nil,
        terminationObservedURL: URL? = nil,
        terminationReleaseURL: URL? = nil,
        readinessGateURL: URL? = nil,
        gatedManifestURL: URL? = nil,
        livePropertyCommandLogURL: URL? = nil,
        liveProjectSwitchCommandLogURL: URL? = nil,
        liveProjectSwitchReadinessGateURL: URL? = nil,
        projectSwitchErrorMessage: String? = nil,
        advertisesLiveMuted: Bool = false,
        fallbackSnapshotData: Data? = nil,
        asyncSnapshot: Bool = false,
        fallbackSnapshotManifestURL: URL? = nil,
        renderLimitsLogURL: URL? = nil
    ) {
        self.launchLogURL = launchLogURL
        self.signalLogURL = signalLogURL
        self.terminationObservedURL = terminationObservedURL
        self.terminationReleaseURL = terminationReleaseURL
        self.readinessGateURL = readinessGateURL
        self.gatedManifestURL = gatedManifestURL
        self.livePropertyCommandLogURL = livePropertyCommandLogURL
        self.liveProjectSwitchCommandLogURL = liveProjectSwitchCommandLogURL
        self.liveProjectSwitchReadinessGateURL = liveProjectSwitchReadinessGateURL
        self.projectSwitchErrorMessage = projectSwitchErrorMessage
        self.advertisesLiveMuted = advertisesLiveMuted
        self.asyncSnapshot = asyncSnapshot
        self.fallbackSnapshotData = fallbackSnapshotData
        self.fallbackSnapshotManifestURL = fallbackSnapshotManifestURL
        self.renderLimitsLogURL = renderLimitsLogURL
    }
}

private struct LivePropertyCommand: Decodable {
    let command: String
    let properties: [String: String]
}

private struct LiveProjectSwitchCommand: Decodable {
    let command: String
    let projectManifestPath: String
    let requestToken: String
    let properties: [String: String]
    let muted: Bool
    let outputScalingMode: Int
}

private struct LiveMutedCommand: Decodable {
    let command: String
    let muted: Bool
}

private struct ProviderLaunchRecord {
    let pid: Int32
    let manifestPath: String
}

private enum FixtureError: LocalizedError {
    case timedOut(String)

    var errorDescription: String? {
        switch self {
        case .timedOut(let description):
            "Timed out waiting for \(description)."
        }
    }
}
