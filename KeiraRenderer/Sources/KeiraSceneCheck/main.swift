// SPDX-License-Identifier: MIT
import CoreImage
import Foundation
import Metal
import SceneDrawing
import SceneInput

/// Explicit local inputs only. No NSApplication, window, desktop service,
/// audio device, Steam discovery, host preferences or script evaluation.
private struct Probe {
    let linear: CIContext
    let encoded: CIContext
    let output: CGColorSpace
    let bounds = CGRect(x: 0, y: 0, width: 640, height: 360)

    init() throws {
        guard let gpu = MTLCreateSystemDefaultDevice(), let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let extended = CGColorSpace(name: CGColorSpace.extendedSRGB) else {
            throw SceneInputError.unsupported("Metal or sRGB")
        }
        output = srgb
        linear = CIContext(mtlDevice: gpu, options: [.cacheIntermediates: false])
        encoded = CIContext(mtlDevice: gpu, options: [.workingColorSpace: extended, .cacheIntermediates: false])
    }

    func render(_ scene: SceneComposition, time: Double) throws -> Data {
        let image = try scene.frame(at: time, size: bounds.size, pointer: nil)
        let context = scene.requiresLinearColor ? linear : encoded
        var data = Data(count: 640 * 360 * 4)
        try data.withUnsafeMutableBytes { pixels in
            guard let base = pixels.baseAddress else { throw SceneInputError.unreadable }
            let target = CIRenderDestination(bitmapData: base, width: 640, height: 360,
                                             bytesPerRow: 2560, format: .BGRA8)
            target.colorSpace = output
            target.isFlipped = true
            try context.startTask(toRender: image, from: bounds, to: target, at: .zero).waitUntilCompleted()
        }
        return data
    }

    func check(_ key: String, snapshot: URL, standalone: Bool, frames: URL?) throws -> Data {
        var result: [String: Any] = ["name": key]
        do {
            let project = snapshot.appendingPathComponent(key, isDirectory: true)
            let assets = standalone ? nil : snapshot.appendingPathComponent("assets", isDirectory: true)
            for dir in [project.deletingLastPathComponent(), project, assets].compactMap({ $0 }) {
                guard try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
                    throw SceneInputError.unsafePath
                }
            }
            let begin = DispatchTime.now().uptimeNanoseconds
            let archive = try SceneArchive(manifestURL: project.appendingPathComponent("project.json"), assetsURL: assets,
                                           generateNoiseFields: standalone)
            let scene = try SceneComposition(archive: archive, useSavedScriptValues: true, instancedParticles: true)
            result["disabled"] = scene.disabledScriptCount
            result["static"] = scene.isStatic
            let first = try render(scene, time: 0)
            result["ms"] = (DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            func isBlack(_ frame: Data) -> Bool {
                frame.withUnsafeBytes { bytes in
                    bytes.bindMemory(to: UInt32.self).allSatisfy { $0 & 0x00ffffff == 0 }
                }
            }
            let black = isBlack(first)
            result["black"] = black
            if !scene.isStatic {
                let second = try render(scene, time: 0.6)
                result["moving"] = first != second
                // Keep the ordinary comparison timestamps fixed. Extra
                // samples distinguish black fade-ins from persistent black.
                if black {
                    if !isBlack(second) {
                        result["firstNonblackSample"] = 0.6
                    } else {
                        for time in [3.0, 10.0] {
                            if !isBlack(try render(scene, time: time)) {
                                result["firstNonblackSample"] = time
                                break
                            }
                        }
                    }
                }
            }
            if let frames {
                let name = key.replacingOccurrences(of: "/", with: "_") + ".bgra"
                try first.write(to: frames.appendingPathComponent(name), options: .withoutOverwriting)
            }
        } catch {
            result["reason"] = String(error.localizedDescription.prefix(240))
        }
        return try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}

private func run() throws {
    var args = CommandLine.arguments.dropFirst()
    guard args.count >= 3, args.removeFirst() == "--snapshot" else { throw SceneInputError.unsafePath }
    let snapshot = URL(fileURLWithPath: args.removeFirst(), isDirectory: true).standardizedFileURL
    guard try snapshot.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
        throw SceneInputError.unsafePath
    }
    let root = snapshot.resolvingSymlinksInPath()
    let standalone = args.first == "--standalone"
    if standalone { args.removeFirst() }
    var frames: URL?
    if args.first == "--frames", args.count >= 3 {
        args.removeFirst()
        let folder = URL(fileURLWithPath: args.removeFirst(), isDirectory: true).standardizedFileURL
        let properties = try folder.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        let target = folder.resolvingSymlinksInPath()
        guard properties.isDirectory == true, properties.isSymbolicLink == false,
              !target.pathComponents.starts(with: root.pathComponents) else { throw SceneInputError.unsafePath }
        frames = target
    }
    guard (1...100).contains(args.count), Set(args).count == args.count,
          args.allSatisfy({ key in
              key.utf8.count <= 180 && key.wholeMatch(of: /[A-Za-z0-9-]+\/[A-Za-z0-9_-]+/) != nil
          }) else { throw SceneInputError.unsafePath }
    let probe = try Probe()
    for key in args {
        try autoreleasepool {
            var line = try probe.check(key, snapshot: root, standalone: standalone, frames: frames)
            line.append(10)
            try FileHandle.standardOutput.write(contentsOf: line)
        }
    }
}

umask(0o077)
do {
    try run()
} catch {
    let usage = "usage: KeiraSceneCheck --snapshot DIR [--standalone] [--frames EXISTING_DIR] group/id ... (1–100 scenes)\n"
    FileHandle.standardError.write(Data((usage + error.localizedDescription + "\n").utf8))
    exit(EXIT_FAILURE)
}
