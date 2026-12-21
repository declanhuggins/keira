import ImageIO
import SwiftUI

/// A layout aid for fresh Scenes when the renderer is disabled. Only decode
/// images normalized by this session. Never load scripts or Workshop assets.
struct EditorSceneStill: View {
    let state: PackedSceneSession
    let viewport: EditorSceneViewport
    @State private var starter: CGImage?

    nonisolated static func thumbnail(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 960,
                                        kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    nonisolated static func starterImage(_ copy: EditorSceneCopy) -> CGImage? {
        guard copy.isNewScene, copy.scene.layers.count > 1, let package = copy.source.scenePackageURL else { return nil }
        for name in ["materials/base.png", "materials/base.jpg"] {
            if let bytes = try? ScenePackageExtractor().data(forEntryNamed: name, in: package) {
                return thumbnail(bytes)
            }
        }
        return nil
    }

    var body: some View {
        let layers = state.layers
        let background = state.options.background
        let solo = state.soloID
        Canvas { context, _ in
            let frame = Path(viewport.frame)
            context.clip(to: frame)
            context.fill(frame, with: .color(Color(red: background.x, green: background.y, blue: background.z)))
            for layer in layers where solo.map({ layer.id == $0 }) ?? (layer.visible != false) {
                guard let point = layer.origin, let scale = layer.scale else { continue }
                var local = context
                let center = viewport.screen(point)
                local.translateBy(x: center.x, y: center.y)
                local.rotate(by: .degrees(-(layer.rotation ?? 0)))
                local.scaleBy(x: scale.x * viewport.scale, y: scale.y * viewport.scale)
                local.opacity = min(1, max(0, layer.alpha ?? 1))
                if let text = layer.text {
                    let style = layer.textStyle
                    let anchor = style.anchor?.rawValue ?? "center"
                    let origin = UnitPoint(x: anchor.contains("left") ? 0 : anchor.contains("right") ? 1 : 0.5,
                                           y: anchor.contains("top") ? 0 : anchor.contains("bottom") ? 1 : 0.5)
                    let color = Color(red: style.tint.x, green: style.tint.y, blue: style.tint.z)
                    local.draw(Text(verbatim: text).font(.system(size: min(512, max(1, layer.pointSize ?? 32))))
                        .foregroundColor(color), at: .zero, anchor: origin)
                } else if let size = layer.dimensions, layer.kind == "image",
                          let image = layer.asset?.thumbnail ?? (layer.sourceIndex == 1 ? starter : nil) {
                    let rect = CGRect(x: -layer.anchor.x * size.width, y: (layer.anchor.y - 1) * size.height,
                                      width: size.width, height: size.height)
                    let tint = layer.imageTint
                    if tint != SIMD3<Double>(repeating: 1) {
                        var matrix = ColorMatrix()
                        matrix.r1 = Float(tint.x)
                        matrix.g2 = Float(tint.y)
                        matrix.b3 = Float(tint.z)
                        local.addFilter(.colorMatrix(matrix))
                    }
                    local.draw(Image(decorative: image, scale: 1), in: rect)
                }
            }
        }
        .task {
            let copy = state.copy
            starter = await Task.detached { Self.starterImage(copy) }.value
        }
    }
}
