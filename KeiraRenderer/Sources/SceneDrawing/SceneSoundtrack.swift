// SPDX-License-Identifier: MIT

import AVFAudio
import Foundation
import SceneInput

typealias SoundDecoder = @MainActor @Sendable (Data) throws -> AVAudioPlayer

/// Scene sounds are authored assets. They have no microphone, input-tap, or
/// system-audio dependency. Constructing a graph never starts a sound device.
@MainActor
public final class SceneSoundtrack {
    private nonisolated let layers: [SoundLayer]
    private nonisolated let decode: SoundDecoder
    private var voices = [SoundLayer.Identity: SoundVoice]()
    private var requested = [SoundLayer.Identity: Bool]()
    private var mixes = [SoundLayer.Identity: SoundMix]()
    private var levels = [Int: Double]()
    private var policy: (paused: Bool, muted: Bool, volume: Double, rate: Double)?

    nonisolated func startsSilent(_ index: Int) -> Bool {
        layers.first(where: { $0.index == index })?.silent ?? true
    }

    func reportCompletedSounds(_ report: (Int) -> Void) {
        for voice in voices.values where voice.layer.mode == .single && voice.finished {
            report(voice.layer.index)
        }
    }

    nonisolated init(archive: SceneArchive, objects: [Object], bindings: Bindings,
                     volumes: [Int: Track] = [:],
                     decode: @escaping SoundDecoder = { try AVAudioPlayer(data: $0) }) throws {
        self.decode = decode
        let overlay = bindings.overlay?.active == true
        var remaining = 128 * 1024 * 1024
        var streams = 0
        var result = [SoundLayer]()
        for (index, object) in objects.enumerated() {
            guard let source = object["sound"], !(source is NSNull) else { continue }
            guard result.count < 16 else { throw SceneDrawingError.budget("sound layers") }
            // Option selection can move a sound in the filtered object list.
            // Legacy records without IDs never participate in that selection.
            let identity: SoundLayer.Identity
            if let raw = object.present("id") {
                guard let id = Int(exactly: try number(raw, field: "id", default: -1)), id >= 0,
                      !result.contains(where: { $0.identity == .authored(id) }) else {
                    throw SceneDrawingError.invalid("sound layer identifier")
                }
                identity = .authored(id)
            } else {
                identity = .position(index)
            }
            let names: [String]
            if let name = source as? String {
                names = [name]
            } else if let list = source as? [String] {
                names = list
            } else {
                throw SceneDrawingError.invalid("sound files")
            }
            guard (1...64).contains(names.count) else { throw SceneDrawingError.budget("sound files") }
            let mode = try object.text("playbackmode", default: object.text("mode", default: "loop"))
            guard let playback = SoundLayer.Mode(rawValue: mode.lowercased()) else {
                throw SceneDrawingError.unsupported("sound playback mode")
            }
            try object.rejectActive(["spatialization", "spatialized"])
            // A start-silent clip waits for an explicit play event. Transport
            // changes alone must never start it or allocate a voice.
            let silent = try bindings.scalar(object, "startsilent", 0) != 0
            let name = overlay ? try object.text("name") : ""
            if silent && name.isEmpty && !bindings.controlsPlayback { continue }
            let minimum = try bindings.scalar(object, "mintime", 0)
            let maximum = try bindings.scalar(object, "maxtime", minimum)
            guard (0...86400).contains(minimum), (minimum...86400).contains(maximum) else {
                throw SceneDrawingError.invalid("sound delay")
            }
            let level = try (volumes[index]?.at(0).x ?? bindings.scalar(object, "volume", 1)).clamped(to: 0...1)
            let visible = try bindings.scalar(object, "visible", 1) != 0
            var clips = [SoundClip]()
            let selected = playback == .random || !name.isEmpty || bindings.controlsPlayback ? names : [names[0]]
            for path in selected {
                let data: Data
                do {
                    data = try archive.soundData(at: path, remaining: remaining)
                } catch SceneInputError.limitExceeded {
                    // Large clips never enter the in-memory decoder. Reserve
                    // at most one read buffer per stream, and cap open files.
                    guard streams < 16 else { throw SceneDrawingError.budget("audio streams") }
                    let slice = try archive.streamedSound(at: path)
                    clips.append(.stream(slice))
                    streams += 1
                    continue
                } catch SceneInputError.missing where playback == .random {
                    continue
                }
                remaining -= data.count
                clips.append(.memory(data))
            }
            guard !clips.isEmpty else { throw SceneDrawingError.invalid("empty sound playlist") }
            result.append(SoundLayer(identity: identity, index: index, visible: visible,
                                     name: name, silent: silent, sources: selected, clips: clips,
                                     volume: visible ? level : 0, mode: playback, delay: minimum...maximum))
        }
        layers = result
    }

