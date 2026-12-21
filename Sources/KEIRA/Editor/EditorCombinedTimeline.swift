import SwiftUI

/// Compile shared timing to the ordinary synchronized channel tracks understood
/// by the renderer. A named cue is a held key, so playback does not depend on a
/// script, a custom event dispatcher or editor metadata.
struct EditorCombinedTimeline {
    typealias Layer = EditorSceneLayout.Layer
    typealias Field = EditorSceneAnimation.Field
    typealias Track = EditorSceneAnimation.Track
    typealias Key = EditorSceneAnimation.Key

    struct Row: Hashable, Identifiable {
        let index: Int
        let field: Field
        var id: Self { self }
    }

    struct Timing: Equatable {
        var length = 90.0
        var fps = 30.0
        var mode = "loop"
        var wrapLoop = false

        init(_ track: Track? = nil) {
            if let track {
                length = track.length
                fps = track.fps
                mode = track.mode
                wrapLoop = track.wrapLoop
            }
        }

        func applying(to track: Track, field: Field) throws -> Track {
            var next = track
            if next.length != length {
                for axis in next.channels.indices {
                    for i in next.channels[axis].indices {
                        let key = next.channels[axis][i]
                        next.channels[axis][i].frame = (key.frame / next.length) * length
                    }
                }
            }
            next.length = length
            next.fps = fps
            next.mode = mode
            next.wrapLoop = wrapLoop
            next.startPaused = false
            next.combined = true
            guard next.valid(field) else {
                throw EditorFailure("Use 1–1,000,000 frames, up to 1,000 FPS and distinct key times.")
            }
            return next
        }
    }

    let original: [Layer]
    private(set) var layers: [Layer]
    private(set) var timing: Timing
    let locked: Set<Int>

    init(layers: [Layer], locked: Set<Int> = []) {
        original = layers
        self.layers = layers
        self.locked = locked
        let tracks = layers.flatMap { layer in Field.allCases.compactMap { layer.animation.tracks[$0] } }
        timing = Timing(tracks.first(where: \.combined) ?? tracks.first)
    }

    var rows: [Row] {
        layers.indices.flatMap { index in
            Field.allCases.compactMap { field in
                layers[index].animation.tracks[field]?.combined == true ? Row(index: index, field: field) : nil
            }
        }
    }

    func editable(_ row: Row) -> Bool {
        guard layers.indices.contains(row.index) else { return false }
        let layer = layers[row.index]
        guard !locked.contains(layer.id), !layer.animation.protected.contains(row.field),
              !layer.linkedFields.contains(row.field.rawValue),
              let target = EditorSceneScripts.Field(rawValue: row.field.rawValue),
              layer.scripts.source(target) == nil, target.fallback(layer) != nil,
              row.field != .alpha || layer.controls.labels[.alpha] == nil else { return false }
        return true
    }

    mutating func join(_ row: Row) throws {
        guard editable(row) else { throw EditorFailure("This property is locked or controlled by another binding.") }
        let layer = layers[row.index]
        var track = layer.animation.tracks[row.field] ?? Track(field: row.field, opacity: layer.alpha ?? 1)
        if row.field == .origin { track.baseOrigin = layer.origin }
        layers[row.index].animation.tracks[row.field] = try timing.applying(to: track, field: row.field)
    }

    mutating func detach(_ row: Row) {
        guard editable(row) else { return }
        layers[row.index].animation.tracks[row.field]?.combined = false
    }

    mutating func retime(_ value: Timing) throws {
        var result = layers
        for row in rows {
            guard editable(row), let track = layers[row.index].animation.tracks[row.field] else {
                throw EditorFailure("Unlock all participating layers before changing shared timing.")
            }
            result[row.index].animation.tracks[row.field] = try value.applying(to: track, field: row.field)
        }
        timing = value
        layers = result
    }

    mutating func setKey(_ row: Row, axis: Int, at frame: Double, value: Double?, cue: String? = nil) throws {
        guard editable(row), var track = layers[row.index].animation.tracks[row.field],
              track.combined, track.channels.indices.contains(axis) else {
            throw EditorFailure("Select an unlocked track.")
        }
        var keys = track.channels[axis]
        let existing = keys.firstIndex { $0.frame == frame }
        if let value {
            guard row.field != .alpha || track.relative || (0...1).contains(value) else {
                throw EditorFailure("Opacity must be between zero and one.")
            }
            var key = existing.map { keys[$0] } ?? Key(frame: frame, value: value)
            key.value = value
            let name = cue?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let name, !name.isEmpty {
                guard name.utf8.count <= 128, !name.utf8.contains(0) else { throw EditorFailure("Shorten the cue name.") }
                key.cue = name
                key.step = true
            } else if key.cue != nil {
                key.cue = nil
                key.step = false
            }
            if let existing { keys[existing] = key }
            else { keys.insert(key, at: keys.firstIndex { $0.frame > frame } ?? keys.count) }
        } else if let existing, keys.count > 1 {
            keys.remove(at: existing)
        } else { throw EditorFailure("Each channel needs at least one key.") }
        track.channels[axis] = keys
        guard track.valid(row.field) else { throw EditorFailure("Check the frame, value and 4,096 key limit.") }
        layers[row.index].animation.tracks[row.field] = track
    }

