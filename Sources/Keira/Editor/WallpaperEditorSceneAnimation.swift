import SwiftUI

/// A projection of Wallpaper Engine's exported channel timelines. Keep channels
/// independent and patch only touched keys, including when a key changes time.
struct EditorSceneAnimation: Equatable, Sendable {
    enum Field: String, CaseIterable {
        case origin, scale, angles, alpha
        var label: String {
            switch self {
            case .origin: "Position"
            case .scale: "Scale"
            case .angles: "Rotation"
            case .alpha: "Opacity"
            }
        }
        var width: Int { self == .alpha ? 1 : 3 }
    }

    struct Key: Equatable, Sendable {
        enum Handle: Equatable {
            case linear, smooth, custom(Double, Double)

            init(_ raw: Any?) {
                guard let data = raw as? [String: Any], data["enabled"] as? Bool != false else {
                    self = .linear
                    return
                }
                let x = abs(data["x"] as? Double ?? 0)
                let y = data["y"] as? Double ?? 0
                self = abs(x - 2 / 3) < 0.0001 && y == 0 ? .smooth : .custom(x, y)
            }

            var control: (x: Double, y: Double) {
                switch self {
                case .linear: (0, 0)
                case .smooth: (1 / 3, 0)
                case let .custom(x, y): (x / 2, y)
                }
            }
        }

        var source: Int?
        var frame: Double
        var value: Double
        var step = false
        var front = Handle.linear
        var back = Handle.linear
        var cue: String?
    }

    struct Track: Equatable, Sendable {
        var length = 90.0
        var fps = 30.0
        var mode = "mirror"
        var wrapLoop = false
        var startPaused = false
        var combined = false
        let relative: Bool
        var channels: [[Key]]
        var baseOrigin: CGPoint?

        init(field: Field, opacity: Double = 1) {
            relative = field != .alpha
            // Include *all* transform axes, even zero offsets. An absent
            // channel disables the transform and an empty one zeroes its axis.
            let key = Key(frame: 0, value: relative ? 0 : opacity)
            channels = Array(repeating: [key], count: field.width)
        }

        init?(field: Field, raw: [String: Any]) {
            guard let options = raw["options"] as? [String: Any],
                  let duration = options["length"] as? Double,
                  raw["keyframes"] == nil, options["parent"] == nil,
                  options["events"] == nil || (options["events"] as? [Any])?.isEmpty == true else { return nil }
            length = duration
            fps = options["fps"] as? Double ?? 30
            mode = options["mode"] as? String ?? "loop"
            wrapLoop = options["wraploop"] as? Bool ?? false
            startPaused = options["startpaused"] as? Bool ?? false
            combined = options["keiracombined"] as? Bool == true
            // For transforms, presence alone signals relative mode, even false.
            relative = field == .alpha ? (raw["relative"] as? Bool == true) : raw["relative"] != nil
            channels = []
            var remaining = 4096
            for axis in 0..<field.width {
                guard let entries = raw["c\(axis)"] as? [[String: Any]], entries.count <= remaining else { return nil }
                remaining -= entries.count
                var keys = [Key]()
                for (index, entry) in entries.enumerated() {
                    guard let frame = entry["frame"] as? Double, let value = entry["value"] as? Double else { return nil }
                    keys.append(Key(source: index, frame: frame, value: value, step: entry["step"] as? Bool ?? false,
                                    front: .init(entry["front"]), back: .init(entry["back"]),
                                    cue: entry["keiracue"] as? String))
                }
                channels.append(keys)
            }
            guard valid(field) else { return nil }
        }

        func valid(_ field: Field) -> Bool {
            guard (1...1_000_000).contains(length), fps > 0, fps <= 1000,
                  ["loop", "mirror", "single", "timeofday"].contains(mode),
                  channels.count == field.width, count <= 4096 else { return false }
            for keys in channels {
                var prior = -1.0
                for key in keys {
                    guard (0...length).contains(key.frame), key.frame > prior,
                          (key.cue?.utf8.count ?? 0) <= 128, abs(key.value) <= 16_777_216 else { return false }
                    for handle in [key.front, key.back] {
                        guard (0...1).contains(handle.control.x), abs(handle.control.y) <= 16_777_216 else { return false }
                    }
                    prior = key.frame
                }
            }
            return true
        }

        var count: Int { channels.reduce(0) { $0 + $1.count } }

