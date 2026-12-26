import Foundation

/// A local particle system recipe. Paths are deliberately absent. Each edit
/// creates new renderer files, even when two layers share a starting system.
struct EditorParticleComponents: Sendable, Codable, Equatable {
    typealias Object = [String: Any]

    enum Renderer: String, Codable, CaseIterable, Sendable {
        case sprite = "Sprite", trail = "Sprite Trail", both = "Sprite and Trail"
        case rope = "Rope", ropeTrail = "Rope Trail"
    }
    enum Shape: String, Codable, CaseIterable, Sendable {
        case box = "Box", sphere = "Sphere"
    }
    enum Force: String, Codable, CaseIterable, Sendable {
        case none = "None", attraction = "Attraction", vortex = "Vortex"
    }
    enum Child: String, Codable, CaseIterable, Sendable {
        case none = "None", spawn = "On Birth", follow = "Follow", death = "On Death"
        var event: String {
            switch self {
            case .none: ""
            case .spawn: "eventspawn"
            case .follow: "eventfollow"
            case .death: "eventdeath"
            }
        }
    }
    struct Span: Sendable, Codable, Equatable {
        var low, high: Double
        init(_ low: Double, _ high: Double) { self.low = low; self.high = high }
        func within(_ bounds: ClosedRange<Double>) -> Bool {
            bounds.contains(low) && bounds.contains(high) && low <= high
        }
    }

    var texture: EditorSceneParticleTemplate
    var additive = false
    var renderer = Renderer.sprite
    var trailLength = 0.025
    var trailLimit = 6.0
    var ropeLength = 0.4
    var segments = 4
    var capacity = 768
    var warmup = 0.0
    var rate = 20.0
    var burst = 0
    var delay = 0.0
    var duration = 0.0
    var shape = Shape.box
    var offsetX = 0.0, offsetY = 0.0
    var spreadX = 300.0, spreadY = 200.0
    var radius = Span(0, 150)
    var cone = 0.0
    var radialSpeed = Span(0, 0)
    var lifetime = Span(2, 4)
    var diameter = Span(8, 24)
    var opacity = Span(0.3, 1)
    var velocityX = Span(-20, 20), velocityY = Span(-30, 30)
    var rotation = Span(0, 0), spin = Span(0, 0)
    var startColor = SIMD3<Double>(repeating: 1), otherColor = SIMD3<Double>(repeating: 1)
    var gravityX = 0.0, gravityY = 0.0
    var drag = 0.0
    var fadeIn = 0.1, fadeOut = 0.9
    var endSize = 1.0
    var endColor = SIMD3<Double>(repeating: 1)
    var flicker = 0.0, frequency = 4.0
    var turbulence = 0.0, noiseSpeed = 1.0
    var force = Force.none
    var lockPointer = true
    var forceX = 0.0, forceY = 0.0
    var strength = 100.0, reach = 320.0
    var audio = false
    var firstBand = 0, lastBand = 15
    var child = Child.none
    var childBurst = 6
    var childLifetime = 0.5, childSpeed = 80.0, childChance = 1.0

