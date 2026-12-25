// SPDX-License-Identifier: MIT

import Foundation

struct ScriptAnimationMarker: Equatable {
    let frame: Double
    let name: String

    init?(frame: Double, label: String, duration: Int) {
        guard (0...Double(duration)).contains(frame), label.utf8.count <= 4096,
              let record = try? JSONSerialization.jsonObject(with: Data(label.utf8)) as? Object,
              let name = record["name"] as? String, !name.isEmpty, name.utf8.count <= 256 else { return nil }
        self.frame = frame
        self.name = name
    }
}

struct ScriptTimelineKey: Hashable {
    let layer: Int
    let name: String
}

struct ScriptTimelineClock {
    var offset = 0.0
    var start: Double?

    func time(_ now: Double) -> Double { offset + max(0, now - (start ?? now)) }
}

/// Immutable graph registrations. Mutable playback clocks are part of
/// ScriptLayerPlayback and writes are committed with the rest of a tick.
final class ScriptAnimations {
    private struct Key {
        let marker: ScriptAnimationMarker
        let first: Double
        let period: Double?
        let visible: Track
        let blend: Track
    }

    private struct Target {
        let track: Track
        let channel: ScriptLayerChannel
    }

    var requestsTimelines = false
    var listeners = Set<Int>()
    private var markers = [Int: [Key]]()
    private var targets = [ScriptTimelineKey: Target]()

    func register(_ clip: PuppetClip, layer: Int, rate: Track, visible: Track, blend: Track) throws {
        guard rate.isConstant, rate.at(0).x > 0 else { return }
        let speed = clip.fps * rate.at(0).x
        let duration = Double(clip.duration) / speed
        guard speed.isFinite, duration.isFinite, duration > 0 else { return }
        let period = clip.mode == .single ? nil : duration * (clip.mode == .mirror ? 2 : 1)
        for marker in clip.markers {
            let first = marker.frame / speed
            var times = [first]
            if clip.mode == .mirror, first > 0, first < duration { times.append(2 * duration - first) }
            for time in times {
                guard markers[layer, default: []].count < 512 else {
                    throw SceneDrawingError.budget("SceneScript animation markers")
                }
                markers[layer, default: []].append(Key(marker: marker, first: time, period: period,
                                                       visible: visible, blend: blend))
            }
        }
    }

    /// Process crossings in chronological order, including frame zero on
    /// initialization. Never iterate through every missed puppet frame.
    func events(layer: Int, after previous: Double?, frame: ScriptFrame) throws -> [(Double, ScriptAnimationMarker)] {
        var result = [(Double, ScriptAnimationMarker)]()
        for key in markers[layer] ?? [] {
            try frame.budget.step()
            var next = key.first
            if let previous, next <= previous {
                guard let period = key.period else { continue }
                next += (floor((previous - next) / period) + 1) * period
            }
            while next <= frame.time {
                try frame.budget.step()
                if next > (previous ?? -1), key.visible.at(next).x != 0, key.blend.at(next).x > 0 {
                    guard result.count < 64 else { throw SceneDrawingError.budget("SceneScript animation events") }
                    result.append((next, key.marker))
                }
                guard let period = key.period, next + period > next else { break }
                next += period
            }
        }
        return result.sorted { $0.0 < $1.0 }
    }

    func register(_ track: Track, channel: ScriptLayerChannel, key: ScriptTimelineKey) throws {
        guard key.name.utf8.count <= 256, targets.count < 512 else {
            throw SceneDrawingError.budget("SceneScript named timelines")
        }
        if targets[key] == nil { targets[key] = Target(track: track, channel: channel) }
    }

    func lookup(_ key: ScriptTimelineKey) -> ScriptValue {
        targets[key] == nil ? .undefined : .layerTimeline(key)
    }

    private func publish(_ clock: ScriptTimelineClock, target: Target, frame: ScriptFrame) throws {
        let value = target.track.at(clock.time(frame.time), playing: true)
        try frame.layerWrites.set(target.channel, value: .vector(value, target.channel.width), unitScale: 1)
    }

    func sample(_ frame: ScriptFrame) throws {
        for (key, clock) in frame.playback.timelines {
            try frame.budget.step()
            if let target = targets[key] { try publish(clock, target: target, frame: frame) }
        }
    }

    func update(_ key: ScriptTimelineKey, method: SceneScriptProgram.Method, frame: ScriptFrame,
                at time: Double) throws -> ScriptValue {
        guard let target = targets[key] else { throw ScriptValue.invalid }
        var clock = frame.playback.timelines[key] ?? ScriptTimelineClock(start: target.track.startPaused ? nil : 0)
        switch method {
        case .play:
            if clock.start != nil { clock.offset = 0 }
            clock.start = time
        case .stop: clock = ScriptTimelineClock()
        case .pause: clock = ScriptTimelineClock(offset: clock.time(time))
        case .isPlaying:
            return .boolean(clock.start != nil && clock.time(time) < (target.track.singleDuration ?? .infinity))
        default: throw ScriptValue.invalid
        }
        frame.playback.timelines[key] = clock
        try publish(clock, target: target, frame: frame)
        return .undefined
    }
}
