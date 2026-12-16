import Foundation
import XCTest
@testable import KEIRA

final class ProjectParserTests: XCTestCase {
    func testParses29LocalizedLayoutAndTextureProperties() throws {
        try withTemporaryDirectory { directory in
            try writeJSON(
                [
                    "type": "scene",
                    "general": [
                        "localization": ["en-us": ["user_heading": "Options", "user_choice": "Default"]],
                        "properties": [
                            "heading": ["type": "title", "text": "user_heading", "index": 1],
                            "hint": ["type": "text", "text": "**Tip**", "value": "", "alerttype": "info", "index": 2],
                            "separator": ["type": "divider", "style": "fade", "value": "", "index": 3],
                            "picture": ["type": "image", "image": "assets/picture.png", "value": "", "index": 4],
                            "end": ["type": "groupend", "index": 5],
                            "replacement": ["type": "scenetexture", "value": "default", "index": 6],
                            "mode": ["type": "combo", "value": 0, "index": 7,
                                     "options": [["label": "user_choice", "value": 0]]],
                        ],
                    ],
                ],
                to: directory.appendingPathComponent("project.json")
            )

            let properties = try ProjectParser().parse(directoryURL: directory).properties
            XCTAssertEqual(properties.map(\.kind), [.title, .description, .divider, .image, .groupEnd, .texture, .combo])
            XCTAssertEqual(properties.first?.title, "Options")
            XCTAssertEqual(properties.last?.options.first?.label, "Default")
            XCTAssertTrue(properties.prefix(5).allSatisfy { $0.value == nil })
            XCTAssertEqual(properties[5].value, .string("default"))
        }
    }

    func testWallpaperEngineLanguageCodesAndFallback() {
        XCTAssertEqual(WallpaperEngineLanguage.preferredCode(for: ["zh-Hant-TW"]), "zh-cht")
        XCTAssertEqual(WallpaperEngineLanguage.preferredCode(for: ["es-MX"]), "es-419")
        XCTAssertEqual(WallpaperEngineLanguage.preferredCode(for: ["pt-PT"]), "pt-pt")
        XCTAssertEqual(WallpaperEngineLanguage.propertyLabel(
            "user_name",
            localization: ["de-de": .object(["user_name": .string("Name auf Deutsch")]),
                           "en-us": .object(["user_name": .string("English name")])],
            languageCode: "de-de"
        ), "Name auf Deutsch")
    }

    func testRenderableProjectRequiresAnExistingRegularEntrypoint() throws {
        try withTemporaryDirectory { directory in
            try writeJSON(
                ["title": "Missing", "type": "video", "file": "missing.mp4"],
                to: directory.appendingPathComponent("project.json")
            )

            let project = try ProjectParser().parse(directoryURL: directory)
            XCTAssertFalse(project.canApply)
        }
    }

    func testGIFSceneUsesManifestSelectedPackageForApply() throws {
        try withTemporaryDirectory { directory in
            try writeJSON(
                ["title": "GIF Scene", "type": "scene", "file": "gifscene.json"],
                to: directory.appendingPathComponent("project.json")
            )
            try writeUTF8("PKGV0001", to: directory.appendingPathComponent("gifscene.pkg"))

            let project = try ProjectParser().parse(directoryURL: directory)

            XCTAssertTrue(project.canApply)
        }
    }

    func testParsesWallpaperEngineManifestAndUserProperties() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("987654321", isDirectory: true)
            let entryURL = projectDirectory.appendingPathComponent("site/index.html", isDirectory: false)
            let previewURL = projectDirectory.appendingPathComponent("preview.jpg", isDirectory: false)
            try writeUTF8("<html>KEIRA</html>", to: entryURL)
            try writeUTF8("preview-data", to: previewURL)
            try writeJSON(
                [
                    "title": "  Aurora  ",
                    "description": "A local web wallpaper",
                    "type": "Web",
                    "file": "site\\index.html",
                    "preview": "preview.jpg",
                    "workshopid": "0",
                    "contentrating": "Questionable",
                    "tags": [" Relaxing ", "Anime", "relaxing", "Audio Responsive", 42],
                    "general": [
                        "supportsaudioprocessing": true,
                        "properties": [
                            "speed": [
                                "order": 1,
                                "text": "Animation speed",
                                "type": "slider",
                                "value": 0.75,
                                "min": 0,
                                "max": 1,
                                "precision": 2,
                                "step": 0.05,
                                "condition": "enabled.value == true"
                            ],
                            "enabled": [
                                "index": 0,
                                "text": "Enabled",
                                "type": "bool",
                                "value": true
                            ],
                            "mode": [
                                "order": 2,
                                "text": "Mode",
                                "type": "combo",
                                "value": "calm",
                                "options": [
                                    ["label": "Calm", "value": "calm"],
                                    ["label": "Storm", "value": "storm"]
                                ]
                            ]
                        ]
                    ]
                ],
                to: projectDirectory.appendingPathComponent("project.json", isDirectory: false)
            )

