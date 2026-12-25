// SPDX-License-Identifier: MIT

import CoreImage

typealias MoteSink = (CIImage, CGAffineTransform, Vector, Double, Blend, SIMD2<Float>) throws -> Void

extension MoteProgram {
    func shade(red: Double, z: Double, depth: SIMD2<Double>) -> (tint: Vector, edges: SIMD2<Float>) {
        let unit = (worldBlur ? (depth.x + depth.y * z) / 500 + 0.5 : (z + 1) / 2).clamped(to: 0...1)
        let focus = unit * unit * (3 - 2 * unit)
        let width = Float(worldBlur ? 0.5 * focus * focus * focus : 0.4 * focus)
        let edges = SIMD2((worldBlur ? 0.5 : 0.4) - width, 0.5 + width)
        return (first + (second - first) * red, edges)
    }
}

/// The host layer controls the appearance of the entire particle hierarchy.
/// Resolve live values at scene time even for children running on an event clock.
struct ParticleAppearance {
    let size: Double
    let opacity: Double
    let tint: Vector
    var brightness: Double = 1
}

/// Independent subsystems use the layer's emission controls. Resolve
/// bindings once, then let each emitter apply them to its own base rate.
private struct ParticleEmission {
    let speed: Double
    let count: Double
    let schedule: ParticleSchedule?
    private(set) var liveCount: Track?
    let playback: Track?
    var clockScale: Double

    init(_ overrides: Object, bindings: Bindings) throws {
        speed = try bindings.scalar(overrides, "speed", 1)
        if let source = (overrides["rate"] as? Object)?["script"] as? String, !source.isEmpty {
            playback = try bindings.track(overrides, "rate", .white)
        } else {
            playback = nil
        }
        // "rate" in the desktop property namespace is the built-in playback
        // percentage. Only a direct link to that key has this meaning.
        let setting = overrides["rate"] as? Object
        let link = setting?["user"]
        let descriptor = link as? Object
        let key = link as? String ?? descriptor?["name"] as? String
        let builtIn = key == "rate" && descriptor?["condition"] == nil && setting?["condition"] == nil
        if playback != nil {
            clockScale = 1
        } else {
            clockScale = try builtIn ? 100 : max(0, bindings.scalar(overrides, "rate", 1))
        }
        if let setting = overrides["count"] as? Object, let animation = setting["animation"] as? Object {
            try setting.rejectActive(["script"])
            schedule = try ParticleSchedule(bindings.track(overrides, "count", .white), timeline: animation)
            count = 1
        } else if let source = (overrides["count"] as? Object)?["script"] as? String, !source.isEmpty {
            schedule = nil
            liveCount = try bindings.track(overrides, "count", .white)
            count = 1
        } else {
            schedule = nil
            count = try bindings.scalar(overrides, "count", 1)
        }
    }
}

/// Birth ordinals are added to the seed. Isolate repeated systems so adjacent
/// layer IDs cannot replay the same births one tick apart. The lowest authored
/// ID retains the original phase, independently of layer order or visibility.
struct ParticleStream {
    private let base: UInt64
    private let isolated: Bool

    static func layers(_ objects: [Object], ids: [Int: Int], selectable: Bool) -> [Int: Self] {
        var result = [Int: Self]()
        var seen = Set<String>()
        for (id, index) in ids.sorted(by: { $0.key < $1.key }) {
            let layer = objects[index]
            guard let path = (layer["particle"] ?? layer["particlesystem"]) as? String else { continue }
            let key = path.replacingOccurrences(of: "\\", with: "/").lowercased()
            // An option can remove a sibling entirely. Never select a new
            // primary for the surviving systems when the user toggles one.
            let primary = !selectable && seen.insert(key).inserted
            result[index] = Self(base: UInt64(id) &+ 1, isolated: !primary)
        }
        for (index, layer) in objects.enumerated() where layer["id"] == nil {
            if (layer["particle"] ?? layer["particlesystem"]) != nil {
                result[index] = Self(base: (1 << 63) | UInt64(index + 1), isolated: true)
            }
        }
        return result
    }

    static func standalone(_ layer: Object, bindings: Bindings) throws -> Self {
        let id = abs(try bindings.scalar(layer, "id", 1))
        guard id < Double(UInt64.max) else { throw SceneDrawingError.invalid("particle layer identifier") }
        return Self(base: UInt64(id) &+ 1, isolated: true)
    }

    func seed(emitter index: Int) -> UInt64 {
        let stream = base &+ UInt64(index) &* 0x2545F4914F6CDD1D
        return isolated ? (stream << 32) ^ stream : stream
    }

    var childScope: UInt64 { isolated ? seed(emitter: 0) : 0 }
}

struct SpriteSystem {
    let material: Material
    let capacity: Int
    let sequence: SpriteSequence?
    private let emitters: [SpriteEmitter]
    private let trail: SpriteTrail?
    private let rope: ParticleRope?
    private let drawsHead: Bool
    private let children: [ParticleChild]
    private let childScope: UInt64
    private let sizeTrack: Track
    private let opacityTrack: Track
    private let colorTrack: Track
    private let brightnessTrack: Track
    private let points: ParticleControlPoints
    var hasMovement: Bool {
        emitters.contains(where: \.hasMovement) || children.contains(where: \.hasMovement)
    }
    var usesSpectrum: Bool {
        emitters.contains(where: \.usesSpectrum) || children.contains { $0.usesSpectrum }
    }
    func canBatch(_ blend: Blend) -> Bool {
        if case .filter = blend, !blend.isAdditive { return false }
        return children.allSatisfy(\.canBatch)
    }

    init(_ path: String, layer: Object, resources: SceneResources, bindings: Bindings,
         stream: ParticleStream? = nil, exported: Bool = false) throws {
        var remaining = 16
        try self.init(path, layer: layer, resources: resources, bindings: bindings, ancestors: [], remaining: &remaining,
                      stream: stream, exported: exported)
    }