    /// Carry live playheads, pending random delays and completed one-shots
    /// through an atomic property edit. Never retain a removed layer's player.
    public func adoptPlayback(from previous: SceneSoundtrack) {
        guard self !== previous else { return }
        for layer in layers {
            guard let old = previous.layers.first(where: { $0.identity == layer.identity }),
                  old.sources == layer.sources, old.mode == layer.mode, old.name == layer.name,
                  old.silent == layer.silent else { continue }
            requested[layer.identity] = previous.requested[layer.identity]
            guard let voice = previous.voices[layer.identity] else { continue }
            voice.layer = layer
            voices[layer.identity] = voice
            previous.voices[layer.identity] = nil
        }
        previous.stop()
    }

    /// Called by an active desktop session after its first frame, and whenever
    /// the host changes transport policy. Previews never need to call this.
    public func setPlayback(paused: Bool, muted: Bool, volume: Double, rate: Double) {
        policy = (paused, muted, volume, rate)
        for layer in layers {
            updateMix(layer)
            refresh(layer)
        }
    }

    private func updateMix(_ layer: SoundLayer) {
        guard let policy else { return }
        mixes[layer.identity] = SoundMix(paused: policy.paused, muted: policy.muted, volume: policy.volume,
                                         rate: policy.rate, level: layer.visible ? levels[layer.index] ?? layer.volume : 0)
    }

    /// Ordinary scripts refer to validated graph indices, so duplicate
    /// layer names cannot trigger another clip.
    func apply(_ actions: [Int: ScriptSoundAction], levels: [Int: Double]) {
        guard !actions.isEmpty || self.levels != levels else { return }
        self.levels = levels
        for layer in layers {
            updateMix(layer)
            let id = layer.identity
            switch actions[layer.index] {
            case .pause:
                requested[id] = false
                voices[id]?.apply(SoundMix(paused: true, muted: true, volume: 0, rate: 1, level: 0))
            case .stop:
                requested[id] = false
                voices.removeValue(forKey: id)?.stop()
            case .play:
                let resume = requested[id] == false
                requested[id] = true
                if !resume, let voice = voices[id], layer.mode != .random,
                   mixes[id]?.enabled == true, !voice.restart() {
                    voices.removeValue(forKey: id)?.stop()
                }
                refresh(layer)
            case nil: refresh(layer)
            }
        }
    }

    /// Only validated overlay layers have a command name. Commands may arrive
    /// before the host grants playback or while it is muted or paused.
    public func apply(_ commands: [String: Bool]) {
        guard !commands.isEmpty else { return }
        for layer in layers where !layer.name.isEmpty {
            guard let play = commands[layer.name] else { continue }
            requested[layer.identity] = play
            if !play {
                voices.removeValue(forKey: layer.identity)?.stop()
                continue
            }
            if let voice = voices[layer.identity] {
                guard layer.mode != .random, mixes[layer.identity]?.enabled == true else { continue }
                if voice.restart() { continue }
                voices.removeValue(forKey: layer.identity)?.stop()
            }
            refresh(layer)
        }
    }

    private func refresh(_ layer: SoundLayer) {
        guard requested[layer.identity] ?? !layer.silent, let mix = mixes[layer.identity] else { return }
        if voices[layer.identity] == nil, mix.enabled { voices[layer.identity] = SoundVoice(layer, decode: decode) }
        voices[layer.identity]?.apply(mix)
    }

    public func stop() {
        for voice in voices.values { voice.stop() }
        voices.removeAll()
        requested.removeAll()
        mixes.removeAll()
        policy = nil
        levels.removeAll()
    }
}

struct SoundMix {
    let enabled: Bool
    let volume: Float
    let rate: Float

