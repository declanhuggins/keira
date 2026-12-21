// SPDX-License-Identifier: MIT

import Metal

/// All image, sprite and mesh work belonging to a composition runs on one
/// serial Metal queue. CPU access, foreign queues and snapshots explicitly
/// wait for completion. The caller serializes frame construction.
final class SceneCommands {
    let queue: MTLCommandQueue
    private var pending: [(buffer: MTLCommandBuffer, pixels: Int)] = []
    private var pendingPixels = 0
    private(set) var active = false
    private(set) var generation = 0

    // Scratch can be reused only when every consumer submits to this
    // same queue before the next frame. Snapshots may outlive the frame.
    private struct Slot: Hashable {
        let width, height: Int
        let format: MTLPixelFormat
        let usage: MTLTextureUsage.RawValue
    }
    private var scratch: [Slot: [MTLTexture]] = [:]
    private var cursors: [Slot: Int] = [:]
    private var ordered = false
    private(set) var scratchBytes = 0

    func temporary(_ descriptor: MTLTextureDescriptor) -> MTLTexture? {
        guard ordered, descriptor.storageMode == .private, descriptor.mipmapLevelCount == 1,
              descriptor.textureType == .type2D, descriptor.sampleCount == 1 else {
            return queue.device.makeTexture(descriptor: descriptor)
        }
        let key = Slot(width: descriptor.width, height: descriptor.height, format: descriptor.pixelFormat,
                       usage: descriptor.usage.rawValue)
        let index = cursors[key, default: 0]
        if let textures = scratch[key], index < textures.count {
            cursors[key] = index + 1
            return textures[index]
        }
        guard let texture = queue.device.makeTexture(descriptor: descriptor) else { return nil }
        if scratch.count < 128, index < 16, scratchBytes + texture.allocatedSize <= 64 * 1024 * 1024 {
            scratch[key, default: []].append(texture)
            cursors[key] = index + 1
            scratchBytes += texture.allocatedSize
        }
        return texture
    }

    private var recording: MTLCommandBuffer?
    private var recordedPasses = 0
    private var recordedPixels = 0

    init(queue: MTLCommandQueue? = nil) throws {
        guard let queue = queue ?? MTLCreateSystemDefaultDevice()?.makeCommandQueue() else {
            throw SceneDrawingError.unsupported("scene drawing without Metal")
        }
        self.queue = queue
    }

    func frame<T>(consumingQueue: MTLCommandQueue? = nil, _ draw: () throws -> T) throws -> T {
        guard !active else { throw SceneDrawingError.invalid("nested render") }
        active = true
        ordered = consumingQueue === queue
        defer {
            active = false
            ordered = false
            cursors.removeAll(keepingCapacity: true)
        }
        do {
            let output = try draw()
            try commitRecording()
            // An explicitly ordered consumer can encode presentation immediately.
            // Foreign queues and CPU readers need actual completion.
            if consumingQueue !== queue { try synchronize() }
            return output
        } catch {
            if recording != nil { generation &+= 1 }
            resetRecording()
            try? synchronize()
            throw error
        }
    }

    func commandBuffer() -> MTLCommandBuffer? {
        recording ?? queue.makeCommandBuffer()
    }

    func submit(_ buffer: MTLCommandBuffer, pixels: Int) throws {
        recording = buffer
        recordedPasses += 1
        recordedPixels += pixels
        // Group small encoders without starving the GPU of larger draws.
        if !active || recordedPasses >= 8 || recordedPixels >= 4_194_304 {
            try commitRecording()
        }
        if !active { try synchronize() }
    }

    private func resetRecording() {
        recording = nil
        recordedPasses = 0
        recordedPixels = 0
    }

    private func commitRecording() throws {
        guard let buffer = recording else { return }
        let pixels = recordedPixels
        resetRecording()
        // Only new allocations incur queue pressure. Reused maps are still
        // charged to each operator's own texture and sampling limits.
        while let first = pending.first, pending.count >= 8 || pendingPixels + pixels > 16_777_216 ||
                first.buffer.status == .completed || first.buffer.status == .error {
            try retire()
        }
        buffer.commit()
        pending.append((buffer, pixels))
        pendingPixels += pixels
    }

    private func retire() throws {
        let item = pending.removeFirst()
        pendingPixels -= item.pixels
        if item.buffer.status != .completed {
            item.buffer.waitUntilCompleted()
            if item.buffer.status != .completed {
                generation &+= 1
                for other in pending { other.buffer.waitUntilCompleted() }
                pending.removeAll(keepingCapacity: true)
                pendingPixels = 0
                throw SceneDrawingError.invalid("Metal command failed")
            }
        }
    }

    func synchronize() throws {
        try commitRecording()
        while !pending.isEmpty { try retire() }
    }
}