    private init(_ path: String, layer: Object, resources: SceneResources, bindings: Bindings,
                 ancestors: Set<String>, remaining: inout Int, inheritedEmission: ParticleEmission? = nil,
                 stream: ParticleStream? = nil, exported: Bool) throws {
        let key = path.replacingOccurrences(of: "\\", with: "/").lowercased()
        guard !ancestors.contains(key) else { throw SceneDrawingError.invalid("particle system cycle") }
        guard remaining > 0, ancestors.count < 4 else { throw SceneDrawingError.budget("child particle systems") }
        remaining -= 1
        let spec = try resources.json(path)
        let emissions = try spec.objects("emitter", limit: 16)
        guard !emissions.isEmpty else { throw SceneDrawingError.invalid("particle emitter") }
        let renderers = try spec.objects("renderer", limit: 2)
        let renderer = renderers.first ?? [:]
        let style = try renderer.text("name", default: "sprite").lowercased()
        drawsHead = renderers.count == 2
        if drawsHead {
            guard style == "sprite", try renderers[1].text("name").lowercased() == "spritetrail" else {
                throw SceneDrawingError.unsupported("combined particle renderers")
            }
            trail = try SpriteTrail(renderers[1], bindings: bindings, exported: exported)
        } else {
            trail = try style == "spritetrail" ? SpriteTrail(renderer, bindings: bindings, exported: exported) : nil
        }
        guard trail != nil || ["sprite", "spriterenderer", "renderersprite", "rope", "ropetrail"].contains(style) else {
            throw SceneDrawingError.unsupported("particle renderer \(style)")
        }
        guard let reference = (spec["material"] ?? renderer["material"]) as? String else {
            throw SceneDrawingError.invalid("particle material")
        }
        material = try resources.material(reference, bindings: bindings)
        // A velocity-aligned sprite still samples its atlas by particle age.
        // Trail stretching changes quad geometry, not the animation clock.
        if ["sprite", "spriterenderer", "renderersprite", "spritetrail"].contains(style), !drawsHead,
           (layer["effects"] as? [Object])?.isEmpty != false,
           material.programs.isEmpty, material.mote == nil {
            sequence = try SpriteSequence(material.texture.frames, spec: spec, bindings: bindings,
                                          coverage: material.texture.texFormat == 9)
        } else { sequence = nil }
        if material.mote != nil, !ancestors.isEmpty || style != "sprite" || drawsHead {
            throw SceneDrawingError.unsupported("particle palette renderer")
        }
        let instance = layer["instanceoverride"] as? Object ?? [:]
        let overrides = try bindings.scalar(instance, "enabled", 1) == 0 ? [:] : instance
        if !ancestors.isEmpty, let start = layer["controlpointstartindex"] as? Int, start != 0 {
            try spec.requireNeutralParticlePoints(bindings, startingAt: 0)
            guard !overrides.keys.contains(where: { $0.hasPrefix("controlpoint") }) else {
                throw SceneDrawingError.unsupported("child control point overrides")
            }
        }
        let appearance = ancestors.isEmpty ? overrides : [:]
        sizeTrack = try bindings.track(appearance, "size", .white)
        opacityTrack = try bindings.track(appearance, "alpha", .white)
        brightnessTrack = try bindings.track(appearance, "brightness", .white)
        points = try ParticleControlPoints(spec, overrides: appearance, bindings: bindings)
        let hasPicker = appearance["colorn"] != nil
        colorTrack = try bindings.track(appearance, hasPicker ? "colorn" : "color", .white, count: 3)
        guard (0...1000).contains(sizeTrack.at(0).x) else { throw SceneDrawingError.budget("particle size") }
        var controls = try inheritedEmission ?? ParticleEmission(overrides, bindings: bindings)
        // Independent exported children share the parent's playback rate.
        // Loose child definitions retain their local fixed-rate clock.
        if !exported, inheritedEmission != nil { controls.clockScale = 1 }
        childScope = stream?.childScope ?? 0
        let stream = try stream ?? ParticleStream.standalone(layer, bindings: bindings)
        let opacityTimeline = opacityTrack.usesSceneTimeline ? opacityTrack : nil
        emitters = try emissions.enumerated().map { index, emission in
            try SpriteEmitter(spec, emission: emission, index: index, stream: stream, bindings: bindings,
                              overrides: overrides, controls: controls, hasPicker: hasPicker, exported: exported,
                              opacityTimeline: opacityTimeline)
        }
        let parentCount = emitters.reduce(0) { $0 + $1.capacity }
        guard try Double(parentCount) <= bindings.scalar(spec, "maxcount", 1000) else {
            throw SceneDrawingError.unsupported("shared particle pool exhaustion")
        }
        if style == "rope" || style == "ropetrail" {
            rope = try ParticleRope(renderer, isTrail: style == "ropetrail", capacity: parentCount,
                                    bindings: bindings, system: ancestors.isEmpty ? spec : nil)
        } else {
            rope = nil
        }
        var list = [ParticleChild]()
        var total = parentCount * (rope?.steps ?? (drawsHead ? 2 : 1))
        for item in try spec.objects("children", limit: 8) {
            guard try bindings.scalar(item, "enabled", 1) != 0 else { continue }
            if let raw = item.present("controlpointstartindex") {
                guard let start = raw as? Int, (0...31).contains(start) else {
                    throw SceneDrawingError.invalid("child control point index")
                }
                if start != 0 { try spec.requireNeutralParticlePoints(bindings, startingAt: start) }
                guard start == 0 || !overrides.keys.contains(where: { $0.hasPrefix("controlpoint") }) else {
                    throw SceneDrawingError.unsupported("child control point overrides")
                }
            }
            // An event already inherits its parent's spawn timing. Applying
            // the count a second time would also scale its local emission rate.
            let independent = try item.text("type").isEmpty && item["instanceoverride"] == nil
            let child = try SpriteSystem(item.text("name"), layer: item, resources: resources, bindings: bindings,
                                         ancestors: ancestors.union([key]), remaining: &remaining,
                                         inheritedEmission: independent ? controls : nil, exported: exported)
            let rule = try ParticleChild(system: child, item: item, parentCount: parentCount, bindings: bindings)
            total += max(1, child.capacity) * rule.instances
            guard total <= 65_536 else { throw SceneDrawingError.budget("child particle capacity") }
            list.append(rule)
        }
        children = list
        capacity = total
    }

    func draw(_ source: CIImage, time: Double, transform: CGAffineTransform,
              blend: Blend, canvas: inout CIImage, pointer: CGPoint? = nil,
              spectrum: [Float] = [], wind: CGSize = .zero, camera: CGAffineTransform? = nil,
              budget: ParticleFrameBudget = ParticleFrameBudget(),
              batch: SpriteBatch? = nil, sink: ParticleSink? = nil, instance: UInt64 = 0, inherited: ParticleAppearance? = nil,
              world: WorldParticleProjection? = nil, perspective: ParticlePerspective? = nil,
              moteDepth: SIMD2<Double> = SIMD2(0, 1),
              moteSink: MoteSink? = nil, sheet: SpriteSequence.Draw? = nil,
              birthGate: ((Double) -> Bool)? = nil) throws -> Bool {
        guard time.isFinite, (0...1e12).contains(time) else { throw SceneDrawingError.invalid("particle time") }
        let appearance = inherited ?? ParticleAppearance(size: sizeTrack.at(time).x, opacity: opacityTrack.at(time).x,
                                                         tint: SpriteEmitter.pickerRGB(colorTrack.at(time)),
                                                         brightness: brightnessTrack.at(time).x.clamped(to: 0...100))
        let positions = points.positions(at: time, transform: transform, camera: camera)
        var drew = false
        let local = pointer.map { $0.applying(transform.inverted()) }.map { Vector($0.x, $0.y, 0, 0) }
        let acceleration = wind.applying(transform.inverted())
        let localWind = Vector(acceleration.width, acceleration.height, 0, 0)
        var events = ParticleEvents(children)
        for emitter in emitters {
            if drawsHead {
                // The additional head shares the same deterministic births
                // and must not trigger child events a second time.
                var none = ParticleEvents([])
                if try emitter.draw(source, time: time, transform: transform, spriteScale: material.spriteScale,
                                    blend: blend, canvas: &canvas, trail: nil, rope: nil, pointer: local, points: positions,
                                    instance: instance, appearance: appearance, events: &none, spectrum: spectrum,
                                    wind: localWind, camera: camera, budget: budget, batch: batch, sink: sink,
                                    world: world, perspective: perspective, birthGate: birthGate) {
                    drew = true
                }
            }
            if try emitter.draw(source, time: time, transform: transform, spriteScale: material.spriteScale,
                                blend: blend, canvas: &canvas, trail: trail, rope: rope, pointer: local, points: positions,
                                instance: instance, appearance: appearance, events: &events, spectrum: spectrum,
                                wind: localWind, camera: camera, budget: budget, batch: batch, sink: sink, world: world,
                                perspective: perspective, mote: material.mote, moteDepth: moteDepth,
                                moteSink: moteSink, sheet: sheet, birthGate: birthGate) {
                drew = true
            }
        }
        guard !children.isEmpty else { return drew }
        // Inherited picker RGB modulates the child's own random color.
        // Convert it once even if an event starts another child system.
        let childAppearance = inherited ?? ParticleAppearance(size: appearance.size, opacity: appearance.opacity,
                                                              tint: appearance.tint * appearance.tint,
                                                              brightness: appearance.brightness)
        for child in children {
            if try child.draw(events: events, time: time, transform: transform, canvas: &canvas,
                              pointer: pointer, spectrum: spectrum, wind: wind, camera: camera,
                              instance: instance ^ childScope, appearance: childAppearance, budget: budget,
                              batch: batch, sink: sink, world: world, perspective: perspective) {
                drew = true
            }
        }
        return drew
    }
}

/// Evaluate a bounded window of particle births at an absolute time. Seeking, dropping
/// frames and changing the display rate do not accumulate simulation error.
private struct SpriteEmitter {
    static func pickerRGB(_ raw: Vector) -> Vector {
        let scale: Double = max(raw.x, raw.y, raw.z) > 1 ? 255 : 1
        return Vector(raw.x / scale, raw.y / scale, raw.z / scale, 1)
    }

