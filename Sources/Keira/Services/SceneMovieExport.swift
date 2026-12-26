import AppKit
@preconcurrency import AVFoundation
import CoreImage
import ImageIO
import IOSurface
import UniformTypeIdentifiers

enum SceneMovieExport: Sendable {
    case livePhoto, android
    var frameCount: Int { self == .livePhoto ? 90 : 300 }
    var size: CGSize { CGSize(width: 1080, height: 1920) }

    @MainActor static func choose(_ format: Self, project: WallpaperProject, store: WallpaperStore) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.message = format == .livePhoto
            ? "Save a 3-second Live Photo pair. Import the JPEG and MOV together in Photos."
            : "Save a 10-second silent portrait MP4 for Android video wallpaper players."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let progress = NSAlert()
        progress.messageText = "Exporting \(project.title)"
        progress.informativeText = "Rendering a portrait copy. Your desktop will stay as it is."
        let bar = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 280, height: 16))
        bar.isIndeterminate = false
        bar.maxValue = Double(format.frameCount)
        progress.accessoryView = bar
        progress.addButton(withTitle: "Cancel")
        guard let parent = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let job = Task { @MainActor in
            let session = PreviewSceneSession()
            let id = UUID().uuidString
            let destination = folder.appendingPathComponent("Keira-\(id)", isDirectory: true)
            let stage = folder.appendingPathComponent(".Keira-\(id)", isDirectory: true)
            defer {
                session.runtime.stopAndRelease()
                if progress.window.sheetParent != nil { parent.endSheet(progress.window, returnCode: .OK) }
            }
            do {
                let surface = try await session.start(project, store: store, size: format.size)
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
                                                       attributes: [.posixPermissions: 0o700])
                defer { try? FileManager.default.removeItem(at: stage) }
                let encoder = SceneMovieWriter()
                let monitor: @MainActor @Sendable (Int) throws -> Void = { completed in
                    guard session.runtime.isRunning else { throw SceneOutputError.surface }
                    bar.doubleValue = Double(completed)
                }
                try await encoder.write(format, directory: stage, surfaceID: IOSurfaceGetID(surface), progress: monitor)
                try Task.checkCancellation()
                try FileManager.default.moveItem(at: stage, to: destination)
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch {
                if !Task.isCancelled {
                    parent.endSheet(progress.window, returnCode: .OK)
                    _ = await NSAlert(error: error).beginSheetModal(for: parent)
                }
            }
        }
        progress.beginSheetModal(for: parent) { response in
            if response != .OK { job.cancel() }
        }
    }
}

/// Keep GPU copies, JPEG encoding and H.264 compression off the UI thread.
/// Deadlines are absolute so writer latency doesn't accumulate between frames.
actor SceneMovieWriter {
    func write(_ format: SceneMovieExport, directory: URL, surfaceID: UInt32,
               progress: @MainActor @Sendable (Int) throws -> Void) async throws {
        let width = Int(format.size.width), height = Int(format.size.height)
        guard let surface = IOSurfaceLookup(surfaceID),
              IOSurfaceGetWidth(surface) == width, IOSurfaceGetHeight(surface) == height,
              IOSurfaceGetPixelFormat(surface) == kCVPixelFormatType_32BGRA else { throw SceneOutputError.surface }
        let live = format == .livePhoto
        let identifier = UUID().uuidString
        let url = directory.appendingPathComponent(live ? "Keira.mov" : "Keira.mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: live ? .mov : .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000, AVVideoExpectedSourceFrameRateKey: 30]
        ])
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: String]
        ])
        guard writer.canAdd(input) else { throw SceneOutputError.encoding }
        writer.add(input)
        let metadata = live ? try Self.liveMetadata(writer, identifier: identifier) : nil
        guard writer.startWriting() else { throw writer.error ?? SceneOutputError.encoding }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        if let metadata { try Self.markStill(metadata, frame: format.frameCount / 2) }
        guard let pool = adaptor.pixelBufferPool else { throw SceneOutputError.encoding }
        let context = CIContext(options: [.cacheIntermediates: false])
        let start = ContinuousClock.now
        for frame in 0..<format.frameCount {
            try await Task.sleep(until: start.advanced(by: .nanoseconds(Int64(frame) * 1_000_000_000 / 30)),
                                 clock: .continuous)
            try Task.checkCancellation()
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else { throw SceneOutputError.stalled }
                try await Task.sleep(for: .milliseconds(5))
            }
            try autoreleasepool {
                var buffer: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                      let buffer else { throw SceneOutputError.encoding }
                context.render(CIImage(ioSurface: surface), to: buffer)
                if live && frame == format.frameCount / 2 {
                    let image = CIImage(cvPixelBuffer: buffer)
                    guard let still = context.createCGImage(image, from: image.extent) else { throw SceneOutputError.encoding }
                    try Self.writePhoto(still, identifier: identifier, url: directory.appendingPathComponent("Keira.jpg"))
                }
                guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 30))
                else { throw writer.error ?? SceneOutputError.encoding }
            }
            try await progress(frame + 1)
        }
        writer.endSession(atSourceTime: CMTime(value: Int64(format.frameCount), timescale: 30))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? SceneOutputError.encoding }
    }

    static func writePhoto(_ still: CGImage, identifier: String, url: URL) throws {
        guard let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw SceneOutputError.encoding }
        CGImageDestinationAddImage(output, still, [
            kCGImagePropertyMakerAppleDictionary: ["17": identifier], kCGImageDestinationLossyCompressionQuality: 0.96
        ] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { throw SceneOutputError.encoding }
    }

    static func liveMetadata(_ writer: AVAssetWriter, identifier: String) throws -> AVAssetWriterInputMetadataAdaptor {
        let id = AVMutableMetadataItem()
        id.keySpace = .quickTimeMetadata
        id.key = AVMetadataKey.quickTimeMetadataKeyContentIdentifier as NSString
        id.value = identifier as NSString
        id.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [id]
        let spec: [CFString: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier: "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType: kCMMetadataBaseDataType_SInt8
        ]
        var description: CMMetadataFormatDescription?
        guard CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [spec] as CFArray, formatDescriptionOut: &description
        ) == noErr, let description else { throw SceneOutputError.encoding }
        let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
        guard writer.canAdd(input) else { throw SceneOutputError.encoding }
        let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
        writer.add(input)
        return adaptor
    }

    static func markStill(_ adaptor: AVAssetWriterInputMetadataAdaptor, frame: Int) throws {
        let marker = AVMutableMetadataItem()
        marker.keySpace = .quickTimeMetadata
        marker.key = "com.apple.quicktime.still-image-time" as NSString
        marker.value = 0 as NSNumber
        marker.dataType = kCMMetadataBaseDataType_SInt8 as String
        let time = CMTimeRange(start: CMTime(value: Int64(frame), timescale: 30), duration: CMTime(value: 1, timescale: 30))
        guard adaptor.append(AVTimedMetadataGroup(items: [marker], timeRange: time)) else { throw SceneOutputError.encoding }
        adaptor.assetWriterInput.markAsFinished()
    }
}