    func sampled(at frame: Double) -> [Layer] {
        var result = layers
        for row in rows {
            if let pose = result[row.index].animation.preview(row.field, at: frame) {
                result[row.index].animation = pose
            }
        }
        return result
    }
}

struct EditorCombinedTimelineButton: View {
    let state: PackedSceneSession
    @State private var open = false

    var body: some View {
        Button("Combined Timeline…", systemImage: "timeline.selection") { open = true }
            .sheet(isPresented: $open) {
                TimelineSheet(state: state, model: EditorCombinedTimeline(layers: state.layers, locked: state.lockedIDs))
            }
    }
}

private struct TimelineSheet: View {
    typealias Timeline = EditorCombinedTimeline
    typealias Row = Timeline.Row
    typealias Field = Timeline.Field
    let state: PackedSceneSession
    @State var model: Timeline
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Row?
    @State private var addLayer = 0
    @State private var frame = 0.0
    @State private var axis = 0
    @State private var value = 0.0
    @State private var cue = ""
    @State private var issue = ""
    @State private var scrub = false

    var body: some View {
        let rows = model.rows
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Combined Timeline").font(.title2.bold())
                Spacer()
                Picker("Layer", selection: $addLayer) {
                    ForEach(model.layers.indices, id: \.self) { i in
                        Text(model.layers[i].name).tag(i)
                    }
                }.frame(width: 230)
                Menu("Link Property") {
                    ForEach(Field.allCases, id: \.self) { field in
                        let row = Row(index: addLayer, field: field)
                        Button(field.label) {
                            edit { try model.join(row); select(row) }
                        }.disabled(!model.editable(row) || rows.contains(row))
                    }
                }.fixedSize()
            }
            Text("Linked properties start together. Changing duration stretches all linked keys. Unlinking keeps the animation.")
                .font(.callout).foregroundStyle(.secondary)
            timing.disabled(rows.isEmpty)
            Divider()
            if rows.isEmpty {
                ContentUnavailableView("Link a Property", systemImage: "diamond",
                                       description: Text("Choose a layer and link its position, scale, rotation or opacity."))
            } else {
                HStack {
                    Text("Frame")
                    TextField("Frame", value: Binding(get: { frame }, set: { seek($0) }), format: .number).labelsHidden().frame(width: 88)
                    Slider(value: Binding(get: { frame }, set: { seek($0.rounded()) }), in: 0...model.timing.length)
                    Text("\((frame/model.timing.fps).formatted(.number.precision(.fractionLength(2)))) s")
                        .monospacedDigit().frame(width: 82)
                    Toggle("Preview", isOn: $scrub).onChange(of: scrub) { refresh() }
                }
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { row in trackRow(row) }
                    }
                }
                Divider()
                if let selected, let track = model.layers[selected.index].animation.tracks[selected.field] {
                    keys(selected, track: track).disabled(!model.editable(selected))
                }
            }
            HStack {
                Text(issue).foregroundStyle(.red)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    guard state.layers == model.original, state.lockedIDs == model.locked else {
                        issue = "The Scene changed. Reopen the timeline."
                        return
                    }
                    state.applyTimeline(model.layers)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(model.layers == model.original)
            }
        }
        .padding(18).frame(width: 790, height: 510)
        .onAppear {
            addLayer = model.layers.firstIndex { $0.id == state.selection } ?? 0
            if let row = rows.first { select(row) }
        }
        .onDisappear { if scrub { state.preview.request(state.layers) } }
    }

    private var timing: some View {
        HStack {
            Text("Frames")
            TextField("Frames", value: binding(\.length), format: .number).labelsHidden().frame(width: 86)
            Text("FPS")
            TextField("FPS", value: binding(\.fps), format: .number).labelsHidden().frame(width: 54)
            Picker("Playback", selection: binding(\.mode)) {
                Text("Loop").tag("loop")
                Text("Reverse at End").tag("mirror")
                Text("Once").tag("single")
                Text("Time of Day").tag("timeofday")
            }
            Toggle("Blend Across Loop", isOn: binding(\.wrapLoop)).disabled(model.timing.mode != "loop")
        }
    }

    private func binding<T>(_ path: WritableKeyPath<Timeline.Timing, T>) -> Binding<T> {
        Binding(get: { model.timing[keyPath: path] }, set: { next in
            edit {
                var timing = model.timing
                timing[keyPath: path] = next
                let position = frame / timing.length
                try model.retime(timing)
                seek(position * timing.length)
            }
        })
    }

    private func trackRow(_ row: Row) -> some View {
        let layer = model.layers[row.index]
        let track = layer.animation.tracks[row.field]
        return HStack {
            Button {
                select(row)
            } label: {
                Text("\(layer.name) · \(row.field.label)").lineLimit(1).frame(width: 184, alignment: .leading)
            }.buttonStyle(.plain)
            Canvas { context, size in
                guard let track else { return }
                let span = size.width - 10
                for (axis, keys) in track.channels.enumerated() {
                    let y = size.height * (Double(axis) + 0.5) / Double(track.channels.count)
                    for key in keys {
                        let x = 5 + span * key.frame / track.length
                        let point = CGRect(x: x - 3, y: y - 3, width: 6, height: 6)
                        context.fill(Path(ellipseIn: point), with: .color(key.cue == nil ? .primary : .orange))
                    }
                }
                context.fill(Path(CGRect(x: 5 + span * frame / track.length, y: 0, width: 1, height: size.height)),
                             with: .color(.accentColor))
            }
            .frame(height: 32).background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            .overlay {
                GeometryReader { geo in
                    Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                        if selected != row { select(row) }
                        let position = (drag.location.x - 5) / max(1, geo.size.width - 10)
                        seek((position * model.timing.length).rounded())
                    })
                }
            }
            Button("Unlink", systemImage: "link.badge.plus") {
                model.detach(row)
                selected = nil
                if let first = model.rows.first { select(first) }
                refresh()
            }.disabled(!model.editable(row)).labelStyle(.titleOnly)
        }
        .padding(5).background(selected == row ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder private func keys(_ row: Row, track: Timeline.Track) -> some View {
        let channel = track.channels[axis]
        let key = channel.first { $0.frame == frame }
        let before = channel.last { $0.frame < frame }
        let after = channel.first { $0.frame > frame }
        HStack {
            if row.field == .origin || row.field == .scale {
                Picker("Axis", selection: Binding(get: { axis }, set: { axis = $0; sync() })) {
                    Text("X").tag(0)
                    Text("Y").tag(1)
                }.pickerStyle(.segmented).frame(width: 120)
            }
            Group {
                Button("Previous Key", systemImage: "backward.end.fill") { seek(before?.frame ?? 0) }.disabled(before == nil)
                Button("Next Key", systemImage: "forward.end.fill") { seek(after?.frame ?? 0) }.disabled(after == nil)
            }.labelStyle(.iconOnly)
            let title = row.field == .angles ? "Degrees" : (track.relative ? "Offset" : "Value")
            Text(title)
            TextField(title, value: $value, format: .number.precision(.fractionLength(0...5))).labelsHidden().frame(width: 98)
            TextField("Optional cue name", text: $cue)
            Button(key == nil ? "Add Key" : "Set Key") {
                edit { try model.setKey(row, axis: axis, at: frame, value: value * conversion(row), cue: cue) }
            }
            Button("Remove Key", systemImage: "minus.diamond") {
                edit { try model.setKey(row, axis: axis, at: frame, value: nil) }
            }.disabled(key == nil || channel.count <= 1).labelStyle(.iconOnly)
        }
        Text("Name a key to hold the previous value until this frame. Orange dots mark named cues.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func conversion(_ row: Row) -> Double {
        row.field == .angles ? model.layers[row.index].angleUnit : 1
    }

    private func select(_ row: Row) {
        selected = row
        axis = row.field == .angles ? 2 : 0
        sync()
    }

    private func seek(_ position: Double) {
        frame = min(model.timing.length, max(0, position))
        sync()
        if scrub { refresh() }
    }

    private func sync() {
        guard let selected, let track = model.layers[selected.index].animation.tracks[selected.field] else { return }
        let channel = track.channels[axis]
        value = (track.sample(channel, frame: frame) ?? 0) / conversion(selected)
        cue = channel.first(where: { $0.frame == frame })?.cue ?? ""
    }

    private func edit(_ action: () throws -> Void) {
        do {
            try action()
            issue = ""
            sync()
            if scrub { refresh() }
        } catch { issue = error.localizedDescription }
    }

    private func refresh() {
        state.preview.request(scrub ? model.sampled(at: frame) : state.layers)
    }
}
