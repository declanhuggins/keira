import CoreGraphics
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// A separate, bounded grayscale bitmap for the paint sheet. White reveals the
/// source. A complete drag occupies one undo slot, independent of event rate.
@MainActor @Observable
final class EditorPaintedMask: Identifiable {
    let id: UUID
    let targetAsset: UUID
    let original: CGImage
    private(set) var image: CGImage
    private let context: CGContext
    private var previous: CGPoint?
    private var history = [CGImage]()
    private var future = [CGImage]()
    private let historyLimit: Int
    var canUndo: Bool { !history.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    private static let invalid = EditorFailure("This image could not be prepared for mask painting.")

    private static func decode(_ data: Data) throws -> CGImage {
        _ = try EditorMedia.imageSize(data)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              (1...2048).contains(image.width), (1...2048).contains(image.height) else { throw invalid }
        return image
    }

    convenience init(project: EditorProject, layerID: UUID) throws {
        guard let layer = project.scene.layers.first(where: { $0.id == layerID }),
              layer.kind == .image, !layer.locked, let sourceID = layer.asset,
              let source = project.assets[sourceID.uuidString], source.kind == .image else { throw Self.invalid }
        var mask: Data?
        if let maskID = layer.mask {
            guard let asset = project.assets[maskID.uuidString], asset.kind == .image else { throw Self.invalid }
            mask = asset.bytes
        }
        try self.init(photo: source.bytes, mask: mask, channel: layer.maskChannel, id: layerID, targetAsset: sourceID)
    }

    init(photo bytes: Data, mask: Data?, channel: EditorLayer.Mask = .luminance,
         id: UUID = UUID(), targetAsset: UUID = UUID()) throws {
        self.id = id
        self.targetAsset = targetAsset
        let photo = try Self.decode(bytes)
        original = photo
        let w = photo.width, h = photo.height
        guard let bitmap = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { throw Self.invalid }
        context = bitmap
        historyLimit = min(32, 32 * 1024 * 1024 / (w * h))
        if let mask {
            let map = try Self.decode(mask)
            if channel == .luminance, map.colorSpace?.model == .monochrome, map.alphaInfo == .none {
                bitmap.draw(map, in: CGRect(x: 0, y: 0, width: w, height: h))
            } else {
                try Self.importMask(map, channel: channel, into: bitmap)
            }
        } else {
            bitmap.setFillColor(gray: 1, alpha: 1)
            bitmap.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        guard let rendered = bitmap.makeImage() else { throw Self.invalid }
        image = rendered
    }

    /// Bake only the selected channel into a new editable map, using the same
    /// luminance coefficients as the WebGL player. Never edit the source image.
    private static func importMask(_ image: CGImage, channel: EditorLayer.Mask, into bitmap: CGContext) throws {
        let w = bitmap.width, h = bitmap.height
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let rgba = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                   space: space, bitmapInfo: format),
              let pixels = rgba.data?.assumingMemoryBound(to: UInt8.self),
              let gray = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { throw invalid }
        rgba.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        for i in 0..<(w * h) {
            let start = i * 4
            let a = pixels[start + 3]
            if channel == .alpha { gray[i] = a; continue }
            let luminance = 0.2126 * Double(pixels[start]) + 0.7152 * Double(pixels[start+1]) + 0.0722 * Double(pixels[start+2])
            let value = a == 0 ? UInt8(0) : UInt8(clamping: Int((luminance * 255 / Double(a)).rounded()))
            gray[i] = channel == .inverted ? 255 - value : value
        }
    }

    private var bounds: CGRect { CGRect(x: 0, y: 0, width: context.width, height: context.height) }

    private func remember() {
        history.append(image)
        if history.count > historyLimit { history.removeFirst() }
        future.removeAll()
    }

    /// Points are normalized from the top left. Quartz's Y axis points up.
    func paint(_ point: CGPoint, diameter: CGFloat, reveal: Bool, amount: CGFloat = 1) {
        guard point.x.isFinite, point.y.isFinite, diameter.isFinite, diameter > 0,
              amount.isFinite, (0...1).contains(amount) else { return }
        let tip = CGPoint(x: min(1, max(0, point.x)) * bounds.width,
                          y: (1 - min(1, max(0, point.y))) * bounds.height)
        let size = min(max(bounds.width, bounds.height), max(1, diameter))
        // Limit coverage instead of accumulating opacity at each mouse event.
        // This keeps slow and fast strokes at the same strength.
        let ink: CGFloat = reveal ? amount : 1 - amount
        context.saveGState()
        defer { context.restoreGState() }
        context.setBlendMode(reveal ? .lighten : .darken)
        if let previous {
            context.setLineCap(.round)
            context.setLineWidth(size)
            context.setStrokeColor(gray: ink, alpha: 1)
            context.move(to: previous)
            context.addLine(to: tip)
            context.strokePath()
        } else {
            remember()
            context.setFillColor(gray: ink, alpha: 1)
            context.fillEllipse(in: CGRect(x: tip.x - size/2, y: tip.y - size/2, width: size, height: size))
        }
        previous = tip
        if let result = context.makeImage() { image = result }
    }

    func endStroke() { previous = nil }

    func fill(reveal: Bool) {
        endStroke()
        remember()
        context.setFillColor(gray: reveal ? 1 : 0, alpha: 1)
        context.fill(bounds)
        if let result = context.makeImage() { image = result }
    }

    func undo() {
        guard let last = history.popLast() else { return }
        future.append(image)
        restore(last)
    }

    func redo() {
        guard let next = future.popLast() else { return }
        history.append(image)
        restore(next)
    }

    private func restore(_ snapshot: CGImage) {
        endStroke()
        context.draw(snapshot, in: bounds)
        image = snapshot
    }

    func png() throws -> Data {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw Self.invalid }
        CGImageDestinationAddImage(target, image, nil)
        guard CGImageDestinationFinalize(target) else { throw Self.invalid }
        return data as Data
    }
}

extension EditorProject {
    @MainActor
    func applying(mask: EditorPaintedMask, to layerID: UUID) throws -> Self {
        guard mask.id == layerID, let index = scene.layers.firstIndex(where: { $0.id == layerID }),
              scene.layers[index].kind == .image, scene.layers[index].asset == mask.targetAsset,
              !scene.layers[index].locked else { throw EditorFailure("Select an unlocked image layer to paint a mask.") }
        var project = self
        let layer = scene.layers[index]
        let id = UUID()
        // Reuse a hidden mask row only when owned and used solely by this layer.
        // Always assign a fresh asset ID so a copied mask never changes in place.
        if let old = layer.mask, let row = scene.layers.firstIndex(where: { $0.asset == old }),
           scene.layers[row].paintedFor == layerID, !scene.layers[row].visible, !scene.layers[row].locked,
           scene.layers.filter({ $0.asset == old || $0.mask == old }).count == 2,
           scene.layers[row].mask == nil {
            project.scene.layers[row].asset = id
        } else {
            guard scene.layers.count < Self.maxLayers else { throw EditorFailure("Make room for a hidden mask layer first.") }
            var item = EditorLayer.make(.image, name: "Painted Mask")
            item.asset = id
            item.paintedFor = layerID
            item.visible = false
            project.scene.layers.insert(item, at: index + 1)
        }
        project.assets[id.uuidString] = EditorAsset(kind: .image, bytes: try mask.png())
        project.scene.layers[index].mask = id
        project.scene.layers[index].maskChannel = .luminance
        project.pruneAssets()
        try project.validate()
        return project
    }
}