    private static func shifted(_ rgb: Vector, by offset: Vector) -> Vector {
        let hsv = rgb.rgbToHSV() + offset
        return Vector(hsv.x, hsv.y.clamped(to: 0...1), hsv.z.clamped(to: 0...1), 0).hsvToRGB()
    }

    private struct Change {
        private(set) var start: Vector
        private(set) var end: Vector
        let first: Double
        let last: Double

        init(_ item: Object, bindings: Bindings, exported: Bool) throws {
            start = try bindings.vector(item, "startvalue", .white)
            end = try bindings.vector(item, "endvalue", exported ? .zero : .white)
            first = try bindings.scalar(item, "starttime").clamped(to: 0...1)
            last = try bindings.scalar(item, "endtime", 1).clamped(to: first...1)
        }

        func at(_ age: Double) -> Vector {
            if age < first { return start }
            if age >= last { return end }
            return start + (end - start) * ((age - first) / (last - first))
        }

        // The desktop picker shifts the two endpoints by the same HSV
        // difference. Their RGB interpolation then runs over particle age.
        func recolored(from swatch: Vector, to picker: Vector) -> Self {
            let offset = picker.rgbToHSV() - swatch.rgbToHSV()
            var result = self
            result.start = SpriteEmitter.shifted(start, by: offset)
            result.end = SpriteEmitter.shifted(end, by: offset)
            return result
        }
    }
    private struct Range {
        let low: Vector
        let high: Vector
        let exponent: Double

        init(_ value: Vector) { low = value; high = value; exponent = 1 }
        init(low: Vector, high: Vector, exponent: Double) {
            self.low = low
            self.high = high
            self.exponent = exponent
        }

        // A single component describes a planar turn, even when a scalar
        // was bound to a user property. Keep explicit X and Y rotations.
        static func angle(_ object: Object, _ key: String, bindings: Bindings, fallback: Vector = .zero) throws -> Vector {
            let value = try bindings.vector(object, key, fallback)
            guard value.x == value.z, value.y == value.z, value.z != 0,
                  let raw = try bindings.resolved(object[key]) else { return value }
            let scalar: Bool
            if let parts = raw as? [Any] { scalar = parts.count == 1 }
            else if let string = raw as? String {
                scalar = string.split(whereSeparator: { $0.isWhitespace || $0 == "," }).count == 1
            } else { scalar = true }
            return scalar ? Vector(0, 0, value.z, 0) : value
        }

        var tilts: Bool { low.x != 0 || low.y != 0 || high.x != 0 || high.y != 0 }

        init(_ object: Object, bindings: Bindings, prefix: String = "", fallback: Vector = .zero,
             angular: Bool = false) throws {
            low = try angular ? Self.angle(object, prefix + "min", bindings: bindings, fallback: fallback)
                              : bindings.vector(object, prefix + "min", fallback)
            high = try angular ? Self.angle(object, prefix + "max", bindings: bindings, fallback: low)
                               : bindings.vector(object, prefix + "max", low)
            let power = try bindings.scalar(object, "exponent", 1)
            guard (0...1000).contains(power) else { throw SceneDrawingError.invalid("particle exponent") }
            // Some legacy rotation records use zero for an unbiased range.
            exponent = power == 0 ? 1 : power
        }

        // Color endpoints describe one gradient. Independent channel draws
        // would introduce new hues even between two shades of gray.
        func sampleColor(_ random: inout ParticleRandom) -> Vector {
            let draw = random.next()
            return low + (high - low) * (exponent == 1 ? draw : pow(draw, exponent))
        }

        // Preserve the three-draw stream of a vector initializer without
        // computing unused powers for scalar properties.
        func scalar(_ random: inout ParticleRandom, lane: Int = 0) -> Double {
            let first = random.next()
            _ = random.next()
            let last = random.next()
            let draw = lane == 0 ? first : last
            return low[lane] + (high[lane] - low[lane]) * (exponent == 1 ? draw : pow(draw, exponent))
        }

        func sample(_ random: inout ParticleRandom) -> Vector {
            var t = Vector(random.next(), random.next(), random.next(), 0)
            if exponent != 1 {
                for index in 0..<3 { t[index] = pow(t[index], exponent) }
            }
            return low + (high - low) * t
        }
    }

    let capacity: Int
    private let identity = ParticleBursts.Identity()
    private let sphere: Bool
    private let usesPerspective: Bool
    private let birthPeriod: Int?
    private let poolCycle: Double?
    private let schedule: ParticleSchedule?
    private let liveCount: ParticleCountHistory?
    private let renewSlots: Bool
    private let birthWindow: Int
    private let maximumLifetime: Double
    private let sign: Vector
    private let cone: Double
    private let offset: Vector
    private let anchor: ParticleAnchor?
    private let directions: Vector
    private let axisCount: Int
    private let volumeSphere: Bool
    private let exported: Bool
    private let distance: Range
    private let radialSpeed: Range
    private let clockScale: Double
    private let playback: Track?
    private let warmup: Double
    private let rate: Double
    private let delay: Double
    private let duration: Double
    private let burst: Int
    private let seed: UInt64
    private let speedMultiplier: Double
    private let lifetimeMultiplier: Double
    private var fixedSwatch: Vector?
    private var pickerGradient: Range?
    private var tintAtSpawn = false
    private let editorAngles: Bool
    private var lifetime = Range(Vector(repeating: 1))
    private var size = Range(Vector(repeating: 8))
    private var velocity = Range(.zero)
    private var rotation = Range(.zero)
    private var spin = Range(.zero)
    private var opacity = Range(.white)
    private let birthOpacity: Track?
    private var color = Range(.white)
    private var gravity: Vector?
    private let worldGravity: Bool
    var hasMovement: Bool { gravity != nil }
    private var drag = 0.0
    private var fadeIn = 0.0
    private var fadeOut = 1.0
    private var sizeChange: Change?
    private var colorChange: Change?
    private let colorBasis: Vector?
    private var alphaChange: Change?
    private var angularDrag = 0.0
    private var angularForce: Vector?
    private var oscillators = [ParticleOscillator]()
    private var gusts = [ParticleGust]()
    private let gustTravelScale: Double
    private var fields = [ParticleTurbulence]()
    private var forces = [ParticleAttraction]()
    private var forceHistory: ParticleForceHistory?
    private var remaps = [ParticleRemap]()
    private var vortices = [ParticleVortex]()
    private var sequence: ParticleSequence?
    var usesSpectrum: Bool {
        fields.contains { $0.audio != nil } || vortices.contains { $0.audio != nil }
    }

