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

    nonisolated init(archive: SceneArchive, objects: [Object], bindings: Bindings,
                     decode: @escaping SoundDecoder = { try AVAudioPlayer(data: $0) }) throws {
        self.decode = decode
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
            if try bindings.scalar(object, "startsilent", 0) != 0 { continue }
            let minimum = try bindings.scalar(object, "mintime", 0)
            let maximum = try bindings.scalar(object, "maxtime", minimum)
            guard (0...86400).contains(minimum), (minimum...86400).contains(maximum) else {
                throw SceneDrawingError.invalid("sound delay")
            }
            let level = try bindings.scalar(object, "volume", 1).clamped(to: 0...1)
            let visible = try bindings.scalar(object, "visible", 1) != 0
            var clips = [SoundClip]()
            let selected = playback == .random ? names : [names[0]]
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
            result.append(SoundLayer(identity: identity, sources: selected, clips: clips,
                                     volume: visible ? level : 0, mode: playback, delay: minimum...maximum))
        }
        layers = result
    }

    /// Carry live playheads, pending random delays and completed one-shots
    /// through an atomic property edit. Never retain a removed layer's player.
    public func adoptPlayback(from previous: SceneSoundtrack) {
        guard self !== previous else { return }
        for layer in layers {
            guard let voice = previous.voices[layer.identity], voice.layer.sources == layer.sources,
                  voice.layer.mode == layer.mode else { continue }
            voice.layer = layer
            voices[layer.identity] = voice
            previous.voices[layer.identity] = nil
        }
        previous.stop()
    }

    /// Called by an active desktop session after its first frame, and whenever
    /// the host changes transport policy. Previews never need to call this.
    public func setPlayback(paused: Bool, muted: Bool, volume: Double, rate: Double) {
        for layer in layers {
            let mix = SoundMix(paused: paused, muted: muted, volume: volume, rate: rate, level: layer.volume)
            if voices[layer.identity] == nil, mix.enabled { voices[layer.identity] = SoundVoice(layer, decode: decode) }
            voices[layer.identity]?.apply(mix)
        }
    }

    public func stop() {
        for voice in voices.values { voice.stop() }
        voices.removeAll()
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
    private var finished = false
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
        let clips = layer.mode == .random ? layer.clips.shuffled() : layer.clips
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