    func validate() throws {
        let invalid = EditorFailure("Check particle values and keep each minimum below or equal to its maximum.")
        guard (1...2048).contains(capacity), (0...capacity).contains(burst) else {
            throw EditorFailure("Set capacity between 1 and 2048, at least as large as the burst.")
        }
        guard rate > 0 || burst > 0 else { throw EditorFailure("Set a positive emission rate or burst.") }
        guard fadeIn <= fadeOut else { throw EditorFailure("End the fade in before starting the fade out.") }
        guard firstBand <= lastBand else { throw EditorFailure("Choose the audio bands from low to high.") }
        for color in [startColor, otherColor, endColor] {
            guard [color.x, color.y, color.z].allSatisfy({ (0...1).contains($0) }) else { throw invalid }
        }
        guard rotation.within(-360...360),
              (0...1000).contains(rate),
              [warmup, delay, duration].allSatisfy({ (0...600).contains($0) }),
              (0...1).contains(trailLength), (1...32).contains(trailLimit),
              (0.01...6).contains(ropeLength), (1...16).contains(segments),
              [offsetX, offsetY, forceX, forceY].allSatisfy({ abs($0) <= 65536 }),
              [spreadX, spreadY].allSatisfy({ (0...65536).contains($0) }),
              radius.within(0...65536), (0...1).contains(cone),
              lifetime.within(0.02...60), diameter.within(0.1...512), opacity.within(0...1),
              [radialSpeed, velocityX, velocityY].allSatisfy({ $0.within(-131072...131072) }),
              spin.within(-3600...3600), abs(gravityX) <= 10000, abs(gravityY) <= 10000,
              (0...100).contains(drag), (0...1).contains(fadeIn), (0...1).contains(fadeOut),
              (0...4).contains(endSize),
              (0...1).contains(flicker), (0...100).contains(frequency), (0...10000).contains(turbulence),
              (0...100).contains(noiseSpeed), abs(strength) <= 10000, (1...65536).contains(reach),
              (0...15).contains(firstBand), (0...15).contains(lastBand),
              (1...24).contains(childBurst), (0.02...6).contains(childLifetime),
              (0...10000).contains(childSpeed), (0...1).contains(childChance) else { throw invalid }
    }

