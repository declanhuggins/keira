// SPDX-License-Identifier: MIT
// Private review only. Compile this entry point with the MIT provider's
// Launch and SceneFrames implementations, without launching an app or IPC.
import CoreImage
import Foundation
import Metal

@main
enum SceneSequence {
    static func main() {
        do {
            try render()
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func render() throws {
        let args = CommandLine.arguments
        guard args.count == 4, let queue = MTLCreateSystemDefaultDevice()?.makeCommandQueue() else {
            throw ProviderError.configuration("expected project, assets, frame indices and Metal")
        }
        let indices = try args[3].split(separator: ",").map { raw -> Int in
            guard let index = Int(raw), (0..<360).contains(index) else {
                throw ProviderError.configuration("frame index")
            }
            return index
        }
        let selected = Set(indices)
        guard let last = indices.last, indices == selected.sorted() else {
            throw ProviderError.configuration("ordered frame indices")
        }
        let width = 1280, height = 720, fps = 30
        let launch = try Launch([
            "SCENE_GUI_PROJECT": args[1],
            "KEIRA_SCENE_ASSETS_DIRECTORY": args[2],
            "KEIRA_SCENE_PREVIEW_SURFACE": "1",
            "KEIRA_SCENE_RENDITION_PIXEL_WIDTH": String(width),
            "KEIRA_SCENE_RENDITION_PIXEL_HEIGHT": String(height),
            "SCENE_GUI_MAX_FPS": String(fps),
            "SCENE_JS_RUNTIME": "0",
            "SCENE_AUDIO_DISABLE": "1"
        ])
        let graph = try SceneFrames(config: launch)
        var options: [CIContextOption: Any] = [.cacheIntermediates: false]
        if !graph.composition.requiresLinearColor {
            options[.workingColorSpace] = CGColorSpace(name: CGColorSpace.extendedSRGB)!
        }
        let gpu = CIContext(mtlCommandQueue: queue, options: options)
        let output = CGColorSpace(name: CGColorSpace.sRGB)!
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        var bytes = Data(count: width * height * 4)
        // Warm up every preceding frame, including the GPU work. Direct seeks
        // can give the wrong result for feedback effects and particle history.
        for index in 0...last {
            try autoreleasepool {
                let image = try graph.image(at: Double(index) / Double(fps), bounds: bounds,
                                            scale: launch.resolution, pointer: nil, spectrum: [])
                try bytes.withUnsafeMutableBytes { buffer in
                    guard let base = buffer.baseAddress else { throw ProviderError.frame }
                    let target = CIRenderDestination(bitmapData: base, width: width, height: height,
                                                     bytesPerRow: width * 4, format: .BGRA8)
                    target.colorSpace = output
                    target.isFlipped = true
                    try gpu.startTask(toRender: image, from: bounds, to: target, at: .zero).waitUntilCompleted()
                }
                if selected.contains(index) {
                    try FileHandle.standardOutput.write(contentsOf: bytes)
                }
            }
        }
    }
}