        /// Match the renderer's exported channel format. Linear segments need
        /// no handles, holds change on the last frame, and Bézier X handles are
        /// measured in half-segment units. An empty axis stays empty.
        func sample(_ keys: [Key], frame: Double) -> Double? {
            guard let first = keys.first, let last = keys.last else { return nil }
            if let exact = keys.first(where: { $0.frame == frame }) { return exact.value }
            let left: Key, right: Key, time: Double, end: Double
            if frame < first.frame || frame > last.frame {
                guard mode == "loop", wrapLoop, keys.count > 1, first.frame + length > last.frame else {
                    return frame < first.frame ? first.value : last.value
                }
                left = last
                right = first
                time = frame < first.frame ? frame + length : frame
                end = first.frame + length
            } else {
                guard let i = keys.firstIndex(where: { $0.frame > frame }), i > 0 else { return last.value }
                left = keys[i - 1]
                right = keys[i]
                end = right.frame
                time = frame
            }
            let start = right.step ? max(left.frame, end - 1) : left.frame
            let fraction = max(0, (time - start) / (end - start))
            if right.step || (left.front == .linear && right.back == .linear) {
                return left.value + fraction * (right.value - left.value)
            }
            let a = left.front.control, b = right.back.control
            func cubic(_ t: Double, _ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double) -> Double {
                let u = 1 - t
                return u*u*u*p0 + 3*u*u*t*p1 + 3*u*t*t*p2 + t*t*t*p3
            }
            var low = 0.0, high = 1.0
            for _ in 0..<24 {
                let t = (low + high) / 2
                if cubic(t, 0, a.x, 1 - b.x, 1) < fraction { low = t } else { high = t }
            }
            return cubic((low + high) / 2, left.value, left.value + a.y, right.value + b.y, right.value)
        }

        enum Curve: String { case linear, smooth, hold, custom }

        func curve(axis: Int, key: Int) -> Curve {
            let keys = channels[axis]
            if keys[key].step { return .hold }
            switch (keys[key - 1].front, keys[key].back) {
            case (.linear, .linear): return .linear
            case (.smooth, .smooth): return .smooth
            default: return .custom
            }
        }

        /// The hold flag belongs to the destination, and tangents are
        /// independently stored on the two endpoints of the segment.
        mutating func setCurve(_ curve: Curve, axis: Int, key: Int) {
            guard curve != .custom else { return }
            channels[axis][key].step = curve == .hold
            guard curve != .hold else { return }
            channels[axis][key - 1].front = curve == .smooth ? .smooth : .linear
            channels[axis][key].back = curve == .smooth ? .smooth : .linear
        }

        func encoded(over raw: [String: Any], original: Track?) -> [String: Any] {
            var result = raw
            var options = raw["options"] as? [String: Any] ?? [:]
            if length != original?.length { options["length"] = length }
            if fps != original?.fps { options["fps"] = fps }
            if mode != original?.mode { options["mode"] = mode }
            if wrapLoop != original?.wrapLoop { options["wraploop"] = wrapLoop }
            if startPaused != original?.startPaused { options["startpaused"] = startPaused }
            if combined != (original?.combined ?? false) { options["keiracombined"] = combined ? true : nil }
            result["options"] = options
            if original == nil, relative { result["relative"] = true }
            for (axis, keys) in channels.enumerated() where keys != original?.channels[axis] {
                let name = "c\(axis)"
                let entries = raw[name] as? [[String: Any]] ?? []
                result[name] = keys.map { key -> [String: Any] in
                    var entry = key.source.flatMap { entries.indices.contains($0) ? entries[$0] : nil } ?? [:]
                    entry["frame"] = key.frame
                    entry["value"] = key.value
                    if key.cue != nil || entry["keiracue"] is String { entry["keiracue"] = key.cue }
                    if key.step || entry["step"] != nil { entry["step"] = key.step }
                    for (name, handle, sign) in [("back", key.back, -1.0), ("front", key.front, 1.0)] {
                        guard Key.Handle(entry[name]) != handle else { continue }
                        var data = entry[name] as? [String: Any] ?? [:]
                        data["enabled"] = handle == .smooth
                        if handle == .smooth { data["x"] = sign * 2 / 3; data["y"] = 0 }
                        entry[name] = data
                    }
                    return entry
                }
            }
            return result
        }
    }

    private(set) var originals = [Field: Track]()
    private(set) var protected = Set<Field>()
    var tracks = [Field: Track]()

    init(object: [String: Any]) {
        for field in Field.allCases {
            guard let wrapper = object[field.rawValue] as? [String: Any] else { continue }
            if let script = wrapper["script"] as? String, !script.isEmpty {
                protected.insert(field)
            } else if let raw = wrapper["animation"], !(raw is NSNull) {
                if let data = raw as? [String: Any], let track = Track(field: field, raw: data) {
                    originals[field] = track
                } else {
                    protected.insert(field)
                }
            }
        }
        tracks = originals
    }

    /// Only the transient preview gets a constant sample. Other properties
    /// retain their animation and all authoring keys stay in the document.
    func preview(_ field: Field, at frame: Double) -> Self? {
        guard let track = tracks[field], track.valid(field), frame.isFinite else { return nil }
        var result = self
        result.tracks[field]?.channels = track.channels.map { keys in
            guard let value = track.sample(keys, frame: min(track.length, max(0, frame))) else { return [] }
            return [Key(frame: 0, value: value)]
        }
        return result
    }

