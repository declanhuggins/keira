import Foundation
import ImageIO
import UniformTypeIdentifiers

enum EditorMedia {
    static func read(_ url: URL, limit: Int) throws -> Data {
        guard url.isFileURL, !url.hasDirectoryPath else { throw EditorFailure("Choose a local file.") }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        return try readFileAndClose(fd, limit: limit)
    }

    static func readFileAndClose(_ fd: Int32, limit: Int) throws -> Data {
        guard fd >= 0 else { throw EditorFailure("Could not open the file. Check permissions and avoid symbolic links.") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              (1...Int64(limit)).contains(info.st_size),
              let data = try file.read(upToCount: limit + 1),
              data.count == info.st_size else {
            throw EditorFailure("Choose a regular file no larger than \(limit / 1_048_576) MB.")
        }
        return data
    }

    /// Only read a single user-selected media item or a flat local media project.
    /// Never follow a manifest to executable content or an external resource.
    static func mediaURL(for url: URL) throws -> URL {
        guard url.lastPathComponent.lowercased() == "project.json" else { return url }
        struct Manifest: Decodable { let type: String; let file: String }
        let item = try JSONDecoder().decode(Manifest.self, from: read(url, limit: 1_048_576))
        guard ["image", "video"].contains(item.type.lowercased()),
              !item.file.isEmpty, ![".", ".."].contains(item.file),
              item.file.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:%").union(.controlCharacters)) == nil
        else { throw EditorFailure("Choose an image or MP4 project with local media beside its manifest.") }
        return url.deletingLastPathComponent().appendingPathComponent(item.file)
    }

    static func imageSize(_ data: Data) throws -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              [UTType.png.identifier, UTType.jpeg.identifier].contains(type),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int,
              let h = info[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(w), (1...8192).contains(h), w * h <= 34_000_000
        else { throw EditorFailure("Invalid or oversized image in this project.") }
        return (w, h)
    }

    // Normalize orientation and omit source metadata and file references.
    static func importImage(_ data: Data) throws -> Data {
        let formats = [UTType.png, .jpeg, .heic, .tiff, .webP]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              formats.contains(where: { $0.identifier == type }),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int,
              let h = info[kCGImagePropertyPixelHeight] as? Int,
              (1...32_768).contains(w), (1...32_768).contains(h), w * h <= 120_000_000
        else { throw EditorFailure("Choose a PNG, JPEG, HEIC, WebP or TIFF image up to 120 megapixels.") }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(8192, Int(sqrt(34_000_000 / Double(w * h)) * Double(max(w,h))))
        ]
        let result = NSMutableData()
        let format = type == UTType.jpeg.identifier ? UTType.jpeg : .png
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithData(result, format.identifier as CFString, 1, nil)
        else { throw EditorFailure("The image could not be decoded.") }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw EditorFailure("Could not prepare the image.") }
        return result as Data
    }

    static func validateVideo(_ data: Data) throws {
        guard data.count > 16, data[4..<8].elementsEqual("ftyp".utf8) else {
            throw EditorFailure("Choose a valid MP4 file.")
        }
    }

    static func adding(_ source: URL, to project: EditorProject) throws -> EditorProject {
        let url = try mediaURL(for: source)
        let ext = url.pathExtension.lowercased()
        let bytes = try read(url, limit: Self.modelExtensions.contains(ext) ? 16 * 1024 * 1024 : EditorProject.maxMedia)
        let name = String(url.deletingPathExtension().lastPathComponent.prefix(90))
        let media: EditorAsset
        var layer: EditorLayer
        switch ext {
        case "obj", "glb", "fbx":
            switch ext {
            case "fbx": media = EditorAsset(kind: .model, bytes: try EditorFBX.mesh(bytes))
            case "glb": media = try EditorMesh.glbAsset(bytes)
            default: media = EditorAsset(kind: .model, bytes: try EditorMesh.obj(bytes))
            }
            layer = .make(.model, name: name)
            if let rig = media.rig, !rig.clips.isEmpty {
                layer.modelMotion = EditorModelMotion()
                layer.speed = 0
            }
            layer.pose.width = min(95, 70 * Double(project.scene.height) / Double(project.scene.width))
            layer.pose.height = min(95, layer.pose.width * Double(project.scene.width) / Double(project.scene.height))
        case "mp4", "m4v":
            try validateVideo(bytes)
            media = EditorAsset(kind: .video, bytes: bytes)
            layer = .make(.video, name: name)
        default:
            let image = try importImage(bytes)
            media = EditorAsset(kind: .image, bytes: image)
            layer = .make(.image, name: name)
            let size = try imageSize(image)
            let ratio = Double(size.width * project.scene.height) / Double(size.height * project.scene.width)
            layer.pose.width = max(1, min(100, 100 * ratio))
            layer.pose.height = max(1, min(100, 100 / ratio))
        }
        let id = UUID()
        var output = project
        output.assets[id.uuidString] = media
        layer.asset = id
        output.scene.layers.insert(layer, at: 0)
        try output.validate()
        return output
    }

    static let modelExtensions = ["obj", "glb", "fbx"]
}
