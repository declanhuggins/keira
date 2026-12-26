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
    let suppliesPalette: Bool
    let field: String
    let base: Vector
    let width: Int
    let initialState: ScriptState
    let timeline: Track?
    var layer: Int?
    var copies: ScriptLayerCopies.Allocation?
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
        suppliesPalette = ScriptPlaylist.suppliesPalette(program)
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
    let animations = ScriptAnimations()
    var particleTemplates = [String: Int]()
    var generators = [Int: String]()
    var copies = [Int: ScriptLayerCopies.Allocation]()
    private var resetInstances = Set<Int>()
    private var bindings: [SceneScriptBinding] = []
    var interruptedHandlerCount: Int {
        bindings.reduce(0) { $0 + ($1.state.interruptedUpdate ? 1 : 0) }
    }
    var materialTracks: [ScriptMaterialKey: Track] = [:]
    var materialFallbacks = Set<ScriptMaterialKey>()
    var currentLayer: Int?
    private var layers = ScriptLayers()
    private var previousParticleTemplates: [String: Int]
    private var previousLayers: ScriptLayers?
    private var writableFields = Set<String>()
    private var localWrites = [Int: Set<String>]()
    private var readsEffects = false
    private var controlsEffects = false
    private var layerEffects = [Int: [ScriptEffect]]()
    private(set) var controlsPlayback = false
    private(set) var playback = ScriptLayerPlayback()
    private var channels = [ScriptLayerChannel.Key: ScriptLayerChannel]()
    private var previousChannels = [ScriptLayerChannel.Key: ScriptLayerChannel]()
    private var transientChannels = [ScriptLayerChannel]()
    private var textChannels = [Int: ScriptTextChannel]()
    private var bindingsByLayer = [Int: [SceneScriptBinding]]()
    private var textureLayers = Set<Int>()
    private var boneLayers = Set<Int>()
    var controlsBones: Bool { currentLayer.map { boneLayers.contains($0) } ?? false }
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
    private(set) var heldFrames: UInt64 = 0

    func prepareLayerWrites(in scene: Object) throws {
        var names = [String: Int]()
        var allNames = [String]()
        func scan(_ value: Any, layer: Int? = nil) throws {
            try Self.visitScripts(value) { source in
                if source.contains("getAnimation") { animations.requestsTimelines = true }
                if let layer, source.contains("animationEvent") { animations.listeners.insert(layer) }
                var fields = try SceneScriptProgram.layerAssignments(in: source, onLocal: { field in
                    if let layer { self.localWrites[layer, default: []].insert(field) }
                }, onPlayback: { controlsPlayback = true }, onEffect: { mutable in
                    readsEffects = true
                    controlsEffects = controlsEffects || mutable
                }, onNamed: { name, field in
                    guard let index = names[name] else { return false }
                    self.localWrites[index, default: []].insert(field)
                    return true
                })
                if fields.contains("visible"), source.contains("enumerateLayers") || source.contains("getInitialLayerConfig") {
                    let program = try SceneScriptProgram(source)
                    if let name = program.layerCopies?.name {
                        if let target = names[name] { localWrites[target, default: []].insert("visible") }
                        fields.remove("visible")
                    } else if let prefix = ScriptPlaylist.filteredLayers(program)?.contains {
                        for (index, name) in allNames.enumerated() where name.contains(prefix) {
                            localWrites[index, default: []].insert("visible")
                        }
                        fields.remove("visible")
                    }
                }
                writableFields.formUnion(fields)
            }
        }
        var general = scene
        if let objects = general.removeValue(forKey: "objects") as? [Object] {
            // Match ScriptLayers.query, including first-match name order.
            for (index, object) in objects.enumerated() {
                allNames.append(object["name"] as? String ?? "")
                if let name = object["name"] as? String, !name.isEmpty, name.utf8.count <= 4096, names[name] == nil {
                    names[name] = index
                }
            }
            for (index, object) in objects.enumerated() { try scan(object, layer: index) }
        }
        try scan(general)
    }

    // Register before constant culling and shader fusion, so numeric handles
    // always refer to the original order, including initially disabled passes.
    func registerEffect(_ track: Track, name: String) throws -> Track {
        guard readsEffects, let layer = currentLayer else { return track }
        let index = layerEffects[layer]?.count ?? 0
        guard index < 64, name.utf8.count <= 4096 else { throw SceneDrawingError.budget("SceneScript effects") }
        var result = track
        if controlsEffects, track.acceptsLayerWrites {
            let channel = makeChannel(layer: layer, field: "effects[\(index)].visible", base: track.at(0), width: 1)
            channel.transient = !track.isConstant
            result.layerChannel = channel
        }
        layerEffects[layer, default: []].append(ScriptEffect(name: name, visible: result))
        return result
    }

    func canWrite(_ field: String) -> Bool {
        if writableFields.contains(field) { return true }
        if let currentLayer { return localWrites[currentLayer]?.contains(field) == true }
        return localWrites.values.contains { $0.contains(field) }
    }

    func makeChannel(layer: Int, field: String, base: Vector, width: Int) -> ScriptLayerChannel {
        let channel = ScriptLayerChannel(base: base, width: width)
        channels[.init(layer: layer, field: field)] = channel
        return channel
    }

    func makeTextChannel(layer: Int, initial: String) -> ScriptTextChannel {
        let channel = ScriptTextChannel(initial)
        textChannels[layer] = channel
        return channel
    }

    func setLayers(_ layers: [ScriptLayer], sceneTracks: [String: Track] = [:],
                   sceneValues: [String: ScriptValue] = [:]) {
        defer {
            previousLayers = nil
            previousChannels.removeAll()
        }
        guard !bindings.isEmpty else { return }
        var registered = Array(layers.dropLast(particleTemplates.count))
        for (index, effects) in layerEffects where registered.indices.contains(index) {
            registered[index].effects = effects
        }
        layerEffects.removeAll()
        for (index, channel) in textChannels where registered.indices.contains(index) {
            registered[index].textChannel = channel
        }
        for slot in bindings where slot.field == "visible" && slot.timeline == nil {
            guard let index = slot.layer, registered.indices.contains(index),
                  registered[index].visible.owns(slot) else { continue }
            registered[index].clickVisibility = ScriptPlaylist.canSwitch(slot.program)
        }
        transientChannels = channels.values.filter(\.transient)
        self.layers = ScriptLayers(registered)
        self.layers.sceneTracks = sceneTracks
        self.layers.sceneValues = sceneValues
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
        if let previousLayers, !self.layers.matchesLayout(of: previousLayers) ||
            previousParticleTemplates != particleTemplates {
            shared.clearLayerHandles()
            playback = ScriptLayerPlayback()
            textures = ScriptTextureAnimations()
            for slot in bindings where slot.program.referencesLayers { slot.state = slot.initialState }
            for slot in bindings where slot.cursorLayer != nil { slot.state.pressedInside = false }
        } else {
            // Only a change to authored visibility inside a filtered set
            // invalidates that controller's list. Ignore its own opacity and
            // visibility writes and preserve the state of unrelated scripts.
            if let previousLayers {
                for slot in bindings where slot.program.controlsCollection {
                    guard let filter = ScriptPlaylist.filteredLayers(slot.program) else { continue }
                    if registered.indices.contains(where: { index in
                        let layer = registered[index]
                        guard layer.name.contains(filter.contains), let old = previousLayers[index] else { return false }
                        return layer.visible.scriptSample(at: 0, rewind: true).x !=
                            old.visible.scriptSample(at: 0, rewind: true).x
                    }) {
                        slot.state = slot.initialState
                    }
                }
            }
            // Do not overwrite a new authored value on a live user edit.
            for (index, channel) in textChannels {
                if let old = previousLayers?[index]?.textChannel, old.initial == channel.initial {
                    channel.value = old.value
                }
            }
            for (key, channel) in channels where !channel.transient && !resetInstances.contains(key.layer) {
                if let old = previousChannels[key], old.width == channel.width, old.base == channel.base {
                    channel.value = old.value
                }
            }
        }
    }

    func alignment(for layer: Int, field: String) -> String? {
        if field == "alignment" { return playback.imageAlignment[layer] }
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

    init(properties: [String: String], previous: SceneScripts?, allowInitialHold: Bool = false) {
        // Only a new scene with saved-value playback can present its base
        // tracks before the first successful script tick. Replacing a graph
        // must still validate its new properties on the first attempt.
        canHoldFrame = allowInitialHold && previous == nil
        previousBindings = previous?.bindings ?? []
        heldFrames = previous?.heldFrames ?? 0
        previousLayers = previous?.layers
        previousParticleTemplates = previous?.particleTemplates ?? [:]
        previousChannels = previous?.channels ?? [:]
        playback = ScriptLayerPlayback(previous?.playback)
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
        if let asset = slot.program.particleAsset, particleTemplates[asset] == nil {
            throw SceneDrawingError.unsupported("unregistered SceneScript particle layer")
        }
        if slot.program.textLayer != nil {
            guard field == "text", let owner = currentLayer, owner > 0,
                  generators.removeValue(forKey: owner) == source else {
                throw SceneDrawingError.unsupported("SceneScript text generator outside text")
            }
            if old?.layer != owner || old?.controls != slot.controls || old?.source != slot.source {
                slot.state = slot.initialState
                resetInstances.formUnion([owner - 1, owner])
            }
        }
        if slot.program.layerCopies != nil {
            guard field == "visible", let index = currentLayer, let allocation = copies.removeValue(forKey: index),
                  allocation.source == source else { throw SceneDrawingError.unsupported("misplaced layer copy") }
            slot.copies = allocation
        }
        if let plan = slot.program.layerCreation {
            guard field == "visible", let owner = currentLayer, generators.removeValue(forKey: owner) == source else {
                throw SceneDrawingError.unsupported("SceneScript layer generator outside image visibility")
            }
            if old?.layer != owner || old?.controls != slot.controls || old?.source != slot.source {
                slot.state = slot.initialState
                resetInstances.formUnion((owner - plan.count)...owner)
            }
        }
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
            if slot.program.controlsBones { boneLayers.insert(layer) }
        }
        return slot
    }

    /// document() has already bounded the selected tree and all sources.
    static func visitScripts(_ value: Any, _ visit: (String) throws -> Void) rethrows {
        if let object = value as? Object {
            if let source = object["script"] as? String, !source.isEmpty { try visit(source) }
            for child in object.values { try visitScripts(child, visit) }
        } else if let array = value as? [Any] {
            for child in array { try visitScripts(child, visit) }
        }
    }

    /// Reject scripts on unsupported fields, even when the surrounding object
    /// would otherwise be ignored as metadata.
    func validate(in scene: Object) throws {
        previousBindings.removeAll()
        var expected = [String: Int]()
        Self.visitScripts(scene) { expected[$0, default: 0] += 1 }
        var bytes = 0
        for slot in bindings {
            bytes += slot.source.utf8.count
            if slot.layer == nil && materialTracks.values.contains(where: { $0.owns(slot) }) { continue }
            expected[slot.source, default: 0] -= 1
        }
        guard bytes <= 131_072 else { throw SceneDrawingError.budget("SceneScript document") }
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
        let down = pointerDown && pointer != nil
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
                                cursorCaptured: down && !rewind && lastPointerDown && bindings.contains { $0.state.pressedInside },
                                cursorHits: cursorHits, layers: layers, rewind: rewind,
                                textures: ScriptTextureAnimations(rewind ? nil : textures),
                                playback: ScriptLayerPlayback(rewind ? nil : playback), animations: animations)
        if rewind { frame.playback.restoreSounds(from: playback, layers: layers) }
        // Publish all outputs together. Repeated track reads in the same draw
        // (including inherited poses) never invoke the script again.
        let states: [ScriptState]
        do {
            try animations.sample(frame)
            for slot in bindings where slot.field == "text" {
                guard let index = slot.layer else { continue }
                frame.controllers.previousCaption[index] = (rewind ? slot.initialState : slot.state).text
            }
            // An earlier initializer may position a layer before that
            // layer's origin binding starts. Active scripts retain ownership.
            for slot in bindings where slot.field == "origin" && (rewind || !slot.state.initialized) {
                if let index = slot.layer, layers[index]?.origin?.owns(slot) == true {
                    frame.initialOrigins.pending.insert(index)
                }
            }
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
            for index in bindings.indices where bindings[index].suppliesPalette {
                staged[index] = try evaluate(bindings[index])
            }
            for index in bindings.indices where bindings[index].program.controlsCollection && staged[index] == nil {
                staged[index] = try evaluate(bindings[index])
            }
            var evaluated = try bindings.indices.map { index in
                try staged[index] ?? evaluate(bindings[index])
            }
            var request = 0
            while request < frame.controllers.requests.count {
                let name = frame.controllers.requests[request]
                request += 1
                let targets = evaluated.indices.filter { evaluated[$0].exports.contains(name) }
                guard targets.count == 1, let index = targets.first else { throw ScriptValue.invalid }
                let evaluator = ScriptEvaluator(slot: bindings[index], frame: frame, state: evaluated[index])
                evaluated[index] = try evaluator.invokeExport(name)
            }
            states = evaluated
        } catch SceneDrawingError.budget("SceneScript execution") where budget.missedDeadline &&
                    canHoldFrame && !rewind && (lastTime == nil || (lastSize == size && changed.isEmpty)) {
            // Wall time includes descheduling. Discard all staged writes.
            // Keep initial properties pending, or retain the last completed
            // state during playback. Never retry in-frame or hold twice.
            canHoldFrame = false
            heldFrames &+= 1
            return
        }
        for (slot, state) in zip(bindings, states) {
            // Publish the clock with the evaluated properties, never on
            // a failed tick or from a second read by the same layer.
            if slot.field == "rate" {
                let local: Double?
                if let layer = slot.layer { local = frame.playback.particleTime(layer, at: time) }
                else { local = time }
                if let local {
                    slot.particleClock = ParticlePlaybackClock(previous: rewind || local < frame.delta ? nil : slot.particleClock,
                                                               time: local, delta: frame.delta, rate: state.value.x)
                } else { slot.particleClock = nil }
            }
            slot.state = state
            if let layer = slot.layer {
                if let opacity = frame.controllers.opacity[layer], layers[layer]?.alpha.owns(slot) == true {
                    slot.state.value.x = opacity
                }
                if let visible = frame.controllers.visibility[layer], layers[layer]?.visible.owns(slot) == true {
                    slot.state.value.x = visible ? 1 : 0
                }
                if slot.field == "text", let text = frame.controllers.caption[layer] { slot.state.text = text }
            }
            if let layer = slot.layer, slot.field == "alpha", slot.timeline != nil,
               let opacity = frame.mediaWrites.alpha[layer], layers[layer]?.alpha.owns(slot) == true {
                slot.state.value.x = opacity
            }
        }
        canHoldFrame = true
        if rewind {
            for channel in channels.values { channel.value = nil }
            for channel in textChannels.values { channel.value = nil }
        } else {
            for channel in transientChannels { channel.value = nil }
        }
        frame.layerWrites.commit()
        for index in boneLayers {
            if let puppet = layers[index]?.puppet {
                puppet.boneEdits = frame.bones.result(index, puppet: puppet, rewind: rewind)
            }
        }
        playback = frame.playback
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
/// resolve directly into Swift storage. Only bounded lists of graph indices
/// may cross binding boundaries. Graph replacement invalidates them.
final class ScriptShared {
    private var values: [String: ScriptValue]
    // Scene-local preferences follow the same frame transaction and resource
    // limits as shared values. Neither namespace has disk or host access.
    private var storage: [String: ScriptValue]

