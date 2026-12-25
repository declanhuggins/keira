// SPDX-License-Identifier: MIT

import Foundation

/// Data-only event input. A scene has no access to system players, the
/// network, or the host's media permissions. A nil snapshot means disabled.
public struct SceneMediaState: Equatable, Sendable {
    public enum Playback: Int, Sendable { case stopped, playing, paused }
    let playback: Playback
    let properties: [String: String]
    let duration, position: Double

    // The provider accepts only a fixed RGB palette. Never interpret a
    // script-supplied image name, image payload or network location.
    static let paletteFields = ["primaryColor", "secondaryColor", "tertiaryColor", "textColor", "highContrastColor"]
    static let thumbnailFields = Set(paletteFields + ["hasThumbnail"])
    let palette: [String: Vector]?

    static let emptyProperties = ["title": "", "artist": "", "albumTitle": "", "albumArtist": ""]

    public init(playback: Playback, title: String, artist: String, albumTitle: String = "", albumArtist: String = "",
                duration: Double, position: Double, colors: [UInt32]? = nil) throws {
        let properties = ["title": title, "artist": artist, "albumTitle": albumTitle, "albumArtist": albumArtist]
        guard properties.values.allSatisfy({ $0.utf8.count <= 1024 }),
              duration.isFinite, duration >= 0, position.isFinite, position >= 0 else {
            throw SceneDrawingError.invalid("media snapshot")
        }
        if let colors {
            guard playback != .stopped, colors.count == Self.paletteFields.count,
                  colors.allSatisfy({ $0 <= 0xFFFFFF }) else { throw SceneDrawingError.invalid("media palette") }
            let values = colors.map { Vector(Double($0 >> 16), Double(($0 >> 8) & 255), Double($0 & 255), 0) / 255 }
            palette = Dictionary(uniqueKeysWithValues: zip(Self.paletteFields, values))
        } else {
            palette = nil
        }
        self.playback = playback
        self.properties = properties
        self.duration = duration
        self.position = position
    }
}

/// In-memory handles, attached only after validation. A serialized field
/// cannot construct one. Angles stay in degrees while a program is running.
final class OverlayChannel {
    let layer: Int
    let field: String
    let program: OverlayProgram
    let controls: Object
    let initial: OverlayValue
    var current: OverlayValue
    private let angleScale: Double

    init(layer: Int, field: String, program: OverlayProgram, controls: Object, initial: OverlayValue, angleScale: Double) {
        self.layer = layer
        self.field = field
        self.program = program
        self.controls = controls
        self.initial = initial
        self.current = initial
        self.angleScale = angleScale
    }

    var vector: Vector {
        if case let .vector(v) = current { return v / angleScale }
        return Vector(repeating: current.scalar)
    }
}

/// Compile a multi-layer instrument panel into a controller and property
/// channels. Its private variables stay local. Only keys referenced by
/// consumer programs occupy the 128 shared slots.
final class SceneOverlay {
    typealias Value = OverlayValue
    private struct State {
        var variables = [String: Value]()
        var inside = false
        var pressed = false
    }
    private var channels = [OverlayChannel]()
    private var states = [State]()
    private var shared = [String: Value]()
    private var exports = Set<String>()
    private var seed: UInt64 = 1
    private var lastTime: Double?
    private var lastSize: CGSize?
    private var canHoldFrame = false
    private var lastMedia: SceneMediaState?
    var media: SceneMediaState?
    private var leftDown = false
    private(set) var cursorLayers = Set<Int>()
    private(set) var usesSpectrum = false
    var usesMedia: Bool {
        channels.contains { channel in
            channel.program.functions.keys.contains {
                ["mediaStatusChanged", "mediaPlaybackChanged", "mediaPropertiesChanged", "mediaTimelineChanged"].contains($0)
            }
        }
    }
    private(set) var sounds = [String: Bool]()
    var active: Bool { !channels.isEmpty }

    func consumeSounds() -> [String: Bool] {
        defer { sounds.removeAll(keepingCapacity: true) }
        return sounds
    }

    /// Unsupported graphs keep their validated saved values as a unit.
    /// Never mix a partial set of handlers with another interpreter.
    func prepare(_ objects: [Object], count: Int, bindings: Bindings, exported: Bool) throws -> Bool {
        guard !active, count <= 256 else { return false }
        var cache = [String: OverlayProgram]()
        var result = [OverlayChannel]()
        var exportedNames = Set<String>()
        var controller: Int?
        var cursor = Set<Int>()
        var audio = false
        for (i, layer) in objects.enumerated() {
            for key in ["visible", "origin", "angles", "scale", "alpha", "text", "volume"] {
                guard let binding = layer[key] as? Object, let source = binding["script"] as? String,
                      !source.isEmpty else { continue }
                guard binding.present("animation") == nil else { return false }
                let program: OverlayProgram
                if let previous = cache[source] { program = previous }
                else {
                    program = try OverlayProgram(source)
                    cache[source] = program
                }
                if source.utf8.count > 16_384 {
                    guard controller == nil, key == "visible", program.functions["init"] != nil,
                          program.functions["update"] != nil else { return false }
                    controller = result.count
                } else {
                    exportedNames.formUnion(program.sharedNames)
                }
                if program.functions.keys.contains(where: { $0.hasPrefix("cursor") }) { cursor.insert(i) }
                audio = audio || source.contains("registerAudioBuffers")
                let raw = try bindings.resolved(binding, scriptedTrack: true)
                var factor = 1.0
                let initial: Value
                if key == "text" {
                    guard let text = raw as? String else { return false }
                    initial = try .label(text)
                } else if ["origin", "angles", "scale"].contains(key) {
                    let v = try components(raw, field: key, default: key == "scale" ? .white : .zero, count: 3)
                    if key == "angles", exported, max(abs(v.x), abs(v.y), abs(v.z)) <= 2 * .pi + 0.0001 {
                        factor = 180 / .pi
                    }
                    initial = .vector(v * factor)
                } else {
                    initial = .number(try number(raw, field: key, default: 1))
                }
                result.append(OverlayChannel(layer: i, field: key, program: program,
                                             controls: try bindings.scriptOverrides(binding),
                                             initial: initial, angleScale: factor))
            }
        }
        guard let controller, result.count == count, exportedNames.count <= 128 else { return false }
        // The controller publishes this frame's state even to earlier layers.
        let leader = result.remove(at: controller)
        channels = [leader] + result
        states = Array(repeating: State(), count: count)
        exports = exportedNames
        usesSpectrum = audio
        cursorLayers = cursor
        return true
    }

