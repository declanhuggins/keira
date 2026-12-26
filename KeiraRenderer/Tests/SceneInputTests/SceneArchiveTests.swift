// SPDX-License-Identifier: MIT

import Foundation
import SceneInput
import XCTest

final class SceneArchiveTests: XCTestCase {
    func testConcurrentReadsAndTruncatedPackage() throws {
        let dir = try FixtureDirectory()
        let items = (0..<24).map { ("item\($0)", Data(repeating: UInt8($0), count: 4096 + $0)) }
        let url = try dir.write("scene.pkg", package(items))
        let archive = try SceneArchive(manifestURL: url)
        DispatchQueue.concurrentPerform(iterations: 96) { index in
            let (name, expected) = items[index % items.count]
            XCTAssertEqual(try? archive.data(at: name), expected)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        XCTAssertThrowsError(try archive.data(at: "item0"))
    }

    func testManifestSelectsItsPackageAndReadsAcrossTableWindows() throws {
        let dir = try FixtureDirectory()
        let manifest = try dir.write("project.json", #"{"type":"Scene","file":"gifscene.json"}"#)
        try dir.write("scene.pkg", Data([0]))
        let entries = (0..<4000).map { ("extra/\($0)", Data([1])) }
        let content = Data(#"{"objects":[]}"#.utf8)
        let selected = try dir.write("gifscene.pkg", package(entries + [
            ("GIFSCENE.JSON", content), ("Materials\\Color", Data([3, 2, 1]))
        ]))
        let archive = try SceneArchive(manifestURL: manifest)
        XCTAssertEqual(try archive.sceneData(), content)
        XCTAssertEqual(try archive.data(at: "materials/color"), Data([3, 2, 1]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.url.appending(path: "extra").path))
        // Changing which file a path refers to doesn't replace the pinned descriptor.
        try Data([0]).write(to: selected, options: .atomic)
        XCTAssertEqual(try archive.sceneData(), content)
    }

    func testPackageValidatesEvenUnrequestedEntries() throws {
        let dir = try FixtureDirectory()
        let good = ("scene.json", Data("{}".utf8))
        let latest = try dir.write("scene.pkg", package([good], version: "PKGV0025"))
        XCTAssertEqual(try SceneArchive(manifestURL: latest).sceneData(), good.1)
        let header = words(8) + Data("PKGV0001".utf8)
        let entry = header + words(1, 1)
        let invalid: [Data] = [
            package([good, ("../escape", Data())]),
            package([good, ("SCENE.JSON", Data())]),
            package([good, ("root\\file", Data()), ("ROOT/file", Data())]),
            package([good, ("é", Data()), ("e\u{301}", Data())]),
            package([good], version: "PKGV0026"),
            package([good, ("../escape", Data())], version: "PKGV0025"),
            package([good], version: "PKGV0000"),
            package([good, ("extra", Data([1]))]).dropLast(),
            package([good]).prefix(13),
            header + words(100_001),
            entry + Data([255]) + words(1, 1),
            entry + Data([65]) + words(.max, .max)
        ]
        for (index, data) in invalid.enumerated() {
            let path = try dir.write("scene.pkg", data)
            XCTAssertThrowsError(try SceneArchive(manifestURL: path), "case \(index)")
        }
    }

    func testProjectTypeAndEntryAreCheckedBeforeOpeningAnythingElse() throws {
        let dir = try FixtureDirectory()
        for descriptor in [
            #"{"type":"application","file":"game.exe"}"#,
            #"{"type":"web","file":"scene.json"}"#,
            #"{"type":"scene","file":"..\\escape.json"}"#,
            #"{"type":"scene","file":"file:///tmp/scene.json"}"#,
            #"{"type":"scene","file":"https://example.invalid/scene.json"}"#,
            #"{"type":"scene","file":"scene.exe"}"#,
            #"{"type":"scene","file":"project.json"}"#
        ] {
            let url = try dir.write("project.json", descriptor)
            XCTAssertThrowsError(try SceneArchive(manifestURL: url), descriptor)
        }
        XCTAssertThrowsError(try SceneArchive(manifestURL: XCTUnwrap(URL(string: "https://example.invalid/scene.json"))))
    }

    func testSharedAssetsAreAnExplicitResourceFallbackOnly() throws {
        let dir = try FixtureDirectory()
        let assets = try FixtureDirectory()
        let project = try dir.write("project.json", #"{"type":"scene"}"#)
        try assets.write("scene.json", "{}")
        try assets.write("sample", "shared")
        let archive = try SceneArchive(manifestURL: project, assetsURL: assets.url)
        XCTAssertThrowsError(try archive.sceneData())
        XCTAssertEqual(try archive.data(at: "sample"), Data("shared".utf8))
        try dir.write("sample", "local")
        try dir.write("scene.json", "{}")
        XCTAssertEqual(try archive.data(at: "sample"), Data("local".utf8))
        XCTAssertEqual(try archive.sceneData(), Data("{}".utf8))
        for name in ["", "/sample", "../sample", "a/../../sample", "a//sample", "./sample", "file:sample",
                     "x\0y", "a/..\\sample", "a/../\u{301}sample", "C:\\sample", String(repeating: "a", count: 256)] {
            XCTAssertThrowsError(try archive.data(at: name)) { error in
                XCTAssertEqual(error as? SceneInputError, .unsafePath)
            }
        }
    }

    func testSymlinksRejectedAtEveryBoundary() throws {
        let project = try FixtureDirectory()
        let outside = try FixtureDirectory()
        let manifest = try project.write("project.json", #"{"type":"scene"}"#)
        try outside.write("secret", "outside")
        try outside.write("scene.pkg", package([("scene.json", Data())], version: "PKGV0001"))
        let archive = try SceneArchive(manifestURL: manifest)
        let link = project.url.appending(path: "linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside.url)
        XCTAssertThrowsError(try archive.data(at: "linked/secret"))
        XCTAssertThrowsError(try SceneArchive(manifestURL: manifest, assetsURL: link))
        XCTAssertThrowsError(try SceneArchive(manifestURL: link.appending(path: "scene.pkg")))
        for name in ["secret", "scene.pkg"] {
            try FileManager.default.createSymbolicLink(
                at: project.url.appending(path: name), withDestinationURL: outside.url.appending(path: name)
            )
        }
        XCTAssertThrowsError(try archive.data(at: "secret"))
        XCTAssertThrowsError(try SceneArchive(manifestURL: manifest))
    }

    func testShaderPathsAndByteLimitsApplyBeforePackageOrLooseReads() throws {
        let dir = try FixtureDirectory()
        let limit = Data(repeating: 32, count: 32_768)
        let large = limit + Data([32])
        let pkg = try dir.write("scene.pkg", package([
            ("Shaders\\Mesh.VERT", limit), ("shaders/mesh.frag", large)
        ]))
        try dir.write("shaders/mesh.frag", "fallback")
        try dir.write("shaders/loose.frag", limit)
        try dir.write("shaders/loose.vert", large)
        let archive = try SceneArchive(manifestURL: pkg)
        XCTAssertEqual(try archive.shaderData(at: "shaders/mesh.vert"), limit)
        XCTAssertEqual(try archive.shaderData(at: "shaders/loose.frag"), limit)
        for key in ["shaders/mesh.frag", "shaders/loose.vert"] {
            XCTAssertThrowsError(try archive.shaderData(at: key)) { error in
                XCTAssertEqual(error as? SceneInputError, .limitExceeded("resource size"))
            }
        }
        for key in ["outside/mesh.vert", "shaders/../mesh.frag", "shaders/mesh.frag.json"] {
            XCTAssertThrowsError(try archive.shaderData(at: key)) { error in
                XCTAssertEqual(error as? SceneInputError, .unsafePath)
            }
        }
    }

    func testFilesAreBoundedBeforeTheyAreRead() throws {
        let dir = try FixtureDirectory()
        let scene = try dir.write("scene.json", "{}")
        let archive = try SceneArchive(manifestURL: scene)
        let handle = try FileHandle(forWritingTo: dir.write("large.bin", Data()))
        defer { try? handle.close() }
        try handle.truncate(atOffset: 129 * 1024 * 1024)
        XCTAssertThrowsError(try archive.data(at: "large.bin")) { error in
            XCTAssertEqual(error as? SceneInputError, .limitExceeded("resource size"))
        }
    }
}

final class FixtureDirectory {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func write(_ name: String, _ content: String) throws -> URL {
        try write(name, Data(content.utf8))
    }

    @discardableResult
    func write(_ name: String, _ content: Data) throws -> URL {
        let file = url.appending(path: name, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: file)
        return file
    }
}

func words(_ values: UInt32...) -> Data {
    Data(values.flatMap { value in withUnsafeBytes(of: value.littleEndian) { Array($0) } })
}

func package(_ entries: [(String, Data)], version: String = "PKGV0023") -> Data {
    var list = words(8) + Data(version.utf8) + words(UInt32(entries.count))
    var content = Data()
    for (name, payload) in entries {
        list += words(UInt32(name.utf8.count))
        list += Data(name.utf8)
        list += words(UInt32(content.count), UInt32(payload.count))
        content += payload
    }
    return list + content
}
