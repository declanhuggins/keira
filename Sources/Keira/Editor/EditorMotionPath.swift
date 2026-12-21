import SwiftUI

extension EditorLayer {
    /// Catmull-Rom through the position keys. Other channels stay linear.
    /// The Web player uses the same endpoint rules, including closed paths.
    func segment(_ index: Int, fraction t: Double) -> EditorPose {
        let start = keys[index], end = keys[index + 1]
        switch start.curve {
        case .hold: return start.pose
        case .linear: return start.pose.interpolated(to: end.pose, fraction: t)
        case .smooth: return start.pose.interpolated(to: end.pose, fraction: t * t * (3 - 2 * t))
        case .path:
            var result = start.pose.interpolated(to: end.pose, fraction: t)
            let wrap = hasClosedPath
            let prev = keys[index > 0 ? index - 1 : (wrap ? keys.count - 2 : 0)].pose
            let next = keys[index + 2 < keys.count ? index + 2 : (wrap ? 1 : keys.count - 1)].pose
            func position(_ p: Double, _ q: Double, _ r: Double, _ s: Double) -> Double {
                let quadratic = 2 * p - 5 * q + 4 * r - s
                let cubic = 3 * (q - r) + s - p
                let value = q + 0.5 * t * ((r - p) + t * (quadratic + t * cubic))
                return min(EditorPose.xRange.upperBound, max(EditorPose.xRange.lowerBound, value))
            }
            result.x = position(prev.x, start.pose.x, end.pose.x, next.x)
            result.y = position(prev.y, start.pose.y, end.pose.y, next.y)
            return result
        }
    }

    var hasClosedPath: Bool {
        guard keys.count > 3, let first = keys.first, first.pose == keys.last?.pose else { return false }
        return keys.contains { $0.pose.x != first.pose.x || $0.pose.y != first.pose.y }
    }
}

/// Position points are real transform keys, so they remain editable in the
/// timeline. Dragging an existing point preserves its time and other channels.
struct EditorMotionPath {
    var layer: EditorLayer
    var selected: Int?
    var closed: Bool { layer.hasClosedPath }
    var count: Int { layer.keys.count - (closed ? 1 : 0) }

    mutating func move(_ index: Int, to point: CGPoint) {
        guard (0..<count).contains(index) else { return }
        let joins = index == 0 && closed
        for i in joins ? [0, layer.keys.count - 1] : [index] {
            layer.keys[i].pose.x = min(100, max(0, point.x))
            layer.keys[i].pose.y = min(100, max(0, point.y))
        }
        selected = index
    }

    mutating func append(_ point: CGPoint) {
        guard !closed, count < EditorProject.maxKeys else { return }
        var pose = layer.keys.last?.pose ?? layer.pose
        pose.x = min(100, max(0, point.x))
        pose.y = min(100, max(0, point.y))
        layer.keys.append(.init(time: 1, pose: pose, curve: .path))
        selected = layer.keys.count - 1
        distribute()
    }

    var canClose: Bool {
        guard count >= 3, count < EditorProject.maxKeys, let first = layer.keys.first else { return false }
        return layer.keys.contains { $0.pose.x != first.pose.x || $0.pose.y != first.pose.y }
    }

    mutating func toggleLoop() {
        if closed {
            layer.keys.removeLast()
        } else {
            guard canClose else { return }
            layer.keys.append(.init(time: 1, pose: layer.keys[0].pose, curve: .path))
        }
        distribute()
    }

    mutating func remove() {
        guard let selected, (0..<count).contains(selected) else { return }
        let wasClosed = closed
        if wasClosed { layer.keys.removeLast() }
        layer.keys.remove(at: selected)
        self.selected = nil
        if wasClosed && canClose { toggleLoop() } else { distribute() }
    }

    mutating func distribute() {
        let segments = Double(max(1, layer.keys.count - 1))
        for i in layer.keys.indices { layer.keys[i].time = Double(i) / segments }
    }

    mutating func orbit() {
        layer.keys.removeAll()
        for index in 0..<8 {
            let angle = Double(index) * .pi / 4
            append(CGPoint(x: 50 + 33 * cos(angle), y: 50 + 33 * sin(angle)))
        }
        toggleLoop()
        selected = 0
    }
}

struct EditorMotionPathSheet: View {
    let session: EditorSession
    let original: EditorLayer
    @State private var path: EditorMotionPath
    @State private var image: NSImage?
    @State private var dragIndex: Int?
    @Environment(\.dismiss) private var dismiss