    init(_ spec: Object, emission: Object, index: Int, stream: ParticleStream, bindings: Bindings,
         overrides: Object, controls: ParticleEmission, hasPicker: Bool, exported: Bool,
         opacityTimeline: Track?) throws {
        let name = try emission.text("name").lowercased()
        switch name {
        case "boxrandom", "box": sphere = false
        case "sphererandom", "sphere": sphere = true
        default: throw SceneDrawingError.unsupported("particle emitter \(name)")
        }
        let flags = Int(exactly: try bindings.scalar(spec, "flags")) ?? 0
        self.exported = exported
        worldGravity = flags & 1 != 0
        usesPerspective = flags & 4 != 0
        // Older exported presets omit emitter IDs, including presets that
        // store Z rotation as a scalar. Their units still match the scene.
        editorAngles = exported || emission.present("id") != nil
        guard let anchorID = try Int(exactly: bindings.scalar(emission, "controlpoint")) else {
            throw SceneDrawingError.invalid("emitter control point")
        }
        anchor = try anchorID == 0 ? nil : ParticleAnchor(id: anchorID, points: spec.particleControlPoints(),
                                                         bindings: bindings)
        offset = try bindings.vector(emission, emission["offset"] == nil ? "origin" : "offset")
        // Exported sphere emitters default to a disk, including when
        // perspective is enabled. Depth requires an explicit Z weight.
        let exportedSphere = exported && name == "sphererandom"
        directions = try bindings.vector(emission, "directions", exportedSphere ? Vector(1, 1, 0, 0) : .white)
        axisCount = [directions.x, directions.y, directions.z].count(where: { $0 != 0 })
        // Legacy projects may use arbitrary signed magnitudes. Only
        // direction matters; they must never scale the spawn radius.
        let rawSign = try bindings.vector(emission, "sign")
        func direction(_ x: Double) -> Double { x == 0 ? 0 : (x > 0 ? 1 : -1) }
        sign = Vector(direction(rawSign.x), direction(rawSign.y), direction(rawSign.z), 0)
        cone = try bindings.scalar(emission, "cone")
        guard (0...1).contains(cone) else {
            throw SceneDrawingError.invalid("particle cone or sign")
        }
        // The editor omits both distance fields for its default box.
        // Identified emitters can omit directions too. Keep anonymous
        // point emitters and explicitly zero-sized boxes at the origin.
        let exportedBox = !sphere && (emission.present("id") != nil || emission.present("directions") != nil)
        let implicitBox = exportedBox && emission.present("distancemin") == nil && emission.present("distancemax") == nil
        let span = try Range(emission, bindings: bindings, prefix: "distance",
                             fallback: implicitBox ? Vector(256, 256, 0, 0) : .zero)
        // Box emitters with just a maximum describe half-extents around
        // their origin. Explicit minima preserve asymmetric ranges.
        distance = !sphere && emission.present("distancemin") == nil
            ? Range(low: -span.high, high: span.high, exponent: span.exponent) : span
        volumeSphere = exportedSphere && cone == 0 && span.exponent == 1 && span.low.x >= 0 && span.high.x >= span.low.x
        radialSpeed = try Range(emission, bindings: bindings, prefix: "speed")
        seed = stream.seed(emitter: index)
        speedMultiplier = controls.speed
        let count = controls.count
        schedule = controls.schedule
        liveCount = controls.liveCount.map(ParticleCountHistory.init)
        lifetimeMultiplier = try bindings.scalar(overrides, "lifetime", 1)
        playback = controls.playback
        clockScale = controls.clockScale
        rate = try bindings.scalar(emission, "rate", 10) * count
        // A continuous emitter can stop adding visible puffs while the old
        // ones finish their own fades. A single burst still fades as a unit.
        // Only a fixed playback rate has an invertible particle clock.
        birthOpacity = rate > 0 && playback == nil ? opacityTimeline : nil
        warmup = try max(0, bindings.scalar(spec, "starttime"))
        let emissionDelay = try bindings.scalar(emission, "delay")
        duration = try bindings.scalar(emission, "duration")
        // Count scales continuous births only. An explicit burst is independent.
        let requestedBurst = try bindings.scalar(emission, "instantaneous")
        // These are requested attempts. Only live slots will be simulated.
        guard rate >= 0, requestedBurst >= 0, duration >= 0, count >= 0,
              (0...100).contains(lifetimeMultiplier),
              abs(speedMultiplier) <= 100 else { throw SceneDrawingError.budget("particle emission") }
        burst = Int(requestedBurst)
        for item in try spec.objects("initializer", limit: 24) {
            if try bindings.scalar(item, "enabled", 1) == 0 { continue }
            let name = try item.text("name").lowercased()
            switch name {
            case "lifetimerandom": lifetime = try Range(item, bindings: bindings, fallback: .white)
            case "sizerandom": size = try Range(item, bindings: bindings, fallback: .white)
            case "alpharandom":
                // An exported initializer supplies each endpoint independently.
                // With no initializer at all the particle stays opaque.
                var bounds = item
                if exported, item.present("max") == nil { bounds["max"] = 1 }
                opacity = try Range(bounds, bindings: bindings, fallback: exported ? .zero : .white)
            case "colorrandom":
                let bounds = try Range(item, bindings: bindings, fallback: .white)
                let low = Self.pickerRGB(bounds.low), high = Self.pickerRGB(bounds.high)
                // A desktop color override moves the spawn swatch to the
                // picker and tints the sprite a second time, even without an
                // alpha override. Keep the gradient's variation around that
                // swatch rather than multiplying by the old hue.
                pickerGradient = nil
                tintAtSpawn = hasPicker && low != high && (exported || overrides.present("alpha") != nil)
                if tintAtSpawn, exported {
                    fixedSwatch = nil
                    pickerGradient = Range(low: low, high: high, exponent: bounds.exponent)
                    // Cache the interpolation weight so changing the picker
                    // also recolors an already recorded ballistic burst.
                    color = Range(low: .zero, high: .white, exponent: bounds.exponent)
                } else if tintAtSpawn, (overrides["alpha"] as? Object)?.present("animation") != nil {
                    fixedSwatch = nil
                    color = Range(.white)
                } else if hasPicker && low == high {
                    fixedSwatch = low
                    color = Range(.white)
                } else {
                    fixedSwatch = nil
                    color = Range(low: low, high: high, exponent: bounds.exponent)
                }
            case "velocityrandom", "angularvelocityrandom":
                let prefix = item["speedmin"] != nil || item["speedmax"] != nil ? "speed" : ""
                let values = try Range(item, bindings: bindings, prefix: prefix, angular: name == "angularvelocityrandom")
                if name == "velocityrandom" { velocity = values } else { spin = values }
            case "turbulentvelocityrandom":
                gusts.append(try ParticleGust(item, bindings: bindings))
            case "mapsequencebetweencontrolpoints", "mapsequencearoundcontrolpoint":
                guard sequence == nil else { throw SceneDrawingError.unsupported("multiple particle sequences") }
                sequence = try ParticleSequence(item, circle: name == "mapsequencearoundcontrolpoint",
                                                system: spec, bindings: bindings)
            case "rotationrandom":
                // Sprite-sheet playback chooses a frame independently of
                // the initializer's default 360° Z rotation.
                var bounds = item
                if editorAngles, item.present("min") == nil, item.present("max") == nil {
                    bounds["max"] = 2 * Double.pi
                }
                rotation = try Range(bounds, bindings: bindings, angular: true)
            default: throw SceneDrawingError.unsupported("particle initializer \(name)")
            }
        }
        for item in try spec.objects("operator", limit: 24) {
            if try bindings.scalar(item, "enabled", 1) == 0 { continue }
            let name = try item.text("name").lowercased()
            if let target = ParticleOscillator.Target(rawValue: name) {
                oscillators.append(try ParticleOscillator(target, item: item, bindings: bindings))
                continue
            }
            switch name {
            case "movement":
                guard gravity == nil else { continue }
                // On desktop, instance speed scales the displacement from
                // gravity just as it scales the initial launch velocity.
                gravity = try bindings.vector(item, "gravity") * (exported ? speedMultiplier : 1)
                drag = try bindings.scalar(item, "drag")
            case "remapvalue":
                remaps.append(try ParticleRemap(item, bindings: bindings))
            case "turbulence":
                fields.append(try ParticleTurbulence(item, bindings: bindings))
            case "vortex":
                vortices.append(try ParticleVortex(item, system: spec, bindings: bindings))
            case "controlpointattract":
                guard forces.count < 8 else { throw SceneDrawingError.budget("particle forces") }
                let force = try ParticleAttraction(item, system: spec, bindings: bindings)
                if force.followsPointer, forceHistory == nil { forceHistory = ParticleForceHistory() }
                forces.append(force)
            case "alphafade":
                fadeIn = try bindings.scalar(item, "fadeintime", 0.5).clamped(to: 0...1)
                fadeOut = try bindings.scalar(item, "fadeouttime", 0.5).clamped(to: 0...1)
            case "sizechange": sizeChange = try Change(item, bindings: bindings, exported: exported)
            case "colorchange": colorChange = try Change(item, bindings: bindings, exported: exported)
            case "alphachange": alphaChange = try Change(item, bindings: bindings, exported: exported)
            case "angularmovement":
                angularDrag = try bindings.scalar(item, "drag")
                angularForce = try Range.angle(item, "force", bindings: bindings)
            default: throw SceneDrawingError.unsupported("particle operator \(name)")
            }
        }
        colorBasis = exported && hasPicker && !tintAtSpawn ? fixedSwatch ?? colorChange?.start : nil
        // Exported launch speeds are in scene units per second, including
        // scalar gusts. Retain the lifetime conversion for loose emitters.
        if !exported, velocity.low == .zero, velocity.high == .zero, radialSpeed.low == .zero,
           radialSpeed.high == .zero, sequence == nil {
            gustTravelScale = 1.8 / max(0.5, (lifetime.low.x + lifetime.high.x) * 0.5)
        } else {
            gustTravelScale = 1
        }
        let maxAge = max(lifetime.low.x, lifetime.high.x) * lifetimeMultiplier
        maximumLifetime = maxAge
        // Desktop continuous emitters run the authored pre-roll before the
        // playback rate takes effect. Scaling both clocks can erase a whole
        // generation of slow particles, including a beam already fading in.
        let scaledWarmup = playback == nil ? warmup * clockScale : 0
        let missingGeneration = warmup >= min(lifetime.low.x, lifetime.high.x) * lifetimeMultiplier
            && scaledWarmup * rate < 1 && warmup * rate >= 1
        let prepopulate = playback == nil && schedule == nil && liveCount == nil && birthOpacity == nil
            && burst == 0 && duration == 0 && emissionDelay == 0 && clockScale > 0
            && (exported || missingGeneration)
        delay = emissionDelay - (prepopulate ? warmup : scaledWarmup)
        if !remaps.isEmpty && gravity == nil { throw SceneDrawingError.unsupported("remap without movement") }
        let maxCount = try bindings.scalar(spec, "maxcount", 1000)
        guard maxAge > 0, maxAge <= 600, let limit = Int(exactly: maxCount), limit > 0 else {
            throw SceneDrawingError.invalid("particle lifetime or count")
        }
        // Negative drag is exponential gain. Bound its exponent before any
        // samples are evaluated, including after a very long seek.
        for value in [drag, angularDrag] {
            guard abs(value) <= 100, value * maxAge >= -20 else {
                throw SceneDrawingError.budget("particle drag")
            }
        }
        guard let attempts = Int(exactly: ceil(rate * (schedule?.peak ?? 1) * maxAge)),
              attempts <= Int.max - burst else { throw SceneDrawingError.budget("particle capacity") }
        // A script can exceed the saved count. Reserve the bounded pool
        // and charge only actual candidates against the simulation budget.
        let uniform = schedule == nil && liveCount == nil
        if liveCount != nil, limit > 65_536 { throw SceneDrawingError.budget("particle capacity") }
        capacity = liveCount != nil && rate > 0 ? limit : min(limit, attempts + burst)
        let fixed = uniform && lifetime.low.x == lifetime.high.x
        // A full pool pauses the emitter. Each group of N continuous
        // births repeats once the first sprite expires and the next
        // interval elapses. Seek directly without replaying past frames.
        poolCycle = fixed && burst == 0 && rate > 0 && attempts >= limit
            ? maxAge + 1 / rate : nil
        birthPeriod = fixed && poolCycle == nil ? attempts : nil
        renewSlots = uniform && !fixed && burst == 0 &&
            min(lifetime.low.x, lifetime.high.x) * lifetimeMultiplier * rate >= Double(limit)
        // A random lifetime can outlast a complete pool of birth attempts.
        // Allow one extra pool of candidates when shorter-lived neighbours
        // can free slots. The frame budget still charges every candidate.
        let variable = uniform && !fixed && !renewSlots && burst == 0
        birthWindow = variable && attempts - capacity <= capacity && attempts <= 65_536
            ? attempts : capacity
    }

