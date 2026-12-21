import SwiftUI

/// Store cubic knots in layer-local, bottom-left Scene coordinates. Leave
/// imported animated knots, hand-authored tangents and unknown data opaque.
struct EditorSceneRoute: Sendable, Equatable {
    typealias Object = [String: Any]
    var points: [CGPoint]
    var closed = true
    var smooth = true

    init(size: CGSize) {
        points = [CGPoint(x: -size.width * 0.32, y: 0), CGPoint(x: 0, y: size.height * 0.32),
                  CGPoint(x: size.width * 0.32, y: 0), CGPoint(x: 0, y: -size.height * 0.32)]
    }

    init?(_ layer: Object) {
        guard let path = layer["path"] as? Object, let closed = path["closed"] as? Bool,
              let knots = path["points"] as? [Object], (2...256).contains(knots.count) else { return nil }
        self.closed = closed
        smooth = knots[0]["handles"] as? String == "auto"
        points = knots.compactMap { knot in
            guard let source = knot["position"] as? String else { return nil }
            let v = source.split(separator: " ").compactMap { Double($0) }
            guard v.count == 3 else { return nil }
            return CGPoint(x: v[0], y: v[1])
        }
        guard points.count == knots.count, let encoded = try? encoded(),
              (encoded as NSDictionary).isEqual(to: path) else { return nil }
    }

    func encoded() throws -> Object {
        guard (2...256).contains(points.count),
              points.allSatisfy({ abs($0.x) <= 16_777_216 && abs($0.y) <= 16_777_216 }) else {
            throw EditorFailure("A path needs 2 to 256 finite points.")
        }
        let values = points.map { p in
            var knot = ["position": "\(p.x) \(p.y) 0"]
            if smooth { knot["handles"] = "auto" }
            return knot
        }
        return ["points": values, "closed": closed]
    }
}

struct EditorPathMotion: Equatable, Sendable {
    typealias Object = [String: Any]
    var initial: CGPoint
    var align = false
    var frames = 180
    var mode = "loop"

    init(initial: CGPoint) { self.initial = initial }

    /// Only touch complete, editor-owned tracks. An unexpected extra key
    /// might be an existing script or user binding.
    init?(_ object: Object) {
        guard let pair = object["keiraPathOrigin"] as? [Double], pair.count == 2,
              let align = object["pathalign"] as? Bool, object["pathfollow"] as? Bool == true,
              object["parent"] is Int, object["followpath"] == nil,
              let progress = object["pathprogress"] as? Object, let animation = progress["animation"] as? Object,
              let frames = animation["frames"] as? Int, let mode = animation["mode"] as? String else { return nil }
        self.init(initial: CGPoint(x: pair[0], y: pair[1]))
        self.align = align
        self.frames = frames
        self.mode = mode
        guard valid, (track as NSDictionary).isEqual(to: progress) else { return nil }
    }

    static func supports(_ object: Object) -> Bool {
        ["parent", "path", "pathprogress", "followpath", "pathfollow", "pathalign", "keiraPathOrigin"].allSatisfy {
            object[$0] == nil
        } && !(object["origin"] is Object)
    }

    private var valid: Bool {
        (3...108_000).contains(frames) && ["loop","single","mirror"].contains(mode)
            && abs(initial.x) <= 16_777_216 && abs(initial.y) <= 16_777_216
    }

    var track: Object {
        let keys = [["frame": 0, "value": 0], ["frame": frames, "value": 1]]
        let animation: Object = ["fps": 30, "frames": frames, "mode": mode, "keyframes": keys]
        return ["value": 0, "animation": animation]
    }

    static func write(_ layer: EditorSceneLayout.Layer, into raw: inout Object) throws {
        if let motion = layer.following {
            guard let parent = layer.parentID, layer.child, motion.valid else {
                throw EditorFailure("Select a valid path and playback time.")
            }
            raw["parent"] = parent
            raw["pathfollow"] = true
            raw["pathalign"] = motion.align
            raw["pathprogress"] = motion.track
            raw["keiraPathOrigin"] = [motion.initial.x, motion.initial.y]
        } else {
            for key in ["parent","pathfollow","pathalign","pathprogress","keiraPathOrigin"] {
                raw.removeValue(forKey: key)
            }
        }
    }
}

extension EditorSceneLayout {
    func newRoute(id: Int, objectID: Int) -> Layer {
        let raw: [String: Any] = [:]
        return Layer(id: id, name: "Path", sourceIndex: nil, objectID: objectID,
                     parentID: nil, kind: "path", dimensions: nil, linkedFields: [], angleUnit: angleUnit,
                     rotation: 0, pointSize: nil, brightness: nil, effects: EditorSceneEffects(object: raw),
                     textStyle: EditorSceneTextStyle(object: raw), audio: EditorSceneAudio(object: raw),
                     particles: EditorSceneParticles(object: raw), animation: EditorSceneAnimation(object: raw),
                     child: false, origin: CGPoint(x: size.width / 2, y: size.height / 2), scale: CGPoint(x: 1, y: 1),
                     visible: true, alpha: nil, text: nil, route: EditorSceneRoute(size: size))
    }
}