    func apply(to object: inout [String: Any]) throws {
        for field in Field.allCases where originals[field] != tracks[field] {
            guard !protected.contains(field) else { throw EditorFailure("This timeline is controlled by the original Scene.") }
            let name = field.rawValue
            var wrapper = object[name] as? [String: Any] ?? [:]
            if wrapper["value"] == nil {
                let fallback: Any = switch field {
                case .origin: "\(tracks[field]?.baseOrigin?.x ?? 0) \(tracks[field]?.baseOrigin?.y ?? 0) 0"
                case .scale: "1 1 1"
                case .alpha: 1
                default: "0 0 0"
                }
                wrapper["value"] = (object[name] is [String: Any]) ? fallback : object[name] ?? fallback
            }
            if let track = tracks[field] {
                guard track.valid(field) else { throw EditorFailure("Check the timing and values for \(field.label).") }
                let raw = wrapper["animation"] as? [String: Any] ?? [:]
                wrapper["animation"] = track.encoded(over: raw, original: originals[field])
            } else {
                wrapper.removeValue(forKey: "animation")
            }
            object[name] = wrapper
        }
    }
}

struct EditorSceneAnimationInspector: View {
    typealias Field = EditorSceneAnimation.Field
    typealias Track = EditorSceneAnimation.Track
    @Binding var animation: EditorSceneAnimation
    let layer: EditorSceneLayout.Layer
    let onScrub: (EditorSceneLayout.Layer?) -> Void
    @State private var selection: Field?
    @State private var component = 0
    @State private var frame = 0.0
    @State private var scrubbing = false

    private struct Cursor: Equatable {
        let field: Field
        let layer: EditorSceneLayout.Layer
        let frame: Double
    }

    private var fields: [Field] {
        Field.allCases.filter {
            switch $0 {
            case .origin: layer.origin != nil
            case .scale: layer.scale != nil
            case .angles: layer.rotation != nil
            case .alpha: layer.alpha != nil
            }
        }
    }

    var body: some View {
        if let field = selection ?? fields.first(where: { animation.tracks[$0] != nil }) ?? fields.first {
            Section("Animation") {
                Picker("Property", selection: Binding(get: { field }, set: { selection = $0; component = 0; frame = 0 })) {
                    ForEach(fields, id: \.self) {
                        Text($0.label + (animation.tracks[$0] == nil ? "" : " ◆")).tag($0)
                    }
                }
                if let track = animation.tracks[field] {
                    controls(field, track)
                } else if field == .alpha, layer.controls.labels[.alpha] != nil {
                    Text("Turn off the Opacity playback control to animate opacity.")
                        .font(.callout).foregroundStyle(.secondary)
                } else if animation.protected.contains(field) || layer.linkedFields.contains(field.rawValue) ||
                            EditorSceneScripts.Field(rawValue: field.rawValue).flatMap({ layer.scripts.source($0) }) != nil {
                    Text("The original script or custom timeline controls this property.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Button(animation.originals[field] == nil ? "Add Animation" : "Restore Animation", systemImage: "plus") {
                        var track = Track(field: field, opacity: layer.alpha ?? 1)
                        if field == .origin { track.baseOrigin = layer.origin }
                        animation.tracks[field] = animation.originals[field] ?? track
                        frame = 0
                    }
                }
            }
            .onChange(of: scrubbing ? Cursor(field: field, layer: layer, frame: frame) : nil) { _, cursor in
                guard let cursor, let sampled = cursor.layer.animation.preview(cursor.field, at: cursor.frame) else {
                    scrubbing = false
                    onScrub(nil)
                    return
                }
                var pose = cursor.layer
                pose.animation = sampled
                onScrub(pose)
            }
            .onDisappear { if scrubbing { scrubbing = false; onScrub(nil) } }
        }
    }

