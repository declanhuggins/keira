import SwiftUI

struct EditorPuppetButton: View {
    let session: EditorSession
    let layer: EditorLayer
    @State private var showing = false

    var body: some View {
        HStack {
            Button(layer.puppet == nil ? "Create Puppet Warp…" : "Edit Puppet Warp…",
                   systemImage: "figure.flexibility") {
                if session.playing { session.seek(session.cursor(at: Date())) }
                showing = true
            }
            if layer.puppet != nil {
                Button("Remove Puppet", systemImage: "trash") {
                    session.edit("Remove Puppet") { $0.puppet = nil }
                }.labelStyle(.iconOnly).help("Remove Puppet")
            }
        }.sheet(isPresented: $showing) { EditorPuppetSheet(session: session, layer: layer) }
    }
}

private struct EditorPuppetSheet: View {
    enum Mode: String, CaseIterable { case skeleton = "Skeleton", weights = "Weights", animate = "Animate" }
    let session: EditorSession
    let layer: EditorLayer
    let aspect: Double
    @Environment(\.dismiss) private var dismiss
    @State private var preview = EditorSession()
    @State private var mode = Mode.skeleton
    @State private var rig: EditorPuppet
    @State private var index = 0
    @State private var active: Int?
    @State private var radius = 32.0
    @State private var amount = 1.0
    @State private var ik = true
    @State private var mesh = false
    @State private var history = [EditorPuppet]()
    @State private var error = ""

    init(session: EditorSession, layer: EditorLayer) {
        self.session = session
        self.layer = layer
        let scene = session.project.scene
        aspect = min(6, max(1/6, Double(scene.width) * layer.pose.width / (Double(scene.height) * layer.pose.height)))
        _rig = State(initialValue: layer.puppet ?? EditorPuppet())
    }