    func attach(to objects: inout [Object]) {
        for channel in channels {
            guard var binding = objects[channel.layer][channel.field] as? Object else { continue }
            binding["overlay"] = channel
            objects[channel.layer][channel.field] = binding
        }
    }

    func advance(time: Double, date: Date, size: CGSize, pointer: CGPoint?, down: Bool, spectrum: [Float],
                 hits: [Int: ScriptCursor]) throws {
        guard active else { return }
        guard spectrum.isEmpty || (spectrum.count == 128 && spectrum.allSatisfy(\.isFinite)) else {
            throw SceneDrawingError.invalid("SceneScript spectrum")
        }
        // Controllers can retain playlists and ignore empty metadata. A
        // stopped or revoked session must also discard those cached labels.
        let lostMedia = lastMedia != nil && (media == nil ||
            (media?.playback == .stopped && lastMedia?.playback != .stopped))
        let reset = lastTime == nil || time < (lastTime ?? 0) || lostMedia
        let tick = OverlayFrame(time: time, delta: reset ? 0 : time - (lastTime ?? time), date: date,
                                size: size, cursor: pointer, down: down, spectrum: spectrum,
                                shared: reset ? [:] : shared, seed: reset ? 1 : seed)
        do {
            try evaluate(tick, reset: reset, hits: hits)
        } catch SceneDrawingError.budget("SceneScript execution") where tick.budget.missedDeadline &&
                    canHoldFrame && !reset && lastSize == size {
            // A scheduler stall may hold one complete picture. Never commit
            // partial writes, repeat a sound, or hide a step-limit failure.
            sounds.removeAll()
            canHoldFrame = false
            return
        }
        lastTime = time
        lastSize = size
        lastMedia = media
        canHoldFrame = true
        leftDown = tick.down
    }

    private func evaluate(_ tick: OverlayFrame, reset: Bool, hits: [Int: ScriptCursor]) throws {
        var staged = reset ? Array(repeating: State(), count: channels.count) : states
        var output = [Value]()
        var storage = 0
        for (i, channel) in channels.enumerated() {
            let evaluator = OverlayEvaluator(channel.program, globals: staged[i].variables, overrides: channel.controls,
                                              frame: tick, exports: exports)
            var value = reset ? channel.initial : channel.current
            if reset {
                try evaluator.initialize()
                let result = try evaluator.invoke("init", [value])
                if !result.isMissing { value = result }
            }
            if reset || lastMedia != media {
                try evaluator.deliverMedia(media, previous: reset ? nil : lastMedia, initial: reset)
            }
            if cursorLayers.contains(channel.layer) {
                let inside = hits[channel.layer]?.inside == true
                if inside != staged[i].inside {
                    _ = try evaluator.invoke(inside ? "cursorEnter" : "cursorLeave")
                }
                if tick.down && (!leftDown || reset) { staged[i].pressed = inside }
                if !tick.down && leftDown && !reset {
                    if staged[i].pressed && inside { _ = try evaluator.invoke("cursorClick") }
                    staged[i].pressed = false
                }
                staged[i].inside = inside
            }
            let updated = try evaluator.invoke("update", [value])
            if !updated.isMissing { value = updated }
            switch channel.initial {
            case .text: value = try .label(value.string)
            case .vector:
                guard case let .vector(v) = value, (0..<3).allSatisfy({ abs(v[$0]) <= 1e9 }) else {
                    throw SceneDrawingError.invalid("controller transform")
                }
            default:
                guard value.scalar.isFinite else { throw SceneDrawingError.invalid("controller scalar") }
                value = .number(value.scalar.clamped(to: 0...1))
            }
            staged[i].variables = evaluator.globals
            output.append(value)
            storage += try Self.size(of: evaluator.globals)
            guard storage <= 1_048_576 else { throw SceneDrawingError.budget("controller state") }
        }
        guard try Self.size(of: tick.shared) <= 262_144 else { throw SceneDrawingError.budget("controller state") }
        for (channel, value) in zip(channels, output) { channel.current = value }
        states = staged
        shared = tick.shared
        sounds = tick.sounds
        seed = tick.seed
    }

    private static func size(of variables: [String: Value]) throws -> Int {
        var count = 0
        for (key, value) in variables {
            count += key.utf8.count + 32
            switch value {
            case let .list(list): for item in list { count += try item.elementCost() }
            case let .text(text): count += text.utf8.count
            default: break
            }
        }
        return count
    }
}
