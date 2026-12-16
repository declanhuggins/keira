// SPDX-License-Identifier: MIT

import CoreImage
import Metal

/// Velocity, dye and pressure share two ping-pong textures. The third grid
/// holds, in turn, curl, divergence and the normals used to shade the dye.
final class FluidEffectSolver {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let context: CIContext
    private let pipeline: MTLComputePipelineState
    private let space = CGColorSpace(name: CGColorSpace.extendedSRGB)!
    private let mask: MTLTexture
    private let color: MTLTexture
    private let state: MTLTexture
    private let scratch: MTLTexture
    private let auxiliary: MTLTexture
    private var last: (tick: Int, cursor: CGPoint, size: CGSize)?

    private static func texture(_ gpu: MTLDevice, _ w: Int, _ h: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w,
                                                                  height: h, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        guard let texture = gpu.makeTexture(descriptor: descriptor) else {
            throw SceneDrawingError.budget("fluid texture")
        }
        return texture
    }

    init(mask: CIImage, color: CIImage) throws {
        guard let gpu = MTLCreateSystemDefaultDevice(), let queue = gpu.makeCommandQueue(),
              let upload = queue.makeCommandBuffer() else {
            throw SceneDrawingError.unsupported("fluid simulation without Metal")
        }
        device = gpu
        self.queue = queue
        context = CIContext(mtlCommandQueue: queue, options: [.workingColorSpace: space, .cacheIntermediates: false])
        let library = try gpu.makeLibrary(source: Self.kernel, options: nil)
        guard let function = library.makeFunction(name: "fluid") else {
            throw SceneDrawingError.invalid("fluid kernel")
        }
        pipeline = try gpu.makeComputePipelineState(function: function)
        // The exported flow mask sets the simulation aspect and resolution.
        // Grid storage is independent of the scene's presentation dimensions.
        let w = max(16, Int(mask.extent.width)), h = max(16, Int(mask.extent.height))
        guard w <= 256, h <= 256 else { throw SceneDrawingError.budget("fluid grid") }
        state = try Self.texture(gpu, w, h)
        scratch = try Self.texture(gpu, w, h)
        auxiliary = try Self.texture(gpu, w, h)
        self.mask = try Self.texture(gpu, Int(mask.extent.width), Int(mask.extent.height))
        self.color = try Self.texture(gpu, Int(color.extent.width), Int(color.extent.height))
        context.render(mask, to: self.mask, commandBuffer: upload, bounds: mask.extent, colorSpace: space)
        context.render(color, to: self.color, commandBuffer: upload, bounds: color.extent, colorSpace: space)
        upload.commit()
        upload.waitUntilCompleted()
        guard upload.status == .completed else { throw SceneDrawingError.invalid("fluid mask upload") }
    }

    func apply(to image: CIImage, time: Double, pointer: CGPoint, settings: [SIMD4<Float>]) throws -> CIImage {
        let bounds = image.extent.integral
        guard bounds.origin == .zero, (1...16384).contains(bounds.width), (1...16384).contains(bounds.height),
              bounds.width * bounds.height <= 16_777_216 else { throw SceneDrawingError.budget("fluid output") }
        guard time.isFinite, (0...1e12).contains(time), pointer.x.isFinite, pointer.y.isFinite,
              settings.count == 7 else { throw SceneDrawingError.invalid("fluid frame") }
        let source = try Self.texture(device, Int(bounds.width), Int(bounds.height))
        let result = try Self.texture(device, source.width, source.height)
        guard let commands = queue.makeCommandBuffer() else { throw SceneDrawingError.budget("fluid commands") }
        context.render(image, to: source, commandBuffer: commands, bounds: bounds, colorSpace: space)

        // Fixed steps are independent of refresh rate. A seek replays only
        // a bounded warmup, never the preceding duration of the wallpaper.
        let tick = Int(floor(time * 30))
        let gap = tick - (last?.tick ?? 0)
        let reset = last?.size != bounds.size || gap < 0 || gap > 8
        let steps = reset ? min(8, tick + 1) : gap
        let cursor = CGPoint(x: min(1, max(0, pointer.x)), y: min(1, max(0, pointer.y)))
        let previous = reset ? cursor : last?.cursor ?? cursor
        let start = SIMD2(Float(previous.x), Float(previous.y))
        let delta = (SIMD2(Float(cursor.x), Float(cursor.y)) - start) / Float(max(1, steps))
        if reset {
            let grid = CGRect(x: 0, y: 0, width: state.width, height: state.height)
            context.render(CIImage(color: .clear).cropped(to: grid),
                           to: state, commandBuffer: commands, bounds: grid, colorSpace: space)
        }
        var motion = SIMD4<Float>.zero
        func stage(_ index: UInt32, _ input: MTLTexture, _ field: MTLTexture, _ output: MTLTexture) throws {
            guard let encoder = commands.makeComputeCommandEncoder() else {
                throw SceneDrawingError.budget("fluid pass")
            }
            encoder.setComputePipelineState(pipeline)
            var step = index
            encoder.setBytes(&step, length: MemoryLayout<UInt32>.stride, index: 0)
            settings.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
            encoder.setBytes(&motion, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
            for (i, texture) in [input, field, mask, color, source, output].enumerated() {
                encoder.setTexture(texture, index: i)
            }
            encoder.dispatchThreads(MTLSize(width: output.width, height: output.height, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            encoder.endEncoding()
        }
        for i in 0..<steps {
            let position = start + delta * Float(i + 1)
            motion = SIMD4(position.x, position.y, delta.x, delta.y)
            try stage(0, state, state, auxiliary)
            try stage(1, state, auxiliary, scratch)
            try stage(2, scratch, scratch, auxiliary)
            try stage(3, scratch, auxiliary, state)
            for iteration: UInt32 in 4...12 {
                let even = iteration.isMultiple(of: 2)
                try stage(iteration, even ? state : scratch, auxiliary, even ? scratch : state)
            }
            try stage(13, scratch, auxiliary, state)
            try stage(14, state, auxiliary, scratch)
            try stage(15, scratch, auxiliary, state)
        }
        try stage(16, state, state, auxiliary)
        try stage(17, state, auxiliary, result)
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed,
              let output = CIImage(mtlTexture: result, options: [.colorSpace: space]) else {
            throw SceneDrawingError.invalid("fluid output")
        }
        if steps != 0 { last = (tick, cursor, bounds.size) }
        return output.cropped(to: image.extent)
    }
}
