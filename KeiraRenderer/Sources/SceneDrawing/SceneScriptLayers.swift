// SPDX-License-Identifier: MIT

import CoreGraphics

/// Channels belong to one selected graph. Scripts see staged writes in
/// execution order. The renderer sees the last successful frame only.
final class ScriptLayerChannel {
    struct Key: Hashable {
        let layer: Int
        let field: String
    }

    var base: Vector
    let width: Int
    var value: Vector?
    var transient = false

    init(base: Vector, width: Int) {
        self.base = base
        self.width = width
    }
}

final class ScriptTextChannel {
    let initial: String
    var value: String?

    init(_ initial: String) { self.initial = initial }
}

final class ScriptLayerWrites {
    private var staged: [ObjectIdentifier: (ScriptLayerChannel, Vector)] = [:]
    private var captions: [ObjectIdentifier: (ScriptTextChannel, String)] = [:]

    func text(_ channel: ScriptTextChannel, rewind: Bool) -> ScriptValue {
        let value = captions[ObjectIdentifier(channel)]?.1 ?? (rewind ? nil : channel.value) ?? channel.initial
        return .text(value)
    }

    func set(_ channel: ScriptTextChannel, value: ScriptValue) throws {
        let text = try value.string()
        guard text.utf8.count <= 4096 else { throw SceneDrawingError.budget("SceneScript text") }
        captions[ObjectIdentifier(channel)] = (channel, text)
    }

    func sample(_ track: Track, frame: ScriptFrame) -> Vector {
        if let channel = track.layerChannel, let (_, value) = staged[ObjectIdentifier(channel)] {
            return value
        }
        return track.scriptSample(at: frame.time, rewind: frame.rewind)
    }

    func set(_ channel: ScriptLayerChannel, value: ScriptValue, unitScale: Double) throws {
        let vector = try value.expanded(channel.width)
        var result = channel.base
        for i in 0..<channel.width {
            guard vector[i].isFinite, abs(vector[i]) <= 10_000_000 else { throw ScriptValue.invalid }
            result[i] = vector[i] / unitScale
        }
        staged[ObjectIdentifier(channel)] = (channel, result)
    }

    func commit() {
        for (channel, value) in staged.values { channel.value = value }
        for (channel, value) in captions.values { channel.value = value }
    }
}

enum ScriptSoundAction: Sendable { case play, pause, stop }

/// One working copy per script tick. Only the committed copy can reach
/// the provider, which remains responsible for mute and transport policy.
final class ScriptLayerPlayback {
    var timelines = [ScriptTimelineKey: ScriptTimelineClock]()
    var dynamicParticles = ScriptParticlePool()
    var imageAlignment = [Int: String]()
    var solid = [Int: Bool]()
    var pointSize = [Int: Double]()
    private var playing = [Int: Bool]()
    private(set) var commands = [Int: ScriptSoundAction]()
    private var particles = [Int: ParticleState]()

    private struct ParticleState {
        var epoch: Double? = 0
        var pausedAt: Double?
        var gaps: [Range<Double>] = []
        var oldest: Double?

        func accepts(_ birth: Double) -> Bool {
            if let oldest, birth < oldest { return false }
            if let pausedAt, birth >= pausedAt { return false }
            // A particle can outlive several pause/resume cycles. Search
            // the most recent closed gap starting at or before this birth.
            var low = 0, high = gaps.count
            while low < high {
                let mid = (low + high) / 2
                if gaps[mid].lowerBound <= birth { low = mid + 1 } else { high = mid }
            }
            return low == 0 || birth >= gaps[low - 1].upperBound
        }
    }

    init(_ previous: ScriptLayerPlayback? = nil) {
        timelines = previous?.timelines ?? [:]
        dynamicParticles = previous?.dynamicParticles ?? ScriptParticlePool()
        imageAlignment = previous?.imageAlignment ?? [:]
        solid = previous?.solid ?? [:]
        pointSize = previous?.pointSize ?? [:]
        playing = previous?.playing ?? [:]
        particles = previous?.particles ?? [:]
    }