    init(session: EditorSession, layer: EditorLayer) {
        self.session = session
        original = layer
        _path = State(initialValue: EditorMotionPath(layer: layer))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Motion Path").font(.title2.bold())
                Text(original.name).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Orbit") { path.orbit() }.help("Replace the track with a closed orbit")
                Button("Clear") { path.layer.keys.removeAll(); path.selected = nil }
                Button("Reset") { path = EditorMotionPath(layer: original) }
            }
            let scene = session.project.scene
            GeometryReader { space in
                let scale = min(space.size.width / CGFloat(scene.width), space.size.height / CGFloat(scene.height))
                canvas.frame(width: CGFloat(scene.width) * scale, height: CGFloat(scene.height) * scale)
                    .position(x: space.size.width / 2, y: space.size.height / 2)
            }.frame(height: 330).background(.black.opacity(0.75))
            HStack {
                Button(path.closed ? "Open Path" : "Close Path") { path.toggleLoop() }
                    .disabled(!path.closed && !path.canClose)
                Button("Space Evenly") { path.distribute() }.disabled(path.count < 2)
                if let index = path.selected, path.layer.keys.indices.contains(index) {
                    Picker("Outgoing", selection: Binding(get: {
                        path.layer.keys.indices.contains(index) ? path.layer.keys[index].curve : .path
                    }, set: { if path.layer.keys.indices.contains(index) { path.layer.keys[index].curve = $0 } })) {
                        ForEach(EditorKeyframe.Curve.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }.fixedSize()
                }
                Spacer()
                Button("Remove Point") { path.remove() }.disabled(path.selected == nil)
            }
            Text("Click to add points to an open path. Drag to reposition. Adding or removing points spaces keys evenly. Applying replaces the transform track.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("\(path.layer.keys.count) keys").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply Path") {
                    guard session.selected == original else { return }
                    session.edit("Edit Motion Path") {
                        if path.layer.keys.isEmpty { $0.pose = original.sample(session.position) }
                        $0.keys = path.layer.keys
                    }
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(path.count == 1 || original.keys == path.layer.keys)
            }
        }.padding(20).frame(width: 690)
        .task {
            if let data = try? await session.getPoster?() { image = NSImage(data: data) }
        }
    }

    private var canvas: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                if let image { Image(nsImage: image).resizable().opacity(0.65) }
                Canvas { context, _ in
                    func screen(_ pose: EditorPose) -> CGPoint {
                        CGPoint(x: pose.x * size.width / 100, y: pose.y * size.height / 100)
                    }
                    let layer = path.layer
                    for i in layer.keys.indices.dropLast() {
                        var line = Path()
                        line.move(to: screen(layer.keys[i].pose))
                        let steps = layer.keys[i].curve == .path ? 18 : 1
                        for k in 1...steps { line.addLine(to: screen(layer.segment(i, fraction: Double(k) / Double(steps)))) }
                        line.addLine(to: screen(layer.keys[i+1].pose))
                        context.stroke(line, with: .color(.black.opacity(0.65)), lineWidth: 4)
                        context.stroke(line, with: .color(.cyan),
                                       style: StrokeStyle(lineWidth: 2, dash: layer.keys[i].curve == .hold ? [4, 4] : []))
                    }
                    for i in 0..<path.count {
                        let p = screen(layer.keys[i].pose)
                        let dot = Path(ellipseIn: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16))
                        context.fill(dot, with: .color(i == path.selected ? .orange : .white))
                        context.draw(Text(String(i+1)).font(.system(size: 9, weight: .bold)).foregroundColor(.black), at: p)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                let point = CGPoint(x: event.location.x * 100 / size.width, y: event.location.y * 100 / size.height)
                if dragIndex == nil {
                    let match = (0..<path.count).reversed().first { i in
                        let pose = path.layer.keys[i].pose
                        return hypot(event.startLocation.x - pose.x * size.width / 100,
                                     event.startLocation.y - pose.y * size.height / 100) <= 11
                    }
                    if let match { path.selected = match; dragIndex = match }
                    else if !path.closed && path.count < EditorProject.maxKeys {
                        path.append(point)
                        dragIndex = path.selected
                    }
                }
                if let dragIndex, event.translation != .zero { path.move(dragIndex, to: point) }
            }.onEnded { _ in dragIndex = nil })
        }
    }
}
