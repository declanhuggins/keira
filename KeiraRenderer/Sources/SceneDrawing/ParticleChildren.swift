// SPDX-License-Identifier: MIT

import CoreImage

typealias ParticleSink = (CIImage, CGAffineTransform, Vector, Double, Blend) throws -> Void

/// A short, seekable history, never an accumulated event queue. Death and
/// spawn effects can outlive a parent by one additional pool of births.
struct ParticleEvents {
    struct Sample {
        let key: UInt64
        let spawn: Vector
        let position: Vector
        let age: Double
        let lifetime: Double
        let alive: Bool
    }

    let enabled: Bool
    let needsHistory: Bool
    var samples = [Sample]()

    init(_ children: [ParticleChild]) {
        enabled = children.contains { $0.mode != .independent }
        needsHistory = children.contains { $0.mode == .spawn || $0.mode == .death }
    }
}

struct ParticleChild {
    enum Mode: String {
        case independent = ""
        case follow = "eventfollow"
        case spawn = "eventspawn"
        case death = "eventdeath"
    }

    let mode: Mode
    let instances: Int
    private let system: SpriteSystem
    var hasMovement: Bool { system.hasMovement }
    var usesSpectrum: Bool { system.usesSpectrum }
    var canBatch: Bool { system.canBatch(system.material.blend) }
    private let placement: CGAffineTransform
    private let depth: Double
    private let depthScale: Double
    private let probability: Double

    init(system: SpriteSystem, item: Object, parentCount: Int, bindings: Bindings) throws {
        guard let mode = try Mode(rawValue: item.text("type").lowercased()),
              system.material.programs.isEmpty, !system.material.readsCanvas else {
            throw SceneDrawingError.unsupported("child particle type or material")
        }
        try item.rejectActive(["flags", "controlpointstartindex"])
        let origin = try bindings.vector(item, "origin")
        let scale = try bindings.vector(item, "scale", .white)
        let angles = try bindings.vector(item, "angles")
        let chance = try bindings.scalar(item, "probability", 1)
        guard let count = try Int(exactly: bindings.scalar(item, "maxcount", 20)),
              (0...65536).contains(count), (0...100).contains(chance), angles.x == 0, angles.y == 0,
              abs(scale.x) <= 100, abs(scale.y) <= 100 else {
            throw SceneDrawingError.invalid("child particle options")
        }
        self.system = system
        self.mode = mode
        depth = origin.z
        depthScale = scale.z
        probability = chance > 1 ? chance * 0.01 : chance
        instances = mode == .independent ? 1 : min(parentCount, count)
        placement = CGAffineTransform(translationX: origin.x, y: origin.y)
            .rotated(by: angles.z * .pi / 180).scaledBy(x: scale.x, y: scale.y)
    }

    func draw(events: ParticleEvents, time: Double, transform: CGAffineTransform,
              canvas: inout CIImage, pointer: CGPoint?, spectrum: [Float], wind: CGSize, camera: CGAffineTransform?,
              instance: UInt64, appearance: ParticleAppearance, budget: ParticleFrameBudget,
              batch: SpriteBatch?, sink: ParticleSink?, world: WorldParticleProjection?,
              perspective: ParticlePerspective?) throws -> Bool {
        guard instances > 0, probability > 0 else { return false }
        let material = system.material
        // Each child particle has its own lifetime. Sampling a single
        // animated image here would synchronize every particle in the pool.
        let sheet = batch.flatMap { batch in
            system.sequence.map { SpriteSequence.Draw(sequence: $0, batch: batch,
                tint: material.tint * material.brightness, opacity: material.alpha) }
        }
        func render(at point: Vector, age: Double, key: UInt64, into canvas: inout CIImage) throws -> Bool {
            let matrix = placement.concatenating(CGAffineTransform(translationX: point.x, y: point.y))
                .concatenating(transform)
            guard abs(matrix.a * matrix.d - matrix.b * matrix.c) > 1e-12 else { return false }
            let image = sheet != nil ? material.texture.first : material.texture.frame(at: age)
                .tint(material.tint * material.brightness, alpha: material.alpha)
            let previous = batch?.immutableSource
            batch?.immutableSource = sheet?.sequence.page ?? (material.texture.isAnimated ? nil : material.texture.first)
            defer { batch?.immutableSource = previous }
            return try system.draw(image, time: age, transform: matrix, blend: material.blend,
                                   canvas: &canvas, pointer: pointer, spectrum: spectrum, wind: wind, camera: camera,
                                   budget: budget, batch: batch, sink: sink, instance: key, inherited: appearance,
                                   world: world?.child(offset: point.z + depth, scale: depthScale),
                                   perspective: perspective?.child(offset: point.z + depth, scale: depthScale),
                                   sheet: sheet)
        }
        if mode == .independent {
            return try render(at: .zero, age: time, key: instance, into: &canvas)
        }
        var drawn = false
        var available = instances
        for event in events.samples.reversed() {
            if available == 0 { break }
            var random = ParticleRandom(state: event.key ^ 0xBF58476D1CE4E5B9)
            guard random.next() < probability else { continue }
            let point: Vector
            let age: Double
            switch mode {
            case .follow where event.alive: (point, age) = (event.position, event.age)
            case .spawn: (point, age) = (event.spawn, event.age)
            case .death where event.age >= event.lifetime:
                (point, age) = (event.position, event.age - event.lifetime)
            default: continue
            }
            available -= 1
            if try render(at: point, age: age, key: event.key, into: &canvas) { drawn = true }
        }
        return drawn
    }
}