    func particle(_ index: Int, method: SceneScriptProgram.Method, at time: Double) throws -> ScriptValue {
        var state = particles[index] ?? ParticleState()
        switch method {
        case .isPlaying: return .boolean(state.epoch != nil && state.pausedAt == nil)
        case .stop: state = ParticleState(epoch: nil)
        case .pause:
            if let epoch = state.epoch, state.pausedAt == nil { state.pausedAt = max(0, time - epoch) }
        case .play:
            if state.epoch == nil || state.pausedAt == 0 {
                state = ParticleState(epoch: time)
            } else if let start = state.pausedAt, let epoch = state.epoch {
                let end = time - epoch
                if start < end {
                    if state.gaps.count == 128 { state.oldest = state.gaps.removeFirst().upperBound }
                    state.gaps.append(start..<end)
                }
                state.pausedAt = nil
            }
        default: throw ScriptValue.invalid
        }
        particles[index] = state
        return .undefined
    }

    func particleTime(_ index: Int, at time: Double) -> Double? {
        guard let state = particles[index] else { return time }
        guard let epoch = state.epoch, state.pausedAt != 0 else { return nil }
        return max(0, time - epoch)
    }

    func birthGate(_ index: Int) -> ((Double) -> Bool)? {
        guard let state = particles[index], state.pausedAt != nil || !state.gaps.isEmpty else { return nil }
        return state.accepts
    }

    func sound(_ index: Int, silent: Bool, method: SceneScriptProgram.Method) throws -> ScriptValue {
        switch method {
        case .isPlaying: return .boolean(playing[index] ?? !silent)
        case .play: commands[index] = .play
        case .stop: commands[index] = .stop
        case .pause: commands[index] = .pause
        default: throw ScriptValue.invalid
        }
        playing[index] = method == .play
        return .undefined
    }

    func consumeSounds() -> [Int: ScriptSoundAction] {
        defer { commands.removeAll() }
        return commands
    }

    func restoreSounds(from previous: ScriptLayerPlayback, layers: ScriptLayers) {
        for index in previous.playing.keys {
            commands[index] = layers[index]?.startsSilent == false ? .play : .stop
        }
    }

    func soundCompleted(_ index: Int) { playing[index] = false }
}

/// Scripts hold only an index into the graph's bounded layer list. Reads
/// resolve tracks at frame time and never call another layer's evaluator.
struct ScriptEffect {
    let name: String
    let visible: Track
}

struct ScriptLayer {
    let name: String
    let parent: Int?
    let origin: Track?
    let scale: Track
    let angles: Track
    let size: CGSize
    let visible: Track
    let alpha: Track
    let color: Track
    var id: String?
    var angleScale = 1.0
    var frameEnds: [Double] = []
    var brightness: Track?
    var parallaxDepth: Track?
    var light: String?
    var lightTracks: [String: Track] = [:]
    var soundVolume: Track?
    var startsSilent = false
    var isParticle = false
    var textChannel: ScriptTextChannel?
    var effects = [ScriptEffect]()
    var puppet: ScenePuppet?
    var imageAlignment: String?
    var clickVisibility = false

    func effect(_ key: ScriptValue, layer: Int) throws -> ScriptValue {
        let index: Int?
        switch key {
        case .number(let value): index = Int(exactly: value)
        case .text(let name): index = effects.firstIndex { $0.name == name }
        default: throw ScriptValue.invalid
        }
        guard let index, effects.indices.contains(index) else { return .undefined }
        return .effect(layer: layer, index: index)
    }

    private func track(_ field: String) -> Track? {
        switch field {
        case "origin": origin
        case "scale": scale
        case "angles": angles
        case "visible": visible
        case "alpha": alpha
        case "color": color
        case "brightness": brightness
        case "parallaxDepth": parallaxDepth
        case "volume": soundVolume
        default: lightTracks[field]
        }
    }

