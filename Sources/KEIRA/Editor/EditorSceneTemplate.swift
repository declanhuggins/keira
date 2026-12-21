import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A fresh 2D project follows the same path as an imported Scene. The starter
/// assets live in the package so a later save needs no access to the input.
enum EditorSceneTemplate {
    private typealias Object = [String: Any]

    static func write(title: String, width: Int, height: Int, background: Int, imageURL: URL?, to root: URL) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf8.count <= 512 else {
            throw EditorFailure("Give the Scene a title up to 512 bytes long.")
        }
        guard (64...8192).contains(width), (64...8192).contains(height), (0...0xffffff).contains(background) else {
            throw EditorFailure("Choose a background and dimensions from 64 to 8,192 pixels.")
        }
        let canvas = CGSize(width: width, height: height)
        let rgb = [16, 8, 0].map { Double((background >> $0) & 255) / 255 }
        let general: Object = [
            "orthogonalprojection": ["width": width, "height": height],
            "clearcolor": rgb.map { String($0) }.joined(separator: " ")
        ]
        var files: [(String, Data)] = []
        func add(_ path: String, _ object: Object) throws {
            files.append((path, try JSONSerialization.data(withJSONObject: object)))
        }
        // A composition layer keeps the clear color visible even when a
        // playback control hides the image. It can host full-canvas effects.
        let center = "\(canvas.width / 2) \(canvas.height / 2) 0"
        var layers: [Object] = [
            ["id": 1, "name": "Canvas", "origin": center, "size": "\(width) \(height)", "image": "models/canvas.json"]
        ]
        let pass: Object = ["shader": "composelayer", "textures": ["_rt_FullFrameBuffer"]]
        try add("models/canvas.json", ["material": "materials/canvas.json"])
        try add("materials/canvas.json", ["passes": [pass]])
        let image = try imageURL.map { try EditorSceneAsset.normalizedImage(at: $0) }
        if let image {
            let dimensions = try EditorMedia.imageSize(image)
            let scale = max(canvas.width / CGFloat(dimensions.width), canvas.height / CGFloat(dimensions.height))
            layers.append(["id": 2, "name": "Background", "origin": center, "image": "models/base.json",
                           "size": "\(dimensions.width) \(dimensions.height)", "scale": "\(scale) \(scale) 1"])
            let texture = image.starts(with: [0xff, 0xd8]) ? "materials/base.jpg" : "materials/base.png"
            files.append((texture, image))
            try add("models/base.json", ["material": "materials/base.json"])
            try add("materials/base.json", ["passes": [EditorSceneAsset.imagePass(texture: texture)]])
        }
        // Keep the editable entry last. Subsequent saves replace only this tail.
        try add("scene.json", ["general": general, "objects": layers])
        let manifest: Object = ["title": title, "type": "scene", "file": "scene.json", "preview": "preview.jpg"]
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try package(files).write(to: root.appendingPathComponent("scene.pkg"), options: .withoutOverwriting)
            try preview(canvas: canvas, rgb: rgb, image: image)
                .write(to: root.appendingPathComponent("preview.jpg"), options: .withoutOverwriting)
            try JSONSerialization.data(withJSONObject: manifest)
                .write(to: root.appendingPathComponent("project.json"), options: .withoutOverwriting)
        } catch {
            try? fm.removeItem(at: root)
            throw error
        }
    }

    /// Only fixed, local template names and bounded image data enter this table.
    private static func package(_ files: [(String, Data)]) -> Data {
        var result = Data()
        func append(_ number: Int) {
            withUnsafeBytes(of: UInt32(number).littleEndian) { result.append(contentsOf: $0) }
        }
        func appendString(_ value: String) {
            append(value.utf8.count)
            result.append(contentsOf: value.utf8)
        }
        appendString("PKGV0023")
        append(files.count)
        var offset = 0
        for (path, data) in files {
            appendString(path)
            append(offset)
            append(data.count)
            offset += data.count
        }
        result.reserveCapacity(result.count + offset)
        for (_, data) in files { result.append(data) }
        return result
    }

    static func thumbnail(_ frame: CIImage) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              !frame.extent.isEmpty, !frame.extent.isInfinite else { return nil }
        let scale = 640 / max(frame.extent.width, frame.extent.height)
        let small = frame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return CIContext(options: [.cacheIntermediates: false]).jpegRepresentation(of: small, colorSpace: space)
    }

    /// Also provide a library thumbnail when Scene playback has not been enabled.
    private static func preview(canvas: CGSize, rgb: [Double], image: Data?) throws -> Data {
        let scale = 640 / max(canvas.width, canvas.height)
        let width = Int((canvas.width * scale).rounded()), height = Int((canvas.height * scale).rounded())
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let failure = EditorFailure("Could not prepare the Scene preview.")
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw failure }
        context.setFillColor(red: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
        context.fill(bounds)
        if let image {
            guard let source = CGImageSourceCreateWithData(image as CFData, nil),
                  let photo = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw failure }
            let fit = max(bounds.width / CGFloat(photo.width), bounds.height / CGFloat(photo.height))
            let w = CGFloat(photo.width) * fit, h = CGFloat(photo.height) * fit
            context.interpolationQuality = .high
            context.draw(photo, in: CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h))
        }
        let bytes = NSMutableData()
        guard let output = context.makeImage(),
              let encoder = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw failure }
        CGImageDestinationAddImage(encoder, output, nil)
        guard CGImageDestinationFinalize(encoder) else { throw failure }
        return bytes as Data
    }
}
