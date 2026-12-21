// SPDX-License-Identifier: MIT
import Dispatch
import Metal

/// CPU pose uploads cannot rely on GPU queue ordering. A slot is writable
/// again only after the command buffer that reads it has finished. A busy
/// or full cache falls back to a one-use allocation without blocking.
final class MeshPoseBuffers {
    private struct Slot {
        let buffer: MTLBuffer
        let ready = DispatchSemaphore(value: 0)
    }

    private var slots: [Int: [Slot]] = [:]
    private var count = 0
    private let limit: Int
    private(set) var bytes = 0

    init(limit: Int = 16 * 1024 * 1024) { self.limit = limit }

    func acquire(length: Int, for commands: MTLCommandBuffer) -> MTLBuffer? {
        let slot: Slot
        if let cached = slots[length]?.first(where: { $0.ready.wait(timeout: .now()) == .success }) {
            slot = cached
        } else {
            guard let buffer = commands.device.makeBuffer(length: length, options: .storageModeShared) else { return nil }
            guard count < 64, buffer.allocatedSize <= limit - bytes else { return buffer }
            slot = Slot(buffer: buffer)
            slots[length, default: []].append(slot)
            count += 1
            bytes += buffer.allocatedSize
        }
        commands.addCompletedHandler { [ready = slot.ready] _ in ready.signal() }
        return slot.buffer
    }
}