    @ViewBuilder private func controls(_ field: Field, _ track: Track) -> some View {
        let axis = field == .angles ? 2 : (field == .alpha ? 0 : component)
        let keys = track.channels[axis]
        let cursor = min(frame, track.length)
        let index = keys.firstIndex { $0.frame == cursor }
        let conversion = field == .angles ? layer.angleUnit : 1
        if track.combined {
            Text("Combined timeline · \(track.length.formatted()) frames at \(track.fps.formatted()) FPS")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            Picker("Playback", selection: binding(field, track, \.mode)) {
                Text("Loop").tag("loop")
                Text("Reverse at End").tag("mirror")
                Text("Once").tag("single")
                Text("Time of Day").tag("timeofday")
            }
            TextField("Frames", value: binding(field, track, \.length), format: .number)
            TextField("FPS", value: binding(field, track, \.fps), format: .number)
            if track.mode == "loop" {
                Toggle("Blend Across Loop", isOn: binding(field, track, \.wrapLoop))
            }
            if track.startPaused {
                Toggle("Start Paused", isOn: binding(field, track, \.startPaused))
            }
        }
        Toggle("Preview Frame", isOn: $scrubbing)
            .help("Hold this property at the selected frame while the rest of the Scene plays.")
        if field == .origin || field == .scale {
            Picker("Axis", selection: $component) {
                Text("X").tag(0)
                Text("Y").tag(1)
            }.pickerStyle(.segmented)
        }
        VStack(spacing: 4) {
            HStack {
                Text("Frame \(cursor.formatted())").monospacedDigit()
                Spacer()
                Text("\((cursor / track.fps).formatted(.number.precision(.fractionLength(2)))) s")
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: Binding(get: { cursor }, set: { frame = $0 }), in: 0...track.length, step: 1)
            timeline(keys, track.length, cursor)
            HStack {
                let previous = keys.last { $0.frame < cursor }
                let next = keys.first { $0.frame > cursor }
                Button("Previous Key", systemImage: "backward.end.fill") { frame = previous?.frame ?? 0 }
                    .disabled(previous == nil)
                Button("Next Key", systemImage: "forward.end.fill") { frame = next?.frame ?? 0 }
                    .disabled(next == nil)
                Spacer()
                Button(index == nil ? "Add Key" : "Remove Key", systemImage: index == nil ? "plus.diamond" : "minus.diamond") {
                    var updated = track
                    if let index {
                        updated.channels[axis].remove(at: index)
                    } else {
                        let value = track.sample(keys, frame: cursor) ?? 0
                        let position = keys.firstIndex { $0.frame > cursor } ?? keys.count
                        updated.channels[axis].insert(.init(frame: cursor, value: value), at: position)
                    }
                    animation.tracks[field] = updated
                }.disabled(index == nil ? track.count >= 4096 : keys.count <= 1).labelStyle(.titleAndIcon)
            }.labelStyle(.iconOnly)
        }
        if let index {
            let label = (track.relative ? "Offset" : "Value") + (field == .angles ? " (°)" : "")
            TextField(label, value: Binding(get: { keys[index].value / conversion }, set: { value in
                guard field != .alpha || track.relative || (0...1).contains(value) else { return }
                var updated = track
                updated.channels[axis][index].value = value * conversion
                if updated.valid(field) { animation.tracks[field] = updated }
            }), format: .number.precision(.fractionLength(0...4)))
            TextField("Move to Frame", value: Binding(get: { cursor }, set: { value in
                var updated = track
                updated.channels[axis][index].frame = value
                updated.channels[axis].sort { $0.frame < $1.frame }
                if updated.valid(field) { animation.tracks[field] = updated; frame = value }
            }), format: .number)
            if index > 0 {
                let curve = track.curve(axis: axis, key: index)
                Picker("Into Key", selection: Binding(get: { curve }, set: { value in
                    var updated = track
                    updated.setCurve(value, axis: axis, key: index)
                    animation.tracks[field] = updated
                })) {
                    Text("Linear").tag(Track.Curve.linear)
                    Text("Smooth").tag(Track.Curve.smooth)
                    Text("Hold").tag(Track.Curve.hold)
                    if curve == .custom { Text("Custom").tag(Track.Curve.custom) }
                }
            }
        }
        Button("Remove Animation", role: .destructive) { animation.tracks[field] = nil }
    }

    private func timeline(_ keys: [EditorSceneAnimation.Key], _ length: Double, _ cursor: Double) -> some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 10)
            Canvas { context, size in
                for key in keys {
                    let x = 5 + width * key.frame / length
                    let path = Path(CGRect(x: -3, y: -3, width: 6, height: 6))
                        .applying(CGAffineTransform(translationX: x, y: size.height / 2).rotated(by: .pi / 4))
                    context.fill(path, with: .color(key.frame == cursor ? .accentColor : .secondary))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let target = (drag.location.x - 5) * length / width
                if let nearest = keys.min(by: { abs($0.frame - target) < abs($1.frame - target) }),
                   abs(nearest.frame - target) * width / length < 6 {
                    frame = nearest.frame
                } else {
                    frame = min(length, max(0, target.rounded()))
                }
            })
        }.frame(height: 16).accessibilityHidden(true)
    }

    private func binding<T>(_ field: Field, _ track: Track, _ key: WritableKeyPath<Track, T>) -> Binding<T> {
        Binding(get: { track[keyPath: key] }, set: { value in
            var updated = track
            updated[keyPath: key] = value
            if updated.valid(field) { animation.tracks[field] = updated }
        })
    }
}
