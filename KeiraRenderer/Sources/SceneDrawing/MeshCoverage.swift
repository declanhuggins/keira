// SPDX-License-Identifier: MIT

import Metal

/// Optional multisampling for the mesh pass only. A device without the
/// requested sample count uses the highest lower supported count.
struct MeshCoverage {
    let samples: Int
    let surface: MTLRenderPipelineState
    let additive: MTLRenderPipelineState
    let seed: MTLRenderPipelineState

    init?(device: MTLDevice, library: MTLLibrary, descriptor: MTLRenderPipelineDescriptor, requested: Int) {
        guard let count = [8, 4, 2].first(where: { $0 <= requested && device.supportsTextureSampleCount($0) }),
              let state = descriptor.copy() as? MTLRenderPipelineDescriptor else { return nil }
        state.rasterSampleCount = count
        let color = state.colorAttachments[0]!
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        guard let surface = try? device.makeRenderPipelineState(descriptor: state) else { return nil }
        color.destinationRGBBlendFactor = .one
        guard let additive = try? device.makeRenderPipelineState(descriptor: state) else { return nil }
        color.isBlendingEnabled = false
        state.vertexFunction = library.makeFunction(name: "meshSeedVertex")
        state.fragmentFunction = library.makeFunction(name: "meshSeedFragment")
        guard let seed = try? device.makeRenderPipelineState(descriptor: state) else { return nil }
        self.samples = count
        self.surface = surface
        self.additive = additive
        self.seed = seed
    }

    struct Targets {
        let color: MTLTexture
        let depth: MTLTexture
        let background: MTLTexture?
    }

    func targets(for output: MTLTexture, seeded: Bool) -> Targets? {
        let device = output.device
        let tiled = device.supportsFamily(.apple1)
        // Limit private multisample allocations to 96 MiB of color and
        // depth. Apple GPU tile attachments never spill into main memory.
        let pixels = output.width * output.height
        guard pixels * samples <= (tiled ? 33_554_432 : 8_388_608),
              !seeded || pixels <= 8_388_608 else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: output.pixelFormat,
            width: output.width, height: output.height, mipmapped: false)
        var background: MTLTexture?
        if seeded {
            desc.storageMode = .private
            desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
            guard let texture = device.makeTexture(descriptor: desc) else { return nil }
            background = texture
        }
        desc.textureType = .type2DMultisample
        desc.sampleCount = samples
        desc.storageMode = tiled ? .memoryless : .private
        desc.usage = .renderTarget
        guard let color = device.makeTexture(descriptor: desc) else { return nil }
        desc.pixelFormat = .depth32Float
        guard let depth = device.makeTexture(descriptor: desc) else { return nil }
        return Targets(color: color, depth: depth, background: background)
    }
}
