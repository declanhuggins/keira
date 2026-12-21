// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation

/// One scene-wide budget. All handlers in all properties share the same limit,
/// including the initializers and user-property notifications on the first frame.
final class ScriptBudget {
    private var remaining: Int
    private var depth = 0
    private let deadline: ContinuousClock.Instant
    private(set) var missedDeadline = false

    init(instructions: Int = 8192, duration: Duration = .milliseconds(12)) {
        remaining = instructions
        deadline = .now + duration
    }

    // Expression trees and nested calls are each limited by the parser.
    // Also bound their combined stack when a helper is called deep in a tree.
    func enter() throws {
        guard depth < 64 else { throw SceneDrawingError.budget("SceneScript stack") }
        depth += 1
    }

    func leave() { depth -= 1 }

    func step() throws {
        guard remaining > 0 else { throw SceneDrawingError.budget("SceneScript execution") }
        if remaining % 32 == 0, ContinuousClock.now > deadline {
            missedDeadline = true
            throw SceneDrawingError.budget("SceneScript execution")
        }
        remaining -= 1
    }
}

final class SceneScriptBinding {
    let source: String
    let controls: [String: ScriptValue]
    let program: SceneScriptProgram
    let field: String
    let base: Vector
    let width: Int
    let initialState: ScriptState
    let timeline: Track?
    var layer: Int?
    var cursorLayer: Int?
    var state: ScriptState
    var mediaVisibilityDisabled = false
    var value: Vector { state.value }
    var particleClock: ParticlePlaybackClock?

    init(_ source: String, field: String, base: Vector, width: Int, previous: SceneScriptBinding?,
         overrides: Object, seed: UInt64, text: String?, timeline: Track?) throws {
        self.source = source
        self.field = field
        self.base = base
        self.width = width
        self.timeline = timeline
        initialState = ScriptState(value: base, text: text, randomState: seed)
        if let previous, previous.source == source, previous.field == field, previous.width == width {
            program = previous.program
            state = previous.state
            particleClock = previous.particleClock
            if previous.base != base {
                state.value = base
                if field == "visible", program.handlers[.mediaPlaybackChanged] != nil {
                    // A live toggle must re-evaluate the current playback
                    // state even if the player is still on the same track.
                    state = initialState
                }
            }
            if previous.initialState.text != text { state.text = text }
        } else {
            program = try SceneScriptProgram(source)
            state = initialState
        }
        var values = program.controls
        for (name, override) in overrides {
            switch values[name] {
            case .number: values[name] = try .number(number(override, field: name, default: 0))
            case .boolean: values[name] = try .boolean(number(override, field: name, default: 0) != 0)
            case .vector(_, let width):
                values[name] = try .vector(components(override, field: name, default: .zero, count: width), width)
            case .text:
                guard let text = override as? String, text.utf8.count <= 4096 else { throw ScriptValue.invalid }
                values[name] = .text(text)
            default: throw SceneDrawingError.unsupported("undeclared SceneScript control")
            }
        }
        controls = values
    }
}

/// The graph registers script-backed tracks in a stable order. New bindings
/// copy state by value, so a failed graph replacement cannot affect playback.
final class SceneScripts {
    private var bindings: [SceneScriptBinding] = []
    var currentLayer: Int?
    private var layers = ScriptLayers()
    private var previousLayers: ScriptLayers?
    private var bindingsByLayer = [Int: [SceneScriptBinding]]()
    private var textureLayers = Set<Int>()
    private var mediaVisibility = [Int]()
    private var textures = ScriptTextureAnimations()
    private(set) var cursorLayers = Set<Int>()
    var usesSpectrum: Bool { bindings.contains { $0.program.usesSpectrum } }
    var usesMedia: Bool { bindings.contains { $0.program.usesMedia } }
    private var previousBindings: [SceneScriptBinding]
    private let properties: [String: ScriptValue]
    private var changed: [String: ScriptValue]
    private var applied: [String: ScriptValue]
    private var lastTime: Double?
    private var lastSize: CGSize?
    private var lastPointer: CGPoint?
    private var lastPointerDown = false
    private var lastSpectrum = [Float]()
    private var lastMedia: SceneMediaState?
    private var shared: ScriptShared
    private var canHoldFrame = false