    init(paused: Bool, muted: Bool, volume: Double, rate: Double, level: Double) {
        let gain = volume.isFinite && level.isFinite ? volume.clamped(to: 0...1) * level.clamped(to: 0...1) : 0
        enabled = !paused && !muted && rate.isFinite && rate > 0 && gain > 0
        self.volume = enabled ? Float(gain) : 0
        self.rate = rate.isFinite ? Float(rate.clamped(to: 0.5...2)) : 1
    }
}

private enum SoundClip: Sendable {
    case memory(Data)
    case stream(SceneAudioSlice)
}

private struct SoundLayer: Sendable {
    enum Mode: String, Sendable { case loop, single, random }
    enum Identity: Hashable, Sendable { case authored(Int), position(Int) }
    let identity: Identity
    let index: Int
    let visible: Bool
    let name: String
    let silent: Bool
    let sources: [String]
    let clips: [SoundClip]
    let volume: Double
    let mode: Mode
    let delay: ClosedRange<Double>
}

@MainActor
private final class SoundVoice: NSObject, AVAudioPlayerDelegate {
    var layer: SoundLayer
    private let decode: SoundDecoder
    private var player: AVAudioPlayer?
    private var stream: StreamedSound?
    private(set) var finished = false
    private var mix: SoundMix?
    private var wait: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?
    private var remaining: Duration?

    init(_ layer: SoundLayer, decode: @escaping SoundDecoder) {
        self.layer = layer
        self.decode = decode
    }

    deinit { wait?.cancel() }

    func stop() {
        finished = true
        stream?.stop()
        stream = nil
        player?.stop()
        player = nil
        wait?.cancel()
        wait = nil
    }

    /// Repeated play events on the same active clip restart its playhead.
    /// Completed one-shots and multiple-choice playlists need a fresh voice.
    func restart() -> Bool {
        guard !finished, layer.clips.count == 1 else { return false }
        if let stream { stream.rewind(); return true }
        if let player { player.currentTime = 0; return true }
        return false
    }

    func apply(_ value: SoundMix) {
        guard !finished else { return }
        let wasPlaying = mix?.enabled == true
        mix = value
        if let stream { stream.apply(value); return }
        guard value.enabled else {
            player?.pause()
            if let deadline {
                remaining = max(.zero, ContinuousClock.now.duration(to: deadline))
                self.deadline = nil
                wait?.cancel()
                wait = nil
            }
            return
        }
        if let rest = remaining {
            schedule(after: rest)
            return
        }
        guard wait == nil else { return }
        if let player {
            player.volume = value.volume
            player.rate = value.rate
            if !wasPlaying { player.play() }
            return
        }
        let clips = layer.clips.count > 1 ? layer.clips.shuffled() : layer.clips
        for clip in clips {
            if case let .stream(bytes) = clip {
                let next = StreamedSound(bytes) { [weak self] sound, success in
                    guard let self, sound === self.stream, let mix = self.mix else { return }
                    if success && self.layer.mode == .loop {
                        sound.rewind()
                        sound.apply(mix)
                    } else {
                        self.stream = nil
                        sound.stop()
                        self.completed(success)
                    }
                }
                stream = next
                next.apply(value)
                return
            }
            guard case let .memory(data) = clip, let next = try? decode(data), next.duration.isFinite,
                  (0.001...86_400).contains(next.duration) else { continue }
            next.delegate = self
            next.numberOfLoops = layer.mode == .loop ? -1 : 0
            next.enableRate = true
            next.rate = value.rate
            next.volume = value.volume
            if next.play() {
                player = next
                return
            }
        }
        finished = true
    }

    private func schedule(after delay: Duration) {
        remaining = nil
        deadline = ContinuousClock.now.advanced(by: delay)
        wait = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self, let mix else { return }
            wait = nil
            deadline = nil
            apply(mix)
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        DispatchQueue.main.async { [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == id else { return }
            self.player = nil
            self.completed(flag)
        }
    }

    private func completed(_ success: Bool) {
        guard success, layer.mode == .random else {
            finished = true
            return
        }
        let delay = Duration.seconds(Double.random(in: layer.delay))
        if mix?.enabled == true { schedule(after: delay) } else { remaining = delay }
    }
}