    // Keep the editable source with the layer. Unrecognized or corrupt metadata
    // never replaces an existing particle file or controls a filesystem read.
    static func decode(_ object: Object) -> Self? {
        let prefix = "keira-particles-", suffix = "/system.json"
        guard let path = object["particle"] as? String,
              path.utf8.count == prefix.utf8.count + 36 + suffix.utf8.count,
              path.hasPrefix(prefix), path.hasSuffix(suffix),
              let uuid = UUID(uuidString: String(path.dropFirst(prefix.count).dropLast(suffix.count))),
              path == prefix + uuid.uuidString.lowercased() + suffix,
              let json = object["keiraparticles"] as? String, json.utf8.count <= 8192,
              let result = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)),
              (try? result.validate()) != nil else { return nil }
        return result
    }

    func encoded() throws -> String {
        try validate()
        let data = try JSONEncoder().encode(self)
        guard data.count <= 8192 else { throw EditorFailure("This emitter is too large.") }
        return String(decoding: data, as: UTF8.self)
    }

    func write(to directory: URL) throws -> Int {
        try validate()
        let folder = directory.lastPathComponent
        let material = "\(folder)/material.json"
        var system: Object = [
            "material": material, "maxcount": capacity, "starttime": warmup,
            "renderer": renderers, "emitter": [emitter], "initializer": initializers, "operator": operators
        ]
        if force != .none {
            system["controlpoint"] = [["id": 1, "flags": lockPointer ? 1 : 0, "offset": "\(forceX) \(forceY) 0"] as Object]
        }
        let pass: Object = ["shader": "genericparticle", "textures": ["\(folder)/sprite.png"],
                            "blending": additive ? "additive" : "translucent"]
        var files = ["sprite.png": try texture.sprite(),
                     "material.json": try JSONSerialization.data(withJSONObject: ["passes": [pass]])]
        if child != .none {
            system["children"] = [["name": "\(folder)/child.json", "type": child.event, "maxcount": 48,
                                   "probability": childChance] as Object]
            let size = min(128, max(2, diameter.low))
            let sparks: Object = [
                "material": material, "maxcount": childBurst,
                "emitter": [["name": "sphererandom", "rate": 0, "instantaneous": childBurst,
                             "speedmin": 0.5 * childSpeed, "speedmax": childSpeed] as Object],
                "initializer": [["name": "sizerandom", "min": size] as Object,
                                ["name": "lifetimerandom", "min": childLifetime]],
                "operator": [["name": "movement"] as Object, ["name": "alphafade", "fadeintime": 0, "fadeouttime": 0.2]]
            ]
            files["child.json"] = try JSONSerialization.data(withJSONObject: sparks)
        }
        files["system.json"] = try JSONSerialization.data(withJSONObject: system)
        for (name, bytes) in files {
            try bytes.write(to: directory.appendingPathComponent(name), options: .withoutOverwriting)
        }
        return files.values.reduce(0) { $0 + $1.count }
    }

    private var renderers: [Object] {
        let sprite: Object = ["name": "sprite"]
        let trail: Object = ["name": "spritetrail", "length": trailLength, "minlength": 1, "maxlength": trailLimit]
        switch renderer {
        case .sprite: return [sprite]
        case .trail: return [trail]
        case .both: return [sprite, trail]
        case .rope: return [["name": "rope", "segments": segments]]
        case .ropeTrail: return [["name": "ropetrail", "length": ropeLength, "segments": segments]]
        }
    }

    private var emitter: Object {
        var item: Object = ["rate": rate, "instantaneous": burst, "delay": delay, "duration": duration,
                            "origin": "\(offsetX) \(offsetY) 0", "speedmin": radialSpeed.low, "speedmax": radialSpeed.high]
        switch shape {
        case .box:
            item["name"] = "boxrandom"
            item["distancemax"] = "\(spreadX) \(spreadY) 0"
        case .sphere:
            item["name"] = "sphererandom"
            item["distancemin"] = radius.low
            item["distancemax"] = radius.high
            item["cone"] = cone
        }
        return item
    }

    private var initializers: [Object] {
        var records: [Object] = [
            ["name": "lifetimerandom", "min": lifetime.low, "max": lifetime.high],
            ["name": "sizerandom", "min": diameter.low, "max": diameter.high],
            ["name": "alpharandom", "min": opacity.low, "max": opacity.high],
            ["name": "velocityrandom", "min": "\(velocityX.low) \(velocityY.low) 0",
             "max": "\(velocityX.high) \(velocityY.high) 0"]
        ]
        if rotation != Span(0, 0) {
            records.append(["name": "rotationrandom", "min": "0 0 \(rotation.low)", "max": "0 0 \(rotation.high)"])
        }
        if startColor != otherColor {
            records.append(["name": "colorrandom", "min": "\(startColor.x) \(startColor.y) \(startColor.z)",
                            "max": "\(otherColor.x) \(otherColor.y) \(otherColor.z)"])
        }
        if spin != Span(0, 0) {
            records.append(["name": "angularvelocityrandom", "min": "0 0 \(spin.low)", "max": "0 0 \(spin.high)"])
        }
        return records
    }

    private var operators: [Object] {
        var records: [Object] = [["name": "movement", "gravity": "\(gravityX) \(gravityY) 0", "drag": drag],
                                 ["name": "alphafade", "fadeintime": fadeIn, "fadeouttime": fadeOut]]
        if spin != Span(0, 0) { records.append(["name": "angularmovement"]) }
        if endSize != 1 { records.append(["name": "sizechange", "endvalue": endSize]) }
        // A fixed colorrandom swatch is replaced by the layer color picker.
        // Encode a fixed birth tint on the lifetime ramp so both tints apply.
        let white = SIMD3<Double>(repeating: 1)
        let from = startColor == otherColor ? startColor : white
        let to = from * endColor
        if from != white || to != white {
            records.append(["name": "colorchange", "startvalue": "\(from.x) \(from.y) \(from.z)",
                            "endvalue": "\(to.x) \(to.y) \(to.z)"])
        }
        if flicker > 0 {
            records.append(["name": "oscillatealpha", "frequencymin": frequency, "scalemin": 1 - flicker, "scalemax": 1])
        }
        let response: Object = audio ? ["audioprocessingmode": 3, "audioprocessingfrequencystart": firstBand,
                                         "audioprocessingfrequencyend": lastBand] : [:]
        if turbulence > 0 {
            var field: Object = ["name": "turbulence", "speedmin": turbulence, "noisespeed": noiseSpeed]
            field.merge(response) { _, value in value }
            records.append(field)
        }
        switch force {
        case .none: break
        case .attraction:
            records.append(["name": "controlpointattract", "controlpoint": 1, "threshold": reach, "scale": strength])
        case .vortex:
            var field: Object = ["name": "vortex", "controlpoint": 1, "distanceouter": reach,
                                 "speedinner": strength, "speedouter": 0]
            field.merge(response) { _, value in value }
            records.append(field)
        }
        return records
    }
}
