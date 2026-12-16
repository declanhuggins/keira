import Foundation

/// Scene points use a bottom-left origin. Input, guides and the renderer share
/// this single mapping to the entire top-left-origin workspace.
struct EditorSceneViewport {
    let scene: CGSize
    var size: CGSize = .zero {
        didSet {
            // SwiftUI can propose a small size before the split view settles.
            // Keep an automatic fit responsive until the user pans or zooms.
            if let focus { fit(including: focus) }
        }
    }
    var zoom: CGFloat = 1
    var pan: CGSize = .zero { didSet { focus = nil } }
    private(set) var focus: [CGPoint]?

    var center: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2) }
    var fitScale: CGFloat { min(max(1, size.width - 28) / scene.width, max(1, size.height - 28) / scene.height) }
    var scale: CGFloat { fitScale * zoom }
    var frame: CGRect {
        CGRect(x: center.x + pan.width - scene.width * scale / 2,
               y: center.y + pan.height - scene.height * scale / 2,
               width: scene.width * scale, height: scene.height * scale)
    }

    func screen(_ point: CGPoint) -> CGPoint {
        CGPoint(x: frame.minX + point.x * scale, y: frame.maxY - point.y * scale)
    }

    func world(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - frame.minX) / scale, y: (frame.maxY - point.y) / scale)
    }

    func pointer(_ point: CGPoint, clamp: Bool = false) -> CGPoint? {
        let x = (point.x - frame.minX) / frame.width, y = (point.y - frame.minY) / frame.height
        guard clamp || ((0...1).contains(x) && (0...1).contains(y)) else { return nil }
        return CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }

    mutating func magnify(by factor: CGFloat, at anchor: CGPoint) {
        guard factor.isFinite, factor > 0 else { return }
        let target = min(16, max(min(zoom, 0.025), zoom * factor))
        let ratio = target / zoom
        pan.width = (pan.width + center.x - anchor.x) * ratio + anchor.x - center.x
        pan.height = (pan.height + center.y - anchor.y) * ratio + anchor.y - center.y
        zoom = target
    }

    mutating func fit(including points: [CGPoint] = []) {
        zoom = 1
        pan = .zero
        guard !points.isEmpty else { return }
        let bounds = points.reduce(CGRect(origin: .zero, size: scene)) { $0.union(CGRect(origin: $1, size: .zero)) }
        let fit = min(max(1, size.width - 64) / bounds.width, max(1, size.height - 64) / bounds.height)
        zoom = min(1, fit / fitScale)
        pan = CGSize(width: (scene.width / 2 - bounds.midX) * scale, height: (bounds.midY - scene.height / 2) * scale)
        focus = points
    }

    mutating func reveal(_ point: CGPoint) {
        guard !CGRect(origin: .zero, size: size).insetBy(dx: 22, dy: 22).contains(screen(point)) else { return }
        fit(including: [point])
    }
}

/// Resolve static 2D parent transforms. Invalid, cyclic or singular chains
/// stay available through the inspector without presenting a misleading handle.
struct EditorSceneGuide {
    let id: Int
    let origin: CGPoint
    let corners: [CGPoint]
    let parent: CGAffineTransform
    let visible: Bool
    let emitter: Bool

    func localDelta(_ delta: CGSize, scale: CGFloat) -> CGSize {
        CGSize(width: delta.width / scale, height: -delta.height / scale).applying(parent.inverted())
    }

    static func make(_ layers: [EditorSceneLayout.Layer]) -> [Self] {
        let parents = Dictionary(grouping: layers.filter { $0.objectID != nil }, by: \.objectID)
        func transform(_ layer: EditorSceneLayout.Layer, _ parent: CGAffineTransform) -> CGAffineTransform? {
            guard let p = layer.origin, abs(p.x) <= 16_777_216, abs(p.y) <= 16_777_216,
                  let scale = layer.scale, abs(layer.rotation ?? 0) <= 360_000 else { return nil }
            let t = parent.translatedBy(x: p.x, y: p.y).rotated(by: (layer.rotation ?? 0) * .pi / 180)
                .scaledBy(x: scale.x, y: scale.y)
            guard [t.a,t.b,t.c,t.d,t.tx,t.ty].allSatisfy({ abs($0) <= 16_777_216 }) else { return nil }
            return t
        }
        return layers.compactMap { layer in
            guard let origin = layer.origin else { return nil }
            var chain = [EditorSceneLayout.Layer]()
            var current = layer
            while current.child {
                guard chain.count < 64, let parent = current.parentID,
                      let matches = parents[parent], matches.count == 1 else { return nil }
                current = matches[0]
                chain.append(current)
            }
            var inherited = CGAffineTransform.identity
            for ancestor in chain.reversed() {
                guard let next = transform(ancestor, inherited) else { return nil }
                inherited = next
            }
            guard abs(inherited.a * inherited.d - inherited.b * inherited.c) > 0.0000001 else { return nil }
            let position = origin.applying(inherited)
            guard abs(position.x) <= 16_777_216, abs(position.y) <= 16_777_216 else { return nil }
            var corners = [CGPoint]()
            if let size = layer.dimensions, layer.scaledSize != nil, let t = transform(layer, inherited) {
                let x = size.width / 2, y = size.height / 2
                let points = [CGPoint(x: -x, y: -y), CGPoint(x: x, y: -y), CGPoint(x: x, y: y), CGPoint(x: -x, y: y)]
                let world = points.map { $0.applying(t) }
                if world.allSatisfy({ abs($0.x) <= 16_777_216 && abs($0.y) <= 16_777_216 }) { corners = world }
            }
            return Self(id: layer.id, origin: position, corners: corners, parent: inherited,
                        visible: layer.visible != false && layer.alpha != 0, emitter: layer.kind == "particle")
        }
    }
}
