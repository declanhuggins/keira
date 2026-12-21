import SwiftUI

struct EditorPaintMaskSheet: View {
    private enum Preview: String, CaseIterable { case overlay, result, mask }

    let mask: EditorPaintedMask
    var title = "Paint Mask"
    var apply: () throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reveal = false
    @State private var preview = Preview.overlay
    @State private var cursor: CGPoint?
    @State private var size = 0.06
    @State private var amount = 1.0
    @State private var error = ""

    private var width: CGFloat { CGFloat(mask.image.width) }
    private var height: CGFloat { CGFloat(mask.image.height) }
    private var diameter: CGFloat { max(1, size * max(width, height)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.title2.bold())
                Text("\(mask.image.width) × \(mask.image.height)").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Picker("Preview", selection: $preview) {
                    ForEach(Preview.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            HStack(spacing: 12) {
                Picker("Brush", selection: $reveal) {
                    Text("Hide").tag(false)
                    Text("Reveal").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Slider(value: $size, in: 0.001...0.5) { Text("Size") }
                Text("\(Int(diameter.rounded())) px").frame(width: 60, alignment: .trailing).monospacedDigit()
                Slider(value: $amount, in: 0.01...1) { Text("Amount") }
                Text(amount, format: .percent.precision(.fractionLength(0)))
                    .frame(width: 44, alignment: .trailing).monospacedDigit()
                ControlGroup {
                    Button("Undo", systemImage: "arrow.uturn.backward", action: mask.undo)
                        .keyboardShortcut("z").disabled(!mask.canUndo).help("Undo brush stroke")
                    Button("Redo", systemImage: "arrow.uturn.forward", action: mask.redo)
                        .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!mask.canRedo).help("Redo brush stroke")
                }.labelStyle(.iconOnly).fixedSize()
            }
            GeometryReader { proxy in
                let scale = min(proxy.size.width / width, proxy.size.height / height)
                let size = CGSize(width: width*scale, height: height*scale)
                painting(size, scale)
                    .frame(width: size.width, height: size.height)
                    .contentShape(Rectangle())
                    .gesture(brush(size))
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point): cursor = point
                        case .ended: cursor = nil
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(.black.opacity(0.86))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            HStack {
                Button("Hide All") { mask.fill(reveal: false) }
                Button("Reveal All") { mask.fill(reveal: true) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    do {
                        try apply()
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(!mask.canUndo)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
        }
        .padding(18)
        .frame(minWidth: 660, idealWidth: 748, minHeight: 460, idealHeight: 552)
    }

    private func painting(_ size: CGSize, _ scale: CGFloat) -> some View {
        let photo = Image(decorative: mask.original, scale: 1).resizable()
        let matte = Image(decorative: mask.image, scale: 1).resizable()
        return ZStack(alignment: .topLeading) {
            if preview == .mask {
                matte
            } else {
                if preview == .overlay {
                    photo.opacity(0.45)
                    Color.red.opacity(0.35)
                } else {
                    Canvas { context, area in
                        for y in stride(from: 0, to: Int(area.height), by: 12) {
                            for x in stride(from: y % 24, to: Int(area.width), by: 24) {
                                context.fill(Path(CGRect(x: x, y: y, width: 12, height: 12)), with: .color(.white.opacity(0.18)))
                            }
                        }
                    }
                }
                photo.mask(matte.luminanceToAlpha())
            }
            if let cursor {
                Circle().stroke(.black, lineWidth: 3)
                    .overlay(Circle().stroke(.white, lineWidth: 1.5))
                    .frame(width: diameter * scale, height: diameter * scale)
                    .position(cursor)
                    .allowsHitTesting(false)
            }
        }.frame(width: size.width, height: size.height).clipped()
    }

    private func brush(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                cursor = value.location
                mask.paint(CGPoint(x: value.location.x / size.width, y: value.location.y / size.height),
                           diameter: diameter, reveal: reveal, amount: amount)
            }
            .onEnded { _ in mask.endStroke() }
    }
}