    func setLayers(_ layers: [ScriptLayer]) {
        defer { previousLayers = nil }
        guard !bindings.isEmpty else { return }
        self.layers = ScriptLayers(layers)
        mediaVisibility = bindings.indices.filter { index in
            let slot = bindings[index]
            guard slot.field == "visible", let layer = slot.layer,
                  self.layers[layer]?.visible.owns(slot) == true else { return false }
            let handlers = slot.program.handlers
            return handlers[.mediaPlaybackChanged] != nil &&
                handlers.keys.allSatisfy { $0 == .initialize || $0 == .mediaPlaybackChanged }
        }
        // Selecting a different dormant group can reuse graph indices.
        // Re-resolve any handles kept by an initializer or captured timer.
        if let previousLayers, !self.layers.matchesLayout(of: previousLayers) {
            textures = ScriptTextureAnimations()
            for slot in bindings where slot.program.referencesLayers { slot.state = slot.initialState }
            for slot in bindings where slot.cursorLayer != nil { slot.state.pressedInside = false }
        }
    }

    func alignment(for layer: Int, field: String) -> String? {
        guard let slots = bindingsByLayer[layer] else { return nil }
        for slot in slots.reversed() {
            if let value = slot.state.alignment[field] { return value }
        }
        return nil
    }

    func textureFrame(for layer: Int) -> Int? {
        guard textureLayers.contains(layer), let time = lastTime, let timing = layers[layer]?.frameEnds else { return nil }
        return textures.selectedFrame(layer: layer, at: time, timing: timing)
    }

    func controlsTexture(for layer: Int) -> Bool {
        textureLayers.contains(layer)
    }

    init(properties: [String: String], previous: SceneScripts?) {
        previousBindings = previous?.bindings ?? []
        previousLayers = previous?.layers
        shared = ScriptShared(previous?.shared)
        textures = ScriptTextureAnimations(previous?.textures)
        lastTime = previous?.lastTime
        lastSize = previous?.lastSize
        lastPointerDown = previous?.lastPointerDown ?? false
        lastMedia = previous?.lastMedia
        applied = previous?.applied ?? [:]
        self.properties = properties.mapValues(ScriptValue.property)
        let before = applied
        changed = self.properties.filter { before[$0.key] != $0.value }
        for key in before.keys where properties[key] == nil { changed[key] = .undefined }
    }

    func bind(_ source: String, field: String, base: Vector, width: Int, overrides: Object,
              text: String? = nil, timeline: Track? = nil) throws -> SceneScriptBinding {
        guard bindings.count < 64, (1...4).contains(width) else {
            throw SceneDrawingError.budget("SceneScript bindings")
        }
        let old = bindings.count < previousBindings.count ? previousBindings[bindings.count] : nil
        let slot = try SceneScriptBinding(source, field: field, base: base, width: width,
                                          previous: old, overrides: overrides, seed: UInt64(bindings.count + 1),
                                          text: text, timeline: timeline)
        slot.layer = currentLayer
        if old?.layer != currentLayer {
            slot.state = slot.initialState
            slot.particleClock = nil
        }
        if slot.program.usesCursorEvents {
            guard let layer = currentLayer else { throw SceneDrawingError.unsupported("cursor event without layer") }
            slot.cursorLayer = layer
            cursorLayers.insert(layer)
            if old?.cursorLayer != layer { slot.state.hover = nil }
        }
        bindings.append(slot)
        if let layer = currentLayer {
            bindingsByLayer[layer, default: []].append(slot)
            if slot.program.controlsTexture { textureLayers.insert(layer) }
        }
        return slot
    }

    /// Reject scripts on unsupported fields, even when the surrounding object
    /// would otherwise be ignored as metadata. document() has bounded this tree.
    func validate(in scene: Object) throws {
        previousBindings.removeAll()
        var expected = [String: Int]()
        func visit(_ value: Any) {
            if let object = value as? Object {
                if let source = object["script"] as? String, !source.isEmpty { expected[source, default: 0] += 1 }
                for child in object.values { visit(child) }
            } else if let array = value as? [Any] {
                for child in array { visit(child) }
            }
        }
        visit(scene)
        for slot in bindings { expected[slot.source, default: 0] -= 1 }
        guard expected.values.allSatisfy({ $0 == 0 }) else {
            throw SceneDrawingError.unsupported("SceneScript outside animated property tracks")
        }
    }