    private func placement(center: CGAffineTransform, tangent: CGPoint, mid: SIMD2<Double>,
                           scale: Double, angle: Vector, trail: SpriteTrail?) -> CGAffineTransform? {
        var stretch = 1.0
        // Editor sprites rotate clockwise in radians. Velocity controls
        // the orientation of a trail. Loose degree-based emitters retain
        // their original local rotation convention.
        let radians = editorAngles ? (trail == nil ? -angle.z : 0) : angle.z * .pi / 180
        var cosine = radians == 0 ? 1 : cos(radians)
        var sine = radians == 0 ? 0 : sin(radians)
        if let trail {
            let speed = hypot(tangent.x, tangent.y)
            stretch = trail.stretch(at: speed)
            if speed > 1e-6 {
                // The normalized velocity is the trail's local Y axis.
                // Combine it with the random spin without atan2.
                let x = tangent.x / speed, y = tangent.y / speed
                (cosine, sine) = (cosine * y + sine * x, sine * y - cosine * x)
            }
        }
        guard stretch > 0 else { return nil }
        var basis = center
        if editorAngles, trail == nil, angle.x != 0 || angle.y != 0 {
            // Tilt the spun quad around X and then Y before applying
            // the layer transform. The two projected axes can shear.
            basis.a = center.a * cos(angle.y)
            basis.b = center.b * cos(angle.y)
            let shear = sin(angle.x) * sin(angle.y)
            basis.c = center.a * shear + center.c * cos(angle.x)
            basis.d = center.b * shear + center.d * cos(angle.x)
        }
        let a = (basis.a * cosine + basis.c * sine) * scale
        let b = (basis.b * cosine + basis.d * sine) * scale
        let c = (basis.c * cosine - basis.a * sine) * scale * stretch
        let d = (basis.d * cosine - basis.b * sine) * scale * stretch
        return CGAffineTransform(a: a, b: b, c: c, d: d,
            tx: center.tx - (a * mid.x + c * mid.y),
            ty: center.ty - (b * mid.x + d * mid.y))
    }

    /// The initial frame samples the same birth-local random stream as any
    /// other emitter. Later frames of this instantaneous ballistic burst can
    /// skip the scheduler and random draws, even after seeking backwards.
    private func drawBurst(_ launches: [ParticleBursts.Launch], elapsed: Double, travel: ParticleTravel,
                           acceleration: Vector, transform: CGAffineTransform, spriteScale: Double,
                           sizeMultiplier: Double, opacityMultiplier: Double, colorMultiplier: Vector, colorOffset: Vector,
                           colorChange: Change?, trail: SpriteTrail?, source: SpriteBatch.Source, batch: SpriteBatch) throws -> Bool {
        let force = SIMD2(acceleration.x, acceleration.y)
        let displacement = force * travel.acceleration
        let velocity = force * travel.velocity
        let turn = angularForce.map { _ in ParticleTravel(age: elapsed, drag: angularDrag) }
        var drawn = false
        for item in launches where elapsed < item.lifetime {
            let progress = elapsed / item.lifetime
            let diameter = item.size * sizeMultiplier * (sizeChange?.at(progress).x ?? 1)
            guard diameter > 0 else { continue }
            let point = item.position + (item.velocity * travel.velocity + displacement)
            guard diameter <= 65_536, abs(point.x) < 16_777_216, abs(point.y) < 16_777_216 else {
                throw SceneDrawingError.budget("particle geometry")
            }
            var alpha = item.opacity * opacityMultiplier * (alphaChange?.at(progress).x ?? 1)
            alpha *= fade(at: progress)
            guard alpha > 0 else { continue }
            var angle = Vector(0, 0, item.rotation, 0)
            if let turn, let angularForce {
                angle.z += item.spin * turn.velocity + angularForce.z * turn.acceleration
            }
            let center = CGAffineTransform(a: transform.a, b: transform.b, c: transform.c, d: transform.d,
                tx: transform.tx + (transform.a * point.x + transform.c * point.y),
                ty: transform.ty + (transform.b * point.x + transform.d * point.y))
            let current = item.velocity * travel.damping + velocity
            let tangent = CGPoint(x: current.x, y: current.y)
            let scale = diameter * spriteScale / source.size.x
            guard let matrix = placement(center: center, tangent: tangent, mid: source.center,
                                         scale: scale, angle: angle, trail: trail) else { continue }
            let tint = (item.color * colorMultiplier + colorOffset) * (colorChange?.at(progress) ?? .white)
            if try batch.append(source, matrix, tint, alpha) { drawn = true }
        }
        return drawn
    }

    private func fade(at progress: Double) -> Double {
        if fadeIn > 0, progress <= fadeIn {
            let rising = progress / fadeIn
            if exported, progress > fadeOut {
                // Desktop combines active fade lanes with a bitwise OR.
                // In the overlap this can brighten a particle above its
                // initial alpha, e.g. 0.25 and 0.875 yield 1.75.
                let falling = Float((1 - progress) / (1 - fadeOut))
                return Double(Float(bitPattern: Float(rising).bitPattern | falling.bitPattern))
            }
            return rising
        }
        if progress > fadeOut { return (1 - progress) / (1 - fadeOut) }
        return 1
    }