    func assign(_ field: String, value: ScriptValue, frame: ScriptFrame) throws {
        if field == "text", let textChannel {
            return try frame.layerWrites.set(textChannel, value: value)
        }
        guard let channel = track(field)?.layerChannel else {
            throw SceneDrawingError.unsupported("SceneScript layer assignment")
        }
        try frame.layerWrites.set(channel, value: value, unitScale: field == "angles" ? angleScale : 1)
    }

    func value(_ field: String, frame: ScriptFrame) throws -> ScriptValue {
        if field == "text", let textChannel {
            return frame.layerWrites.text(textChannel, rewind: frame.rewind)
        }
        switch field {
        case "name":
            guard name.utf8.count <= 4096 else { throw SceneDrawingError.budget("SceneScript text") }
            return .text(name)
        case "size": return .size(size)
        case "light": return light.map(ScriptValue.text) ?? .undefined
        case "origin" where origin == nil: return .vector(.zero, 3)
        default: break
        }
        guard let track = track(field) else { throw SceneDrawingError.unsupported("SceneScript layer property") }
        let sample = frame.layerWrites.sample(track, frame: frame)
        switch field {
        case "angles": return .vector(sample * angleScale, 3)
        case "origin", "scale", "color", "controlpoint": return .vector(sample, 3)
        case "parallaxDepth": return .vector(sample, 2)
        case "visible", "castshadow", "castvolumetrics": return .boolean(sample.x != 0)
        default: return .number(sample.x)
        }
    }
}

struct ScriptLayers {
    private let layers: [ScriptLayer]
    var sceneTracks: [String: Track] = [:]
    var sceneValues: [String: ScriptValue] = [:]
    private var names = [String: Int]()
    private var ids = [String: Int]()
    private var children = [Int: [ScriptValue]]()
    var count: Int { layers.count }
    private let all: [ScriptValue]

    init(_ layers: [ScriptLayer] = []) {
        self.layers = layers
        all = layers.indices.map(ScriptValue.layer)
        for (index, layer) in layers.enumerated() {
            if let parent = layer.parent { children[parent, default: []].append(.layer(index)) }
            if !layer.name.isEmpty, layer.name.utf8.count <= 4096, names[layer.name] == nil {
                names[layer.name] = index
            }
            if let id = layer.id { ids[id] = index }
        }
    }

    subscript(_ index: Int) -> ScriptLayer? { layers.indices.contains(index) ? layers[index] : nil }

    func matchesLayout(of old: ScriptLayers) -> Bool {
        layers.count == old.layers.count && zip(layers, old.layers).allSatisfy {
            $0.id == $1.id && $0.name == $1.name && $0.parent == $1.parent && $0.frameEnds == $1.frameEnds &&
                $0.effects.map(\.name) == $1.effects.map(\.name)
        }
    }

    func reference(_ index: Int?) -> ScriptValue {
        guard let index, layers.indices.contains(index) else { return .undefined }
        return .layer(index)
    }

    func children(of index: Int) -> ScriptValue {
        .arguments(children[index] ?? [])
    }

    func sceneValue(_ field: String, frame: ScriptFrame) throws -> ScriptValue {
        if let value = sceneValues[field] { return value }
        guard let track = sceneTracks[field] else { throw SceneDrawingError.unsupported("SceneScript scene property") }
        let sample = frame.layerWrites.sample(track, frame: frame)
        switch field {
        case "ambientcolor", "clearcolor", "skylightcolor", "bloomtint": return .vector(sample, 3)
        default: return .number(sample.x)
        }
    }

    func query(_ method: SceneScriptProgram.Method, _ args: [ScriptValue]) throws -> ScriptValue {
        if method == .enumerateLayers, args.isEmpty { return .arguments(all) }
        if method == .getLayerCount, args.isEmpty { return .number(Double(layers.count)) }
        guard args.count == 1 else { throw ScriptValue.invalid }
        switch (method, args[0]) {
        case (.getLayer, .text(let name)): return reference(names[name] ?? ids[name])
        case (.getLayer, .number(let index)): return reference(Int(exactly: index))
        case (.getLayerByID, .text(let id)): return reference(ids[id])
        default: throw ScriptValue.invalid
        }
    }
}
