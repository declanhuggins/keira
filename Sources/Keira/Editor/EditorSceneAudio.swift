import SwiftUI

/// Sound files stay in the original project. Choosing an existing clip only
/// reorders the authored list. No filesystem access or audio playback here.
struct EditorSceneAudio: Sendable, Equatable {
    enum Mode: String { case loop, single, random }

    var mode: Mode
    var volume: Double
    var startSilent: Bool
    var minDelay: Double
    var maxDelay: Double
    var firstClip = 0
    let names: [String]

    init(object: [String: Any]) {
        func number(_ key: String, fallback: Double, max: Double) -> Double {
            let raw = (object[key] as? [String: Any])?["value"] ?? object[key]
            let value = (raw as? NSNumber)?.doubleValue ?? (raw as? String).flatMap(Double.init)
            guard let value, value.isFinite else { return fallback }
            return min(max, Swift.max(0, value))
        }
        let value = object["playbackmode"] as? String ?? object["mode"] as? String ?? "loop"
        mode = Mode(rawValue: value.lowercased()) ?? .loop
        volume = number("volume", fallback: 1, max: 1)
        startSilent = number("startsilent", fallback: 0, max: 1) > 0
        minDelay = number("mintime", fallback: 0, max: 86400)
        maxDelay = max(minDelay, number("maxtime", fallback: minDelay, max: 86400))
        let clips = object["sound"] as? [String] ?? (object["sound"] as? String).map { [$0] } ?? []
        names = clips.prefix(64).map { String(($0.split(separator: "/").last ?? "").prefix(128)) }
    }

    func apply(to object: inout [String: Any]) throws {
        guard object["sound"] != nil else { return }
        guard (0...1).contains(volume), (0...86400).contains(minDelay),
              (0...86400).contains(maxDelay), minDelay <= maxDelay else {
            throw EditorFailure("Check the sound layer’s volume and delay range.")
        }
        let before = Self(object: object)
        func set(_ key: String, _ value: Any) {
            if var wrapper = object[key] as? [String: Any] {
                wrapper["value"] = value
                object[key] = wrapper
            } else {
                object[key] = value
            }
        }
        if mode != before.mode { object["playbackmode"] = mode.rawValue }
        if volume != before.volume { set("volume", volume) }
        if startSilent != before.startSilent { set("startsilent", startSilent) }
        if minDelay != before.minDelay || maxDelay != before.maxDelay {
            set("mintime", minDelay)
            set("maxtime", maxDelay)
        }
        if firstClip != 0 {
            guard var files = object["sound"] as? [String], before.names.indices.contains(firstClip) else {
                throw EditorFailure("Choose a sound from this layer.")
            }
            let selected = files.remove(at: firstClip)
            files.insert(selected, at: 0)
            object["sound"] = files
        }
    }
}

struct EditorSceneAudioInspector: View {
    @Binding var audio: EditorSceneAudio

    var body: some View {
        Section {
            EditorSliderRow("Volume", value: $audio.volume, in: 0...1, percent: true)
            Picker("Playback", selection: $audio.mode) {
                Text("Loop").tag(EditorSceneAudio.Mode.loop)
                Text("Play Once").tag(EditorSceneAudio.Mode.single)
                Text("Random").tag(EditorSceneAudio.Mode.random)
            }
            if audio.mode == .random {
                delay("Minimum Delay", minimum: true)
                delay("Maximum Delay", minimum: false)
            } else if audio.names.count > 1 {
                Picker("Clip", selection: $audio.firstClip) {
                    ForEach(audio.names.indices, id: \.self) { index in
                        Text(verbatim: audio.names[index]).tag(index)
                    }
                }
            }
            Toggle("Start Silent", isOn: $audio.startSilent)
        } header: {
            Text("Sound")
        } footer: {
            Text(audio.startSilent ? "This layer waits for a playback event." : "The editor preview stays muted.")
        }
    }

    private func delay(_ label: String, minimum: Bool) -> some View {
        let value = Binding<Double>(
            get: { minimum ? audio.minDelay : audio.maxDelay },
            set: { next in
                guard (0...86400).contains(next) else { return }
                var edited = audio
                if minimum {
                    edited.minDelay = next
                    edited.maxDelay = max(edited.maxDelay, next)
                } else {
                    edited.maxDelay = max(edited.minDelay, next)
                }
                audio = edited
            })
        return LabeledContent(label) {
            TextField(label, value: value, format: .number.precision(.fractionLength(0...3)))
                .labelsHidden().multilineTextAlignment(.trailing)
            Text("sec").foregroundStyle(.secondary)
        }
    }
}
