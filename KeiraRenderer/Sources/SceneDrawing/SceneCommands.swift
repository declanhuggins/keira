// SPDX-License-Identifier: MIT

import CoreImage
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
    private var previousSlots = Set<Slot>()
    private(set) var frameNumber: UInt64 = 0
    private var ordered = false
    var hasOrderedConsumer: Bool { ordered }
    var reservePuppetStorage = false
    private(set) var scratchBytes = 0

    func temporary(_ descriptor: MTLTextureDescriptor) -> MTLTexture? {
        var ignored = 0
        return temporary(descriptor, reusing: &ignored)
    }

    /// Charge an allocation once. A hit reuses storage within the existing
    /// bounded pool, while operator limits still count every sampled pixel.
    func temporary(_ descriptor: MTLTextureDescriptor, reusing pixels: inout Int) -> MTLTexture? {
        guard ordered, descriptor.storageMode == .private, descriptor.mipmapLevelCount == 1,
              descriptor.textureType == .type2D, descriptor.sampleCount == 1 else {
            return queue.device.makeTexture(descriptor: descriptor)
        }
        let key = Slot(width: descriptor.width, height: descriptor.height, format: descriptor.pixelFormat,
                       usage: descriptor.usage.rawValue)
        let index = cursors[key, default: 0]
        if let textures = scratch[key], index < textures.count {
            cursors[key] = index + 1
            pixels += descriptor.width * descriptor.height
            return textures[index]
        }
        guard let texture = queue.device.makeTexture(descriptor: descriptor) else { return nil }
        // Leave room for the many small puppet and effect attachments
        // that follow the first full-screen backgrounds.
        let capacity = 64 * 1024 * 1024
        let limit = reservePuppetStorage && texture.allocatedSize > capacity / 12 ? capacity / 3 : capacity
        if scratch.count < 128, index < 16, scratchBytes + texture.allocatedSize <= limit {
            scratch[key, default: []].append(texture)
            cursors[key] = index + 1
            scratchBytes += texture.allocatedSize
        }
        return texture
    }

    // A private intermediate can return to the pool as soon as its final
    // reader is encoded on our queue. Never recycle a layer output, canvas,
    // upload or snapshot. Keep all still-live entries before the cursor.
    func recycleIntermediate(_ texture: MTLTexture) {
        guard ordered else { return }
        let key = Slot(width: texture.width, height: texture.height, format: texture.pixelFormat,
                       usage: texture.usage.rawValue)
        guard let count = cursors[key], count > 0,
              let slot = scratch[key]?.prefix(count).firstIndex(where: { $0 === texture }) else { return }
        scratch[key]?.swapAt(slot, count - 1)
        cursors[key] = count - 1
    }

    // Only an exact, current canvas can be continued in place. A CI
    // transform, mask, backdrop dependency or crop breaks that identity.
    private var canvas: (image: CIImage, texture: MTLTexture)?
    private var presentation: (image: CIImage, texture: MTLTexture)?

    func registerCanvas(_ image: CIImage, texture: MTLTexture) {
        guard active, image.extent == CGRect(x: 0, y: 0, width: texture.width, height: texture.height),
              texture.pixelFormat == .rgba16Float, texture.usage.contains(.renderTarget) else { return }
        canvas = (image, texture)
    }

    func takeCanvas(_ image: CIImage) -> MTLTexture? {
        guard let hit = canvas, hit.image === image else { return nil }
        canvas = nil
        return hit.texture
    }

    func texture(for image: CIImage) -> MTLTexture? {
        guard let hit = canvas, hit.image === image else { return nil }
        return hit.texture
    }

    func finishCanvas(_ image: CIImage) {
        if ordered, let texture = texture(for: image) { presentation = (image, texture) }
    }

    func presentationTexture(for image: CIImage) -> MTLTexture? {
        guard let hit = presentation, hit.image === image else { return nil }
        return hit.texture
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
        presentation = nil
        active = true
        frameNumber &+= 1
        ordered = consumingQueue === queue
        defer {
            canvas = nil
            active = false
            if ordered {
                // Leave room for the next zoom level. Only drop our references.
                // Submitted command buffers retain their own attachments.
                for key in scratch.keys where cursors[key] == nil && !previousSlots.contains(key) {
                    for texture in scratch.removeValue(forKey: key) ?? [] { scratchBytes -= texture.allocatedSize }
                }
                previousSlots = Set(cursors.keys)
            }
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
            presentation = nil
            if recording != nil { generation &+= 1 }
            resetRecording()
            try? synchronize()
            throw error
        }
    }

    // After a failed frame has synchronized, leave room in the pool for
    // attachments at the smaller resolution chosen for the retry.
    func discardOversizedScratch() {
        // A completed upload at the rejected size can fill the source
        // cache even when the last encoder happened to commit. Release
        // fitted sources as well as transient targets before the retry.
        generation &+= 1
        scratch.removeAll()
        scratchBytes = 0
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