    init(_ previous: ScriptShared?) {
        values = previous?.values ?? [:]
        storage = previous?.storage ?? [:]
    }

    func clearLayerHandles() {
        values = values.filter { if case .arguments = $0.value { return false }; return true }
    }

    subscript(_ key: String) -> ScriptValue { values[key] ?? .undefined }

    func stored(_ key: String) -> ScriptValue { storage[key] ?? .undefined }

    func set(_ key: String, _ value: ScriptValue, inStorage: Bool = false) throws {
        let present = inStorage ? storage[key] != nil : values[key] != nil
        guard key.utf8.count <= 256, present || values.count + storage.count < 128 else {
            throw SceneDrawingError.budget("SceneScript shared properties")
        }
        switch value {
        case .arguments(let list) where !inStorage && list.count <= 64:
            for item in list { guard case .layer = item else { throw ScriptValue.invalid } }
            values[key] = value
        case .labels(let list) where !inStorage && list.isEmpty:
            values[key] = value
        case .number, .boolean, .vector, .text, .undefined:
            if inStorage { storage[key] = try value.checked() }
            else { values[key] = try value.checked() }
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

final class ScriptInitialOrigins {
    var pending = Set<Int>()
    var values = [Int: Vector]()
}

struct ScriptFrame {
    let controllers = ScriptControllerFrame()
    let initialOrigins = ScriptInitialOrigins()
    let mediaWrites = ScriptMediaWrites()
    let layerWrites = ScriptLayerWrites()
    let bones = ScriptBoneChanges()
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
    var cursorCaptured = false
    var cursorHits: [Int: ScriptCursor] = [:]
    var layers = ScriptLayers()
    var rewind = false
    var textures = ScriptTextureAnimations()
    var playback = ScriptLayerPlayback()
    var animations = ScriptAnimations()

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