    private var bone: EditorPuppet.Bone { rig.bones[index] }
    private var time: Double { preview.position }
    private var selectedKey: Int? { bone.keys.firstIndex { abs($0.time - time) < 0.00001 } }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label("Puppet Warp", systemImage: "figure.flexibility").font(.title2.bold())
                Spacer()
                Picker("Tool", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Button("Undo Stroke", systemImage: "arrow.uturn.backward") {
                    if let previous = history.popLast() {
                        index = min(index, previous.bones.count - 1)
                        rig = previous
                    }
                }.disabled(history.isEmpty || preview.playing).help("Restore the rig before the last canvas edit")
            }
            HStack(spacing: 12) {
                VStack {
                    GeometryReader { proxy in
                        let w = min(proxy.size.width, proxy.size.height * aspect)
                        let size = CGSize(width: w, height: w / aspect)
                        ZStack {
                            WallpaperEditorCanvas(session: preview).allowsHitTesting(false)
                            if !preview.playing {
                                overlay(size).contentShape(Rectangle()).gesture(drag(size))
                            }
                        }.frame(width: w, height: w / aspect)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    Text(help).font(.callout).foregroundStyle(.secondary)
                    if mode == .animate {
                        HStack {
                            Button(preview.playing ? "Pause" : "Play", systemImage: preview.playing ? "pause" : "play") {
                                preview.togglePlayback()
                            }.labelStyle(.iconOnly)
                            TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !preview.playing)) { clock in
                                let cursor = preview.cursor(at: clock.date)
                                HStack {
                                    Slider(value: Binding(get: { cursor }, set: { preview.seek($0) }), in: 0...1)
                                        .disabled(preview.playing)
                                    Text(cursor, format: .percent.precision(.fractionLength(1)))
                                        .monospacedDigit().frame(width: 60, alignment: .trailing)
                                }
                            }
                        }
                    }
                }
                Form {
                    Section("Bone") {
                        Picker("Selected", selection: $index) {
                            ForEach(rig.bones.indices, id: \.self) { i in
                                Text("\(i + 1) · \(rig.bones[i].name)").tag(i)
                            }
                        }
                        TextField("Name", text: $rig.bones[index].name)
                    }
                    switch mode {
                    case .skeleton: skeleton
                    case .weights: weights
                    case .animate: animation
                    }
                }.formStyle(.grouped).frame(width: 300).disabled(preview.playing)
            }
            HStack {
                Text(error.isEmpty ? preview.renderError : error).foregroundStyle(.red).lineLimit(2)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply Rig") { apply() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16).frame(minWidth: 760, idealWidth: 900, minHeight: 520, idealHeight: 640)
        .onChange(of: rig, initial: true) { refresh() }
        .onChange(of: mode) {
            if preview.playing { preview.seek(preview.cursor(at: Date())) }
            refresh()
        }
    }

    private var help: String {
        switch mode {
        case .skeleton: "Drag a joint to position it. The square marks the root."
        case .weights: "Paint the selected bone’s influence. Zero restores automatic weights."
        case .animate: "Drag a tip to key its rotation. Enable IK to pose its chain."
        }
    }

    @ViewBuilder private var skeleton: some View {
        Section("Structure") {
            HStack {
                Button("Add Child", systemImage: "plus") {
                    remember()
                    let i = rig.bones.count
                    let tip = bone.tip
                    rig.bones.append(.init(name: "Bone \(i+1)", parent: index, x: tip.x,
                                           y: tip.y + (tip.y >= 0.16 ? -0.15 : 0.15)))
                    index = i
                }.disabled(rig.bones.count >= 24)
                Button("Delete", systemImage: "minus") {
                    remember()
                    let removed = index
                    index = bone.parent
                    rig.bones.remove(at: removed)
                    for i in rig.bones.indices where rig.bones[i].parent > removed { rig.bones[i].parent -= 1 }
                    for i in rig.owners.indices {
                        if rig.owners[i] == removed { rig.weights[i] = 0; rig.owners[i] = 0 }
                        else if rig.owners[i] > removed { rig.owners[i] -= 1 }
                    }
                }.disabled(index == 0 || rig.bones.contains { $0.parent == index })
            }
            Stepper("Subdivisions  \(rig.grid)", value: Binding(get: { rig.grid }, set: { rig.subdivide($0) }), in: 4...48)
            Toggle("Show Mesh", isOn: $mesh)
            slider("Blend", $rig.softness, 0.01...0.8)
        }
    }

    @ViewBuilder private var weights: some View {
        Section("Weight Brush") {
            slider("Radius", $radius, 3...120)
            slider("Influence", $amount, 0...1)
            slider("Blend", $rig.softness, 0.01...0.8)
            Button("Restore Automatic Weights") {
                remember()
                rig.weights = []
                rig.owners = []
            }.disabled(rig.owners.isEmpty)
        }
    }

    @ViewBuilder private var animation: some View {
        Section("Pose") {
            Toggle("Inverse Kinematics", isOn: $ik)
            slider("Rotation", Binding(get: { bone.angle(time) }, set: { rig.bones[index].set($0, at: time) }), -180...180)
            slider("Limit", $rig.bones[index].limit, 0...180)
            HStack {
                Button("Add Key") { rig.bones[index].set(bone.angle(time), at: time) }
                    .disabled(selectedKey != nil || bone.keys.count >= 120)
                Button("Delete Key") {
                    if let i = selectedKey { rig.bones[index].keys.remove(at: i) }
                }.disabled(selectedKey == nil)
                Menu("Keys") {
                    ForEach(bone.keys, id: \.time) { key in
                        Button(key.time.formatted(.percent.precision(.fractionLength(2)))) { preview.seek(key.time) }
                    }
                }.disabled(bone.keys.isEmpty)
            }
        }
        Section("Spring") {
            slider("Drive", $rig.bones[index].force, 0...80)
            Stepper("Cycles  \(bone.cycles)", value: $rig.bones[index].cycles, in: 1...12)
            slider("Stiffness", $rig.bones[index].stiffness, 0.25...16)
            slider("Damping", $rig.bones[index].damping, 0.05...2)
            slider("Phase", $rig.bones[index].phase, 0...1)
        }
    }

    private func slider(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        LabeledContent(name) {
            Slider(value: value, in: range)
            Text(value.wrappedValue, format: .number.precision(.fractionLength(2))).monospacedDigit()
        }
    }

    private func remember() {
        history.append(rig)
        if history.count > 32 { history.removeFirst() }
    }

    private func overlay(_ size: CGSize) -> some View {
        Canvas { context, _ in
            if mode == .weights || (mesh && mode == .skeleton) {
                for i in 0..<rig.vertexCount {
                    let x = Double(i % (rig.grid + 1)) / Double(rig.grid) * size.width
                    let y = Double(i / (rig.grid + 1)) / Double(rig.grid) * size.height
                    let value = rig.owners.isEmpty || rig.owners[i] != index ? 0 : rig.weights[i]
                    let radius = 1.5 + 2.5 * value
                    let rect = CGRect(x: x-radius, y: y-radius, width: radius*2, height: radius*2)
                    context.fill(Path(ellipseIn: rect), with: .color(value > 0 ? .orange : .white.opacity(0.65)))
                }
            }
            for (i,joint) in rig.pose(time, size: size, rest: mode != .animate).enumerated() {
                var path = Path()
                path.move(to: joint.base)
                path.addLine(to: joint.tip)
                let color: Color = i == index ? .yellow : .cyan
                context.stroke(path, with: .color(.black.opacity(0.65)), lineWidth: 5)
                context.stroke(path, with: .color(color), lineWidth: 2)
                if i == 0 {
                    context.fill(Path(CGRect(x: joint.base.x-5, y: joint.base.y-5, width: 10, height: 10)), with: .color(.white))
                }
                let tip = Path(ellipseIn: CGRect(x: joint.tip.x-6, y: joint.tip.y-6, width: 12, height: 12))
                context.fill(tip, with: .color(color))
                context.stroke(tip, with: .color(.black), lineWidth: 1)
            }
        }
    }

    private func drag(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0).onChanged { event in
            guard size.width > 0, size.height > 0 else { return }
            if active == nil {
                remember()
                let joints = rig.pose(time, size: size, rest: mode != .animate)
                var candidates = joints.map(\.tip)
                if mode == .skeleton { candidates.append(joints[0].base) }
                func distance(_ p: CGPoint) -> Double { hypot(p.x - event.startLocation.x, p.y - event.startLocation.y) }
                active = candidates.indices.min { distance(candidates[$0]) < distance(candidates[$1]) }
            }
            guard let active else { return }
            let p = event.location
            if mode == .weights {
                rig.paint(at: p, size: size, bone: index, radius: radius, strength: amount)
            } else if mode == .skeleton {
                let uv = CGPoint(x: max(0, min(1, p.x / size.width)), y: max(0, min(1, p.y / size.height)))
                if active == rig.bones.count { rig.rootX = uv.x; rig.rootY = uv.y }
                else { index = active; rig.bones[active].tip = uv }
            } else {
                index = active
                rig.reach(p, tip: index, at: time, size: size, chain: ik)
            }
        }.onEnded { _ in active = nil }
    }

    private func refresh() {
        guard rig.isValid else { error = "Separate overlapping joints and use short bone names."; return }
        error = ""
        var item = layer
        item.visible = true
        item.puppet = mode == .animate ? rig : nil
        item.keys = []
        item.pose = EditorPose()
        item.webBindings = nil
        var scene = EditorScene(width: Int(800 * aspect), height: 800, duration: session.project.scene.duration)
        scene.layers = [item]
        if let mask = item.mask, mask != item.asset {
            var matte = EditorLayer.make(.image)
            matte.asset = mask
            matte.visible = false
            scene.layers.append(matte)
        }
        var draft = EditorProject(scene: scene, assets: session.project.assets)
        draft.pruneAssets()
        preview.setPuppetPreview(draft)
    }

    private func apply() {
        guard rig.isValid, session.selectedID == layer.id, session.selected?.locked == false else { return }
        guard layer.usesGPU || session.project.scene.layers.filter(\.usesGPU).count < 12 else {
            error = "This project already uses 12 GPU layers."
            return
        }
        session.edit("Edit Puppet") { $0.puppet = rig }
        dismiss()
    }
}