extension EditorSceneLayout.Layer {
    mutating func follow(_ parent: Int?) {
        if let parent, let origin {
            if following == nil {
                following = EditorPathMotion(initial: origin)
                self.origin = .zero
            }
            child = true
            parentID = parent
        } else if let following {
            origin = following.initial
            parentID = nil
            child = false
            self.following = nil
            allowsPath = true
        }
    }
}

struct EditorSceneRouteInspector: View {
    let state: PackedSceneSession
    let layer: EditorSceneLayout.Layer
    @State private var editing = false

    var body: some View {
        if let route = layer.route {
            Section("Path") {
                Button("Edit Path…", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { editing = true }
                    .sheet(isPresented: $editing) {
                        EditorRouteSheet(route: route, canvas: state.copy.scene.size) { path in
                            guard var next = state.selected, next.id == layer.id else { return }
                            next.route = path
                            state.change(next)
                        }
                    }
                Text("Select an image, text or particle layer to follow this path.").foregroundStyle(.secondary)
            }
        } else if ["image","text","particle"].contains(layer.kind), layer.origin != nil,
                  layer.following != nil || (!layer.child && layer.allowsPath && layer.animation.tracks[.origin] == nil) {
            let routes = state.layers.filter { $0.route != nil && !$0.child && $0.objectID != nil }
            if !routes.isEmpty || layer.following != nil {
                Section("Path Motion") {
                    Picker("Follow", selection: Binding(get: { layer.parentID }, set: { value in
                        var next = layer
                        next.follow(value)
                        state.change(next)
                    })) {
                        Text("None").tag(Int?.none)
                        ForEach(routes) { Text($0.name).tag($0.objectID) }
                    }
                    if let motion = layer.following {
                        let track = state.binding(layer, \.following, fallback: motion)
                        Picker("Playback", selection: track.mode) {
                            Text("Loop").tag("loop")
                            Text("Alternate").tag("mirror")
                            Text("Play Once").tag("single")
                        }
                        EditorSliderRow("Seconds", value: Binding(get: { Double(motion.frames)/30 }, set: { value in
                            if (0.1...3600).contains(value) { track.frames.wrappedValue = Int((value * 30).rounded()) }
                        }), in: 0.1...60, inputRange: 0.1...3600)
                        Toggle("Align to Tangent", isOn: track.align)
                    }
                }
            }
        }
    }
}

private struct EditorRouteSheet: View {
    @State var route: EditorSceneRoute
    let canvas: CGSize
    let apply: (EditorSceneRoute) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Int?
    @State private var drag: Int?
    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Edit Path").font(.title2.bold())
                Spacer()
                Toggle("Smooth", isOn: $route.smooth)
                Toggle("Closed", isOn: $route.closed)
            }
            GeometryReader { proxy in
                let scale = min(proxy.size.width / canvas.width, proxy.size.height / canvas.height)
                let w = canvas.width * scale, h = canvas.height * scale
                let points = route.points.map { CGPoint(x: $0.x * scale + w/2, y: h/2 - $0.y * scale) }
                Canvas { ctx, _ in
                    ctx.stroke(curve(points), with: .color(.cyan), lineWidth: 2)
                    for (index, point) in points.enumerated() {
                        let circle = Path(ellipseIn: CGRect(x: point.x-9, y: point.y-9, width: 18, height: 18))
                        ctx.fill(circle, with: .color(index == selected ? .yellow : .white))
                        ctx.draw(Text("\(index+1)").font(.caption2).foregroundColor(.black), at: point)
                    }
                }.frame(width: w, height: h).background(.black.opacity(0.85)).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        guard scale > 0 else { return }
                        let p = CGPoint(x: (min(w,max(0,value.location.x))-w/2)/scale,
                                        y: (h/2-min(h,max(0,value.location.y)))/scale)
                        if drag == nil {
                            drag = points.firstIndex { hypot($0.x-value.startLocation.x, $0.y-value.startLocation.y) < 13 }
                            if drag == nil, route.points.count < 256 {
                                drag = route.points.count
                                route.points.append(p)
                            }
                        }
                        selected = drag
                        if let drag { route.points[drag] = p }
                    }.onEnded { _ in drag = nil })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Button("Orbit") { route = EditorSceneRoute(size: canvas); selected = nil }
                Button("Remove Point") {
                    if let selected { route.points.remove(at: selected); self.selected = nil }
                }.disabled(selected == nil || route.points.count <= 2)
                Text("Click to add a point. Drag to move it.").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { apply(route); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width: 700, height: 482)
    }

    private func curve(_ points: [CGPoint]) -> Path {
        let n = points.count
        func point(_ index: Int) -> CGPoint { points[route.closed ? (index+n)%n : min(n-1,max(0,index))] }
        func handle(_ i: Int, _ direction: CGFloat) -> CGPoint {
            let a = point(i-1), b = point(i+1), p = point(i)
            return CGPoint(x: p.x+direction*(b.x-a.x)/6, y: p.y+direction*(b.y-a.y)/6)
        }
        var path = Path()
        path.move(to: points[0])
        for i in 0..<(route.closed ? n : n-1) {
            if route.smooth {
                path.addCurve(to: point(i+1), control1: handle(i,1), control2: handle(i+1,-1))
            } else { path.addLine(to: point(i+1)) }
        }
        return path
    }
}