    func advance(time: Double, canvas: CGSize, size: CGSize, pointer: CGPoint?, spectrum: [Float],
                 clock: SceneWallClock, budget: ScriptBudget? = nil, cursorHits: [Int: ScriptCursor] = [:],
                 media: SceneMediaState? = nil, pointerDown: Bool = false) throws {
        guard !bindings.isEmpty else { return }
        guard spectrum.isEmpty || (spectrum.count == 128 && spectrum.allSatisfy(\.isFinite)) else {
            throw SceneDrawingError.invalid("SceneScript spectrum")
        }
        let mediaChanged = media != lastMedia
        let down = pointerDown && pointer != nil && !cursorLayers.isEmpty
        if time == lastTime, size == lastSize, pointer == lastPointer, down == lastPointerDown,
           spectrum == lastSpectrum, !mediaChanged, changed.isEmpty {
            return
        }
        let budget = budget ?? ScriptBudget()
        let rewind = time < (lastTime ?? time)
        let frame = ScriptFrame(time: time, delta: max(0, time - (lastTime ?? time)), canvas: canvas,
                                size: size, pointer: pointer, spectrum: spectrum, properties: properties,
                                changed: rewind ? properties : changed, resized: lastSize != nil && lastSize != size,
                                clock: clock, shared: ScriptShared(rewind ? nil : shared), budget: budget,
                                media: media, previousMedia: rewind ? nil : lastMedia,
                                pointerDown: down, wasPointerDown: !rewind && lastPointerDown,
                                cursorHits: cursorHits, layers: layers, rewind: rewind,
                                textures: ScriptTextureAnimations(rewind ? nil : textures))
        // Publish all outputs together. Repeated track reads in the same draw
        // (including inherited poses) never invoke the script again.
        let states: [ScriptState]
        do {
            func evaluate(_ slot: SceneScriptBinding) throws -> ScriptState {
                // A missing timeline has no position to publish. Restore
                // the authored idle state instead of holding the last seek.
                let lostTimeline = mediaChanged && (lastMedia?.duration ?? 0) > 0 &&
                    (media?.duration ?? 0) == 0 && slot.program.handlers[.mediaTimelineChanged] != nil
                let evaluator = ScriptEvaluator(slot: slot, frame: frame,
                                                state: rewind || lostTimeline ? slot.initialState : slot.state)
                var state = try evaluator.run()
                if slot.mediaVisibilityDisabled { state.value.x = 0 }
                return state
            }
            // Playback visibility must precede a thumbnail handler's guard,
            // even when a layer's scale is registered before its visibility.
            var staged = [Int: ScriptState]()
            if rewind || lastTime == nil || mediaChanged {
                for index in mediaVisibility {
                    let slot = bindings[index]
                    let state = try evaluate(slot)
                    staged[index] = state
                    if let layer = slot.layer { frame.mediaWrites.visible[layer] = state.value.x != 0 }
                }
            }
            states = try bindings.indices.map { index in
                try staged[index] ?? evaluate(bindings[index])
            }
        } catch SceneDrawingError.budget("SceneScript execution") where budget.missedDeadline &&
                    canHoldFrame && !rewind && lastSize == size && changed.isEmpty {
            // Wall time also includes descheduling under load. Discard this
            // tick's staged writes, keep the last complete state, and allow
            // one normal evaluation on the next tick. Never retry in-frame.
            canHoldFrame = false
            return
        }
        for (slot, state) in zip(bindings, states) {
            // Publish the clock with the evaluated properties, never on
            // a failed tick or from a second read by the same layer.
            if slot.field == "rate" {
                slot.particleClock = ParticlePlaybackClock(previous: rewind ? nil : slot.particleClock,
                                                           time: time, delta: frame.delta, rate: state.value.x)
            }
            slot.state = state
            if let layer = slot.layer, slot.field == "alpha", slot.timeline != nil,
               let opacity = frame.mediaWrites.alpha[layer], layers[layer]?.alpha.owns(slot) == true {
                slot.state.value.x = opacity
            }
        }
        canHoldFrame = true
        shared = frame.shared
        textures = frame.textures
        lastTime = time
        lastSize = size
        lastPointer = pointer
        lastPointerDown = down
        lastSpectrum = spectrum
        lastMedia = media
        changed = [:]
        applied = properties
    }
}