            let project = try ProjectParser().parse(directoryURL: projectDirectory)

            XCTAssertEqual(project.id, "987654321")
            XCTAssertEqual(project.workshopID, "987654321")
            XCTAssertEqual(project.directoryURL, projectDirectory.resolvingSymlinksInPath())
            XCTAssertEqual(project.title, "Aurora")
            XCTAssertEqual(project.description, "A local web wallpaper")
            XCTAssertEqual(project.kind, .web)
            XCTAssertEqual(project.entryURL, entryURL)
            XCTAssertEqual(project.previewURL, previewURL)
            XCTAssertEqual(project.contentRating, .questionable)
            XCTAssertEqual(project.tags, ["Relaxing", "Anime"])
            XCTAssertTrue(project.supportsAudioResponse)
            XCTAssertEqual(project.properties.map(\.id), ["enabled", "speed", "mode"])
            XCTAssertEqual(project.properties[0].kind, .bool)
            XCTAssertEqual(project.properties[1].kind, .slider)
            XCTAssertEqual(project.properties[1].minimum, 0)
            XCTAssertEqual(project.properties[1].maximum, 1)
            XCTAssertEqual(project.properties[1].sliderPrecision, 2)
            XCTAssertEqual(project.properties[1].sliderStep, 0.05)
            XCTAssertEqual(project.properties[1].displayCondition, "enabled.value == true")
            XCTAssertEqual(project.properties[2].options.count, 2)
            XCTAssertGreaterThan(project.fileSize ?? 0, 0)
        }
    }

    func testParsesWallpaperEngineGroupAndExtendedPropertyKinds() throws {
        try withTemporaryDirectory { directory in
            try writeUTF8("<html></html>", to: directory.appendingPathComponent("index.html"))
            try writeJSON(
                [
                    "title": "Extended properties", "type": "web", "file": "index.html",
                    "general": ["properties": [
                        "advanced": ["order": 0, "text": "Advanced", "type": "group"],
                        "replacement": ["order": 1, "text": "Texture", "type": "texture"],
                        "shortcut": ["order": 2, "text": "Shortcut", "type": "usershortcut"],
                    ]],
                ],
                to: directory.appendingPathComponent("project.json")
            )
            let project = try ProjectParser().parse(directoryURL: directory)
            XCTAssertEqual(project.properties.map(\.kind), [.group, .texture, .userShortcut])
        }
    }

    func testPlaybackBootstrapParsingSkipsRecursiveDirectorySize() throws {
        try withTemporaryDirectory { projectDirectory in
            let entryURL = projectDirectory.appendingPathComponent("wallpaper.html")
            try writeUTF8("<html></html>", to: entryURL)
            try writeJSON(
                [
                    "title": "Fast Restore",
                    "type": "web",
                    "file": "wallpaper.html",
                    "general": [
                        "properties": [
                            "speed": [
                                "text": "Speed",
                                "type": "slider",
                                "value": 0.5,
                            ],
                        ],
                    ],
                ],
                to: projectDirectory.appendingPathComponent("project.json")
            )

            let project = try ProjectParser().parse(
                directoryURL: projectDirectory,
                mode: .playbackBootstrap
            )

            XCTAssertEqual(project.title, "Fast Restore")
            XCTAssertEqual(project.kind, .web)
            XCTAssertEqual(project.entryURL, entryURL)
            XCTAssertEqual(project.properties.map(\.id), ["speed"])
            XCTAssertTrue(project.canApply)
            XCTAssertNil(project.fileSize)
        }
    }

    func testSanitizesPropertyAndOptionLabelsDuringManifestParsing() throws {
        try withTemporaryDirectory { projectDirectory in
            try writeUTF8("<html></html>", to: projectDirectory.appendingPathComponent("index.html"))
            try writeJSON(
                [
                    "title": "Property labels",
                    "type": "web",
                    "file": "index.html",
                    "general": [
                        "properties": [
                            "zoom": [
                                "text": "<hr>Zoom<hr>",
                                "type": "slider",
                                "value": 0.85,
                            ],
                            "visualizer": [
                                "text": "<hr><span class='ugcDanger'>Bar Visualizer 1 : Disabled</span><hr>",
                                "type": "bool",
                                "value": false,
                            ],
                            "mode": [
                                "text": "Mode",
                                "type": "combo",
                                "value": 1,
                                "options": [
                                    ["label": "<b>Balanced</b>", "value": 1],
                                ],
                            ],
                        ],
                    ],
                ],
                to: projectDirectory.appendingPathComponent("project.json")
            )

            let project = try ProjectParser().parse(directoryURL: projectDirectory)
            let properties = Dictionary(uniqueKeysWithValues: project.properties.map { ($0.id, $0) })

            XCTAssertEqual(properties["zoom"]?.title, "Zoom")
            XCTAssertEqual(properties["visualizer"]?.title, "Bar Visualizer 1 : Disabled")
            XCTAssertEqual(properties["mode"]?.options.first?.label, "Balanced")
        }
    }

    func testBoundsOversizedWallpaperPropertyManifests() throws {
        try withTemporaryDirectory { projectDirectory in
            try writeUTF8("<html></html>", to: projectDirectory.appendingPathComponent("index.html"))

            var properties: [String: Any] = [:]
            for index in 0..<(ProjectParser.maximumPropertyCount + 20) {
                properties[String(format: "property-%04d", index)] = [
                    "text": "Property \(index)",
                    "type": "combo",
                    "value": 0,
                    "options": (0..<(ProjectParser.maximumOptionsPerProperty + 20)).map { option in
                        ["label": "Option \(option)", "value": option]
                    },
                ]
            }

            try writeJSON(
                [
                    "title": "Oversized controls",
                    "type": "web",
                    "file": "index.html",
                    "general": ["properties": properties],
                ],
                to: projectDirectory.appendingPathComponent("project.json")
            )

            let project = try ProjectParser().parse(directoryURL: projectDirectory)

            XCTAssertEqual(project.properties.count, ProjectParser.maximumPropertyCount)
            XCTAssertTrue(
                project.properties.allSatisfy {
                    $0.options.count == ProjectParser.maximumOptionsPerProperty
                }
            )
        }
    }

    func testUsesSafeFallbacksForSparseAndFutureManifests() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("Local Project", isDirectory: true)
            try writeJSON(
                [
                    "title": "   ",
                    "description": "",
                    "type": "future-renderer",
                    "workshopid": 0
                ],
                to: projectDirectory.appendingPathComponent("project.json", isDirectory: false)
            )

            let project = try ProjectParser().parse(directoryURL: projectDirectory)

            XCTAssertEqual(project.id, projectDirectory.path)
            XCTAssertNil(project.workshopID)
            XCTAssertEqual(project.title, "Local Project")
            XCTAssertNil(project.description)
            XCTAssertEqual(project.kind, .unknown)
            XCTAssertNil(project.entryURL)
            XCTAssertNil(project.previewURL)
            XCTAssertEqual(project.contentRating, .mature)
            XCTAssertTrue(project.tags.isEmpty)
            XCTAssertFalse(project.supportsAudioResponse)
        }
    }

    func testPreservesFutureRatingsAndToleratesMalformedMetadata() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let projectDirectory = temporaryDirectory.appendingPathComponent("Future", isDirectory: true)
            try writeJSON(
                [
                    "title": "Future metadata",
                    "type": "image",
                    "contentrating": "  Teen  ",
                    "tags": [" Sci-Fi ", "sci-fi", "", 17, true],
                    "general": [
                        "supportsaudioprocessing": ["unexpected": true]
                    ]
                ],
                to: projectDirectory.appendingPathComponent("project.json", isDirectory: false)
            )

            let project = try ProjectParser().parse(directoryURL: projectDirectory)

            XCTAssertEqual(project.contentRating, .other("Teen"))
            XCTAssertEqual(project.tags, ["Sci-Fi"])
            XCTAssertFalse(project.supportsAudioResponse)

            let encoded = try JSONEncoder().encode(project.contentRating)
            XCTAssertEqual(
                try JSONDecoder().decode(WallpaperContentRating.self, from: encoded),
                .other("Teen")
            )
        }
    }

    func testMissingAndUndefinedRatingsFallBackToMature() {
        XCTAssertEqual(WallpaperContentRating(projectValue: nil), .mature)
        XCTAssertEqual(WallpaperContentRating(projectValue: ""), .mature)
        XCTAssertEqual(WallpaperContentRating(projectValue: " unspecified "), .mature)
        XCTAssertEqual(WallpaperContentRating(projectValue: "UNDEFINED"), .mature)
    }
}
