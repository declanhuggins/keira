// SPDX-License-Identifier: MIT

/// Keep only time-independent launch state, shared across successive
/// frames of the same emitter and event. At most 32,768 launches are
/// retained per SpritePass. Eviction affects speed but never birth order.
final class ParticleBursts {
    final class Identity {}
    struct Launch {
        let position: SIMD2<Double>
        let velocity: SIMD2<Double>
        let lifetime: Double
        let size, rotation, spin, opacity: Double
        let color: Vector
    }

    static let sizes = 512...32_768
    private var entries = [(emitter: Identity, instance: UInt64, launches: [Launch])]()
    private(set) var count = 0

    func samples(for emitter: Identity, instance: UInt64) -> [Launch]? {
        entries.first { $0.emitter === emitter && $0.instance == instance }?.launches
    }

    func remember(_ launches: [Launch], for emitter: Identity, instance: UInt64) {
        guard Self.sizes.contains(launches.count) else { return }
        while count + launches.count > Self.sizes.upperBound { count -= entries.removeFirst().launches.count }
        entries.append((emitter, instance, launches))
        count += launches.count
    }
}
