import SwiftUI

extension EditorSceneViewport {
    func isOutside(_ point: CGPoint) -> Bool {
        point.x < 0 || point.y < 0 || point.x > scene.width || point.y > scene.height
    }
}

struct EditorSceneOverlay: View {
    let viewport: EditorSceneViewport
    let guides: [EditorSceneGuide]
    let selected: Int?
    let name: String
    let solo: Int?

    var body: some View {
        Canvas { context, size in
            context.stroke(Path(viewport.frame), with: .color(.white.opacity(0.3)), lineWidth: 1)
            for guide in guides where guide.id == selected || (guide.visible && solo == nil &&
                (viewport.isOutside(guide.origin) || guide.emitter)) {
                let active = guide.id == selected
                let color: Color = active ? .cyan : .white.opacity(0.65)
                let center = viewport.screen(guide.origin)
                if !guide.corners.isEmpty {
                    var path = Path()
                    path.addLines(guide.corners.map(viewport.screen))
                    path.closeSubpath()
                    context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: active ? [] : [4, 4]))
                }
                let radius: CGFloat = guide.emitter ? 8 : 5
                let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                   width: radius * 2, height: radius * 2))
                context.stroke(circle, with: .color(.black.opacity(0.6)), lineWidth: 3)
                context.stroke(circle, with: .color(color), lineWidth: 1.5)
                if guide.emitter {
                    var cross = Path()
                    cross.move(to: CGPoint(x: center.x - 12, y: center.y))
                    cross.addLine(to: CGPoint(x: center.x + 12, y: center.y))
                    cross.move(to: CGPoint(x: center.x, y: center.y - 12))
                    cross.addLine(to: CGPoint(x: center.x, y: center.y + 12))
                    context.stroke(cross, with: .color(color), lineWidth: 1)
                }
                if active && viewport.isOutside(guide.origin) && CGRect(origin: .zero, size: size).contains(center) {
                    let label = Text(verbatim: String(name.prefix(32))).font(.caption.weight(.medium)).foregroundColor(.white)
                    let text = context.resolve(label)
                    let extent = text.measure(in: CGSize(width: min(190, size.width), height: 18))
                    let direction: CGFloat = center.y > viewport.frame.midY ? 1 : -1
                    let x = min(size.width - extent.width / 2 - 8, max(extent.width / 2 + 8, center.x))
                    let y = min(size.height - 13, max(13, center.y + 25 * direction))
                    let box = CGRect(x: x - extent.width / 2, y: y - extent.height / 2, width: extent.width, height: extent.height)
                    context.fill(Path(roundedRect: box.insetBy(dx: -6, dy: -3), cornerRadius: 5), with: .color(.black.opacity(0.65)))
                    context.draw(text, in: box)
                }
            }
        }
    }
}