    /// The movement equation integrates constant acceleration with optional linear drag.
    func draw(_ source: CIImage, time: Double, transform: CGAffineTransform,
              spriteScale: Double, blend: Blend, canvas: inout CIImage, trail: SpriteTrail?,
              rope: ParticleRope?, pointer: Vector?, points: [Int: Vector],
              instance: UInt64, appearance: ParticleAppearance, events: inout ParticleEvents,
              spectrum: [Float], wind: Vector, camera: CGAffineTransform?,
              budget: ParticleFrameBudget, batch: SpriteBatch?, sink: ParticleSink?, world: WorldParticleProjection?,
              perspective: ParticlePerspective?,
              mote: MoteProgram? = nil, moteDepth: SIMD2<Double> = SIMD2(0, 1),
              moteSink: MoteSink? = nil, sheet: SpriteSequence.Draw? = nil,
              birthGate: ((Double) -> Bool)? = nil) throws -> Bool {
        guard clockScale > 0 else { return false }
        let elapsed: Double
        if let playback {
            guard let clock = playback.particleClock, clock.initialRate > 0 || clock.position > 0 else { return false }
            elapsed = clock.position + warmup * clock.initialRate - delay
        } else {
            elapsed = time * clockScale - delay
        }
        guard elapsed.isFinite, elapsed <= 1e12 else { throw SceneDrawingError.invalid("particle clock") }
        // A child template can be drawn for several different parents in
        // one frame. Only keep a path on emitters with their own clock.
        let history = instance == 0 ? forceHistory : nil
        try history?.begin(pointer, at: elapsed, lifetime: maximumLifetime, bounds: canvas.extent)
        // Historical rope samples, remapped velocities and moving spawn points
        // still evaluate their authored trajectories from the birth state.
        let flight = rope == nil && remaps.isEmpty && anchor == nil && sequence == nil && pointer != nil
            ? history : nil
        if let cursor = rope?.cursor,
           try !cursor.record(pointer, at: elapsed, lifetime: maximumLifetime, bounds: canvas.extent) {
            return false
        }
        guard elapsed >= 0, capacity > 0 else { return false }
        let newest = duration == 0 ? elapsed : min(elapsed, duration)
        if elapsed - newest >= maximumLifetime && !events.needsHistory { return false }
        var baseline = 0.0
        var due = newest * rate
        if let liveCount {
            due = try liveCount.advance(to: newest, sceneTime: time) * rate
        } else if let poolCycle {
            let groups = floor(newest / poolCycle)
            let within = max(0, newest - groups * poolCycle)
            due = groups * Double(capacity) + min(Double(capacity), within * rate)
        } else if let schedule {
            guard clockScale >= 1e-8 else { throw SceneDrawingError.invalid("particle animation clock") }
            baseline = schedule.integral(at: delay / clockScale)
            due = max(0, schedule.integral(at: (newest + delay) / clockScale) - baseline) * clockScale * rate
        }
        // The first continuous birth is due after one complete interval.
        guard let attempts = Int(exactly: floor(due)), attempts <= 9_007_199_254_740_991 else {
            throw SceneDrawingError.budget("particle clock precision")
        }
        let window = events.enabled ? capacity : birthWindow
        let births = ParticleBirths(attempts: attempts, burst: burst, capacity: window, period: birthPeriod)
        let output = canvas.extent
        let extent = source.extent
        let ropeSink = rope == nil ? nil : batch?.append ?? sink
        let opacityMultiplier = appearance.opacity
        var sizeMultiplier = appearance.size
        guard sizeMultiplier.isFinite, sizeMultiplier <= 1000 else { throw SceneDrawingError.budget("particle size") }
        if !events.enabled && (sizeMultiplier <= 0 || (birthOpacity == nil && opacityMultiplier <= 0)) { return false }
        // Desktop applies instance size to both the initial diameter and
        // the size-change range, even before the ramp begins.
        if exported, sizeChange != nil, sizeMultiplier > 0 { sizeMultiplier *= appearance.size }
        var colorMultiplier = appearance.tint
        var colorOffset = Vector.zero
        if let pickerGradient {
            // The picker replaces the RGB midpoint. Shift both endpoints
            // by the corresponding HSV difference before interpolation,
            // then apply the ordinary instance tint once more.
            let midpoint = (pickerGradient.low + pickerGradient.high) * 0.5
            let shift = appearance.tint.rgbToHSV() - midpoint.rgbToHSV()
            let low = Self.shifted(pickerGradient.low, by: shift)
            let high = Self.shifted(pickerGradient.high, by: shift)
            colorOffset = low * colorMultiplier * appearance.brightness
            colorMultiplier *= high - low
        } else if tintAtSpawn { colorMultiplier *= colorMultiplier }
        if let fixedSwatch {
            // Preserve the authored 8-bit swatch while the picker matches it.
            let differs = (0..<3).contains { abs(fixedSwatch[$0] - colorMultiplier[$0]) > 1.0 / 255 }
            colorMultiplier = differs ? colorMultiplier * colorMultiplier : fixedSwatch
        }
        colorMultiplier *= appearance.brightness
        let colorChange = colorBasis.flatMap { self.colorChange?.recolored(from: $0, to: appearance.tint) }
            ?? self.colorChange
        // Cursor ropes reconstruct the position at birth using their private history.
        let origin = rope?.cursor == nil ? offset + (anchor?.position(pointer, points) ?? .zero) : offset
        var drawn = false
        var knots = [ParticleRope.Knot]()
        let vortexGain = vortices.map { $0.audio?.gain(spectrum) ?? 1 }
        let fieldGain = fields.map { $0.audio?.gain(spectrum) ?? 1 }
        func birthTime(_ birth: Int) -> Double {
            guard birth >= burst else { return 0 }
            if let poolCycle {
                return Double(birth / capacity) * poolCycle + Double(birth % capacity + 1) / rate
            }
            let start = Double(birth - burst + 1) / rate
            if let liveCount { return liveCount.time(at: start) }
            guard let schedule else { return start }
            return schedule.time(at: baseline + start / clockScale) * clockScale - delay
        }
        var first = births.active.lowerBound
        if events.needsHistory {
            first = max(0, first - capacity)
        } else if !renewSlots && elapsed >= maximumLifetime {
            // An expired burst, or a long quiet stretch on a count track,
            // must not reserve simulation work for permanently dead slots.
            var end = births.active.upperBound
            while first < end {
                let mid = (first + end) / 2
                if birthTime(births[mid]) <= elapsed - maximumLifetime {
                    first = mid + 1
                } else {
                    end = mid
                }
            }
        }
        let ranks = first..<births.active.upperBound
        let remapWork = remaps.reduce(0) { $0 + $1.octaves * 48 }
        let movement = 1 + 16 * forces.count + fields.count + vortices.count + oscillators.count + remapWork
        let effort = 1 + (rope?.steps ?? 1) * movement
        try budget.simulate(ranks.count, work: effort)
        // World-space systems launch along the layer axes, but their
        // gravity is measured in scene units. Convert it once per emitter
        // so ordinary particles, bursts and trail samples share one path.
        let gravity = self.gravity.map { force in
            guard worldGravity, let camera, force.x != 0 || force.y != 0 else { return force }
            let vector = CGSize(width: force.x, height: force.y).applying(camera).applying(transform.inverted())
            return Vector(vector.width, vector.height, force.z, force.w)
        }
        // All live particles in an instantaneous burst have the same
        // age. Integrate drag once when the trajectory is ballistic.
        let ballistic = gravity != nil && forces.isEmpty && remaps.isEmpty && vortices.isEmpty
            && fields.isEmpty && oscillators.isEmpty && rope == nil
        let burstTravel = ballistic && burst > 0 && elapsed < maximumLifetime
            ? ParticleTravel(age: elapsed, drag: drag) : nil
        // A ballistic child may emit thousands of particles on a single
        // event. Reuse only their launch conditions. Always recompute age,
        // wind, transforms, appearance, visibility and budget charges.
        let lens = usesPerspective && world == nil && rope == nil ? perspective : nil
        // Cached launches store only Z spin. Keep their fixed memory limit.
        let tilted = rotation.tilts || spin.tilts || (angularForce?.x ?? 0) != 0 || (angularForce?.y ?? 0) != 0
        let cache = !tilted && birthGate == nil && burstTravel != nil && anchor == nil && rate == 0 &&
            !events.enabled && world == nil && lens == nil && mote == nil && sheet == nil && sequence == nil && gusts.isEmpty && first == 0 && ParticleBursts.sizes.contains(ranks.count)
            ? batch?.bursts : nil
        func renderBurst(_ items: [ParticleBursts.Launch]) throws -> Bool {
            guard let batch, let burstTravel, let gravity else { throw SceneDrawingError.invalid("particle burst") }
            let page = try SpriteBatch.Source(source, extent: extent, blend: blend)
            return try drawBurst(items, elapsed: elapsed, travel: burstTravel, acceleration: gravity + wind,
                                 transform: transform, spriteScale: spriteScale, sizeMultiplier: sizeMultiplier,
                                 opacityMultiplier: opacityMultiplier, colorMultiplier: colorMultiplier,
                                 colorOffset: colorOffset, colorChange: colorChange, trail: trail, source: page, batch: batch)
        }
        if let prior = cache?.samples(for: identity, instance: instance) { return try renderBurst(prior) }
        let record = cache != nil && elapsed < min(lifetime.low.x, lifetime.high.x) * lifetimeMultiplier
        var launches = [ParticleBursts.Launch]()
        if record { launches.reserveCapacity(ranks.count) }
        var remaining = capacity
        for rank in ranks {
            // Stable in-pool ordering avoids a blend-order change on every
            // rejected emission attempt while a saturated emitter is full.
            let slot = rank < births.active.lowerBound ? rank - first : rank - births.active.lowerBound
            let birth = renewSlots ? slot : births[rank]
            var start = birthTime(birth)
            var key = ((UInt64(birth) &+ seed) &* 0x9E3779B97F4A7C15) ^ instance
            var random = ParticleRandom(state: key)
            let lifetime = lifetime.scalar(&random) * lifetimeMultiplier
            if renewSlots {
                // Every slot fills before the shortest lifetime can end.
                // Keep its sampled lifetime stable and seek directly to the
                // current renewal instead of replacing live sprites each tick.
                let period = ceil(lifetime * rate) / rate
                var cycle = max(0, floor((newest - start) / period))
                if rank < births.active.lowerBound {
                    guard cycle >= 1 else { continue }
                    cycle -= 1
                }
                start += cycle * period
                let salt = UInt64(cycle) &* 0xA24BAED4963EE407
                key ^= salt
                random.state ^= salt
            }
            let elapsedAge = elapsed - start
            if let birthGate, !birthGate(time - elapsedAge / clockScale) { continue }
            var motion = ParticleRandom(state: key ^ 0xD1B54A32D192ED03)
            let alive = elapsedAge < lifetime && births.active.contains(rank)
            guard elapsedAge >= 0, lifetime > 0, alive || events.needsHistory else { continue }
            // In an overlapping window give the older live occupants priority.
            if window > capacity {
                guard remaining > 0 else { break }
                remaining -= 1
            }
            let age = min(elapsedAge, lifetime)
            let progress = age / lifetime
            var position: Vector
            let spawn: Vector
            var speed = Vector.zero
            position = distance.sample(&random)
            let heading: Vector
            if sphere {
                if volumeSphere, distance.high.x > distance.low.x {
                    // Desktop emitters project a uniform unit ball onto
                    // the enabled axes, then scale that radius between the
                    // authored bounds. Invert the projected radius CDFs
                    // without changing any later random samples.
                    let width = distance.high.x - distance.low.x
                    let t = ((position.x - distance.low.x) / width).clamped(to: 0...1)
                    let radius: Double
                    switch axisCount {
                    case 1: radius = 2 * sin(asin(t) / 3)
                    case 2: radius = sqrt(1 - pow(1 - t, 2.0 / 3))
                    default: radius = cbrt(t)
                    }
                    position.x = distance.low.x + width * radius
                }
                // The cone narrows around positive X. Preserve the sampled
                // heading even at zero radius so a point emitter can spray.
                let draw = random.next()
                var direction: Vector
                if axisCount == 1 {
                    // A line has only two headings. Projecting a disk onto
                    // it shrinks the sampled radius, even below distancemin.
                    let side = draw < 0.5 ? -1.0 : 1.0
                    direction = Vector(side, side, side, 0)
                } else {
                    let angle = cone == 0 ? 2 * .pi * draw : .pi * (2 * draw - 1) * (1 - cone)
                    direction = Vector(cos(angle), sin(angle), 0, 0)
                }
                if axisCount > 1, (volumeSphere || world != nil || lens != nil || mote != nil) && directions.z != 0 {
                    // A full sphere has uniform polar height. A two-axis
                    // emitter stays on its authored disk.
                    if directions.x != 0 && directions.y != 0 {
                        // Adding depth to a 2D layer must not reshuffle its
                        // sampled size, color and velocity initializers.
                        let height: Double
                        if lens != nil {
                            height = 2 * motion.next() - 1
                        } else if world != nil || mote != nil {
                            height = 2 * random.next() - 1
                        } else {
                            // A flat camera still sees the XY projection
                            // of an explicitly three-dimensional launch.
                            var polar = ParticleRandom(state: key ^ 0x9E3779B97F4A7C15)
                            height = 2 * polar.next() - 1
                        }
                        let ring = sqrt(max(0, 1 - height * height))
                        direction = Vector(direction.x * ring, direction.y * ring, height, 0)
                        let inner = distance.low.x, outer = distance.high.x
                        if !volumeSphere, outer > inner, inner >= 0 {
                            let t = (position.x - inner) / (outer - inner)
                            position.x = cbrt(inner * inner * inner * (1 - t) + outer * outer * outer * t)
                        }
                    } else {
                        direction.z = directions.x == 0 ? direction.x : direction.y
                    }
                }
                direction *= directions
                if sign.x != 0 { direction.x = abs(direction.x) * sign.x }
                if sign.y != 0 { direction.y = abs(direction.y) * sign.y }
                if sign.z != 0 { direction.z = abs(direction.z) * sign.z }
                heading = direction
                position = direction * position.x
            } else {
                position *= directions
                if sign.x != 0 { position.x = abs(position.x) * sign.x }
                if sign.y != 0 { position.y = abs(position.y) * sign.y }
                if world != nil || lens != nil, sign.z != 0 { position.z = abs(position.z) * sign.z }
                heading = position
            }
            let sequenceSpeed = sequence?.apply(birth: birth, pointer: pointer, points: points,
                                                position: &position, random: &motion) ?? .zero
            if let cursor = rope?.cursor {
                guard let anchor = cursor.position(at: start) else { continue }
                position += anchor
            }
            spawn = position + origin
            if gravity != nil {
                let planar = hypot(heading.x, heading.y)
                let unit = heading / max(0.0001, world == nil && lens == nil ? planar : hypot(planar, heading.z))
                speed = velocity.sample(&random) + unit * radialSpeed.scalar(&random) + sequenceSpeed
                for gust in gusts {
                    speed += gust.sample(birth: start, random: &motion, travelScale: rope == nil ? gustTravelScale : 1)
                }
                speed *= speedMultiplier
            }
            if record {
                launches.append(.init(position: SIMD2(spawn.x, spawn.y), velocity: SIMD2(speed.x, speed.y),
                                      lifetime: lifetime, size: size.scalar(&random),
                                      rotation: rotation.scalar(&random, lane: 2), spin: spin.scalar(&random, lane: 2),
                                      opacity: opacity.scalar(&random), color: color.sampleColor(&random)))
                continue
            }
            func state(at age: Double) -> (point: Vector, speed: Vector, modulation: ParticleModulation) {
                var rng = motion
                var point = spawn
                var current = speed
                var moving = false
                if let gravity {
                    let prior = flight?.motion(for: birth, birth: start)
                    let previousAge = prior?.age ?? 0
                    let interval = max(0, age - previousAge)
                    if let prior {
                        point = prior.point
                        current = prior.velocity
                    }
                    // Integrate only the new interval on a continuous path.
                    // Keep the same upper bound on force evaluations per birth.
                    let steps: Int
                    if prior != nil {
                        steps = min(16, max(1, Int(ceil(interval * 120))))
                    } else {
                        steps = forces.isEmpty && remaps.isEmpty ? 1 : 16
                    }
                    let travel = ParticleTravel(age: interval / Double(steps), drag: drag)
                    for step in 0..<steps {
                        for (i, remap) in remaps.enumerated() {
                            let phase = (Double(step) + 0.5) / Double(steps) * age / lifetime
                            remap.apply(to: &current, progress: phase, seed: key &+ UInt64(i))
                        }
                        var acceleration = gravity + wind
                        // Integrate each interval against the pointer at that
                        // time. A first frame or seek has only one observation.
                        let sampleTime = start + previousAge + interval * ((Double(step) + 0.5) / Double(steps))
                        let cursor = history?.path.position(at: sampleTime) ?? history?.path.earliestPosition ?? pointer
                        for force in forces {
                            acceleration += force.acceleration(at: point, pointer: cursor, points: points)
                        }
                        point += current * travel.velocity + acceleration * travel.acceleration
                        current = current * travel.damping + acceleration * travel.velocity
                    }
                    if alive {
                        flight?.remember(.init(birth: start, age: age, point: point, velocity: current), for: birth)
                    }
                    for (index, vortex) in vortices.enumerated() {
                        vortex.apply(to: &point, velocity: &current, age: age, pointer: pointer,
                                     points: points, gain: vortexGain[index])
                    }
                    moving = hypot(current.x, current.y) > 1e-6
                    for (index, field) in fields.enumerated() {
                        let motion = field.sample(from: spawn, birth: start, age: age,
                                                  tangent: trail != nil, random: &rng)
                        let gain = speedMultiplier * fieldGain[index]
                        let delta = motion.displacement * gain
                        point += delta
                        if trail != nil { current += motion.velocity * gain }
                        moving = moving || hypot(delta.x, delta.y) > 1e-6
                    }
                }
                var modulation = ParticleModulation()
                for oscillator in oscillators {
                    oscillator.apply(to: &modulation, age: age, moving: moving, random: &rng)
                }
                return (point + modulation.offset, current, modulation)
            }
            let current: Vector
            let modulation: ParticleModulation
            if let travel = burstTravel, let gravity, birth < burst, alive {
                let acceleration = gravity + wind
                position = spawn + (speed * travel.velocity + acceleration * travel.acceleration)
                current = speed * travel.damping + acceleration * travel.velocity
                modulation = ParticleModulation()
            } else {
                (position, current, modulation) = state(at: age)
            }
            if events.enabled {
                guard events.samples.count < SpriteBatch.window else { throw SceneDrawingError.budget("particle events") }
                events.samples.append(.init(key: key, spawn: spawn, position: position,
                                            age: elapsedAge, lifetime: lifetime, alive: alive))
            }
            guard alive else { continue }
            let diameter = size.scalar(&random) * sizeMultiplier * modulation.size * (sizeChange?.at(progress).x ?? 1)
            guard diameter > 0 else { continue }
            guard diameter <= 65_536, abs(position.x) < 16_777_216, abs(position.y) < 16_777_216 else {
                throw SceneDrawingError.budget("particle geometry")
            }
            var angle = rotation.sample(&random)
            let angularVelocity = spin.sample(&random)
            if let angularForce {
                let turn = ParticleTravel(age: age, drag: angularDrag)
                angle += angularVelocity * turn.velocity + angularForce * turn.acceleration
            }
            // Recover the scene time of this birth. Prewarmed particles
            // share frame zero even on looping or mirrored timelines.
            let gain = birthOpacity?.at(max(0, time - elapsedAge / clockScale)).x ?? opacityMultiplier
            var alpha = opacity.scalar(&random) * gain * modulation.alpha * (alphaChange?.at(progress).x ?? 1)
            alpha *= fade(at: progress)
            let tint = (color.sampleColor(&random) * colorMultiplier + colorOffset) * (colorChange?.at(progress) ?? .white)
            if let rope {
                let width = diameter * spriteScale
                if let length = rope.history {
                    let span = min(length, age)
                    guard span > 0, alpha > 0 else { continue }
                    // Evaluate the path at fixed intervals relative to the
                    // live head. A new birth grows into its full time window.
                    let step = length / Double(rope.steps)
                    guard step > 0 else { continue }
                    let count = min(rope.steps, max(1, Int(ceil(span / step))))
                    var path = [Vector]()
                    path.reserveCapacity(count + 1)
                    for index in (1...count).reversed() {
                        path.append(state(at: age - min(span, Double(index) * step)).point)
                    }
                    path.append(position)
                    if try rope.drawTrail(path, firstFraction: span / step - Double(count - 1),
                                          width: width, tint: tint, alpha: alpha, image: source,
                                          transform: transform, camera: camera, blend: blend,
                                          canvas: &canvas, batch: batch, sink: sink) { drawn = true }
                } else {
                    guard knots.count < SpriteBatch.window else { throw SceneDrawingError.budget("rope knots") }
                    knots.append(.init(position: position, width: width, tint: tint, alpha: max(0, alpha)))
                }
                continue
            }
            guard alpha > 0 else { continue }
            let center: CGAffineTransform
            let tangent: CGPoint
            if let world {
                guard let visible = world.billboard(at: position, velocity: trail == nil ? nil : current,
                                                    transform: transform) else { continue }
                center = visible.placement
                tangent = visible.velocity
            } else if let lens {
                guard let visible = lens.billboard(at: position, velocity: trail == nil ? nil : current,
                                                   transform: transform, output: output) else { continue }
                center = visible.placement
                tangent = visible.velocity
                // Exported particles retain coverage as they approach
                // the eye. Projection still clips at the near plane.
                if !exported { alpha *= visible.opacity }
            } else {
                center = CGAffineTransform(a: transform.a, b: transform.b, c: transform.c, d: transform.d,
                    tx: transform.tx + (transform.a * position.x + transform.c * position.y),
                    ty: transform.ty + (transform.b * position.x + transform.d * position.y))
                tangent = CGPoint(x: current.x, y: current.y)
            }
            let scale = diameter * spriteScale / extent.width
            guard let placement = placement(center: center, tangent: tangent, mid: SIMD2(extent.midX, extent.midY),
                                             scale: scale, angle: angle, trail: trail) else { continue }
            if let batch, mote == nil, sheet == nil {
                if try batch.appendSprite(source, extent, placement, tint, alpha, blend) { drawn = true }
                continue
            }
            let bounds = extent.applying(placement)
            guard bounds.intersects(output) else { continue }
            guard bounds.width < 16_777_216, bounds.height < 16_777_216 else {
                throw SceneDrawingError.budget("particle coverage")
            }
            if let mote {
                guard let moteSink else { throw SceneDrawingError.unsupported("particle palette without Metal") }
                let sample = mote.shade(red: tint.x, z: position.z, depth: moteDepth)
                try moteSink(source, placement, sample.tint, alpha * 0.5, blend, sample.edges)
            } else if let sheet {
                try sheet.append(source, placement, tint, alpha, blend, progress: progress, seed: key)
            } else if let sink {
                try sink(source, placement, tint, alpha, blend)
            } else {
                let sprite = source.tint(tint, alpha: alpha)
                    .placed(by: placement, croppedTo: output.intersection(bounds.integral))
                canvas = blend.composite(sprite, over: canvas).cropped(to: output)
            }
            drawn = true
        }
        if record {
            let result = try renderBurst(launches)
            if launches.count == ranks.count { cache?.remember(launches, for: identity, instance: instance) }
            return result
        }
        if let rope, !knots.isEmpty {
            return try rope.draw(knots, image: source, transform: transform, blend: blend, canvas: &canvas, sink: ropeSink)
        }
        return drawn
    }
}