/// Staged per frame so a failed handler cannot leak shared writes. Keys
/// resolve directly into Swift storage. No object or namespace references
/// can escape the individual binding, even via aliasing.
final class ScriptShared {
    private var values: [String: ScriptValue]

    init(_ previous: ScriptShared?) { values = previous?.values ?? [:] }

    subscript(_ key: String) -> ScriptValue { values[key] ?? .undefined }

    func set(_ key: String, _ value: ScriptValue) throws {
        guard key.utf8.count <= 256, values[key] != nil || values.count < 128 else {
            throw SceneDrawingError.budget("SceneScript shared properties")
        }
        switch value {
        case .number, .boolean, .vector, .text, .undefined: values[key] = try value.checked()
        default: throw ScriptValue.invalid
        }
    }
}

struct ScriptCursor: Equatable {
    let world: Vector
    let local: Vector
    let inside: Bool
}

// Snapshot-only writes for linked media timelines. A rejected frame cannot
// modify a previously published opacity or visibility.
final class ScriptMediaWrites {
    var alpha = [Int: Double]()
    var visible = [Int: Bool]()
}

struct ScriptFrame {
    let mediaWrites = ScriptMediaWrites()
    let time: Double
    let delta: Double
    let canvas: CGSize
    let size: CGSize
    let pointer: CGPoint?
    let spectrum: [Float]
    let properties: [String: ScriptValue]
    let changed: [String: ScriptValue]
    let resized: Bool
    let clock: SceneWallClock
    let shared: ScriptShared
    let budget: ScriptBudget
    var media: SceneMediaState?
    var previousMedia: SceneMediaState?
    var pointerDown = false
    var wasPointerDown = false
    var cursorHits: [Int: ScriptCursor] = [:]
    var layers = ScriptLayers()
    var rewind = false
    var textures = ScriptTextureAnimations()

    var screenPosition: Vector {
        let x = min(1, max(0, pointer?.x ?? 0.5))
        let y = min(1, max(0, pointer?.y ?? 0.5))
        return Vector(x * size.width, y * size.height, 0, 0)
    }

    var worldPosition: Vector {
        let scale = max(size.width / canvas.width, size.height / canvas.height)
        let screen = screenPosition
        return Vector(canvas.width / 2 + (screen.x - size.width / 2) / scale,
                      canvas.height / 2 - (screen.y - size.height / 2) / scale, 0, 0)
    }

    /// The host supplies 64 left bands followed by 64 right bands only with
    /// explicit consent. A silent frame is represented by an empty array.
    func audio(_ channel: ScriptValue.Channel, resolution: Int, index: Double) throws -> ScriptValue {
        guard let bin = Int(exactly: index), (0..<resolution).contains(bin) else {
            throw SceneDrawingError.invalid("SceneScript audio index")
        }
        return .number(channel.level(in: spectrum, resolution: resolution, bin: bin))
    }
}

extension ScriptValue.Channel {
    /// Coarser buffers retain the peak of each frequency group. Combine
    /// stereo channels after pooling so a narrow tone retains its level.
    func level(in spectrum: [Float], resolution: Int, bin: Int) -> Double {
        guard spectrum.count == 128, resolution == 16 || resolution == 32 || resolution == 64,
              (0..<resolution).contains(bin) else { return 0 }
        let width = 64 / resolution
        var left: Float = 0, right: Float = 0
        for index in (bin * width)..<((bin + 1) * width) {
            left = max(left, spectrum[index])
            right = max(right, spectrum[index + 64])
        }
        switch self {
        case .left: return Double(left)
        case .right: return Double(right)
        case .average: return (Double(left) + Double(right)) / 2
        }
    }
}
