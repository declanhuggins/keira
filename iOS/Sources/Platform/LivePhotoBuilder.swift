import AVFoundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

struct LivePhotoResources: Sendable {
    let photoURL: URL
    let pairedVideoURL: URL
}

enum LivePhotoBuilderError: Error, LocalizedError {
    case missingVideoTrack
    case unsupportedVideo
    case imageGeneration
    case photoEncoding
    case reader
    case writer

    var errorDescription: String? {
        switch self {
        case .missingVideoTrack: "The wallpaper does not contain a compatible video track."
        case .unsupportedVideo: "The wallpaper video is too large or cannot be decoded safely on this iPhone."
        case .imageGeneration: "Keira could not create the Live Photo key frame."
        case .photoEncoding: "Keira could not encode the Live Photo still image."
        case .reader: "Keira could not read the wallpaper video."
        case .writer: "Keira could not create a paired Live Photo video."
        }
    }
}

enum LivePhotoBuilder {
    private static let maximumSourceDimension: CGFloat = 4_096
    private static let maximumSourcePixels: CGFloat = 16_777_216

    static func build(
        videoURL: URL,
        outputDirectory: URL,
        crop: WallpaperCrop = .default
    ) async throws -> LivePhotoResources {
        let identifier = UUID().uuidString
        let asset = AVURLAsset(url: videoURL)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = tracks.first else { throw LivePhotoBuilderError.missingVideoTrack }
        let profile = try await validatedProfile(for: videoTrack, crop: crop)
        let duration = try await asset.load(.duration)
        let clipDuration = min(duration, CMTime(seconds: 3, preferredTimescale: 600))
        guard clipDuration.seconds > 0 else { throw LivePhotoBuilderError.missingVideoTrack }
        let stillTime = CMTimeMultiplyByFloat64(clipDuration, multiplier: 0.5)
        let photoURL = outputDirectory.appendingPathComponent("\(identifier).jpg")
        let pairedVideoURL = outputDirectory.appendingPathComponent("\(identifier).mov")

        try FileManager.default.createDirectory(
            at: outputDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try await writePhoto(
            asset: asset,
            time: stillTime,
            maximumSize: profile.outputSize,
            crop: crop,
            assetIdentifier: identifier,
            outputURL: photoURL
        )
        try await writePairedVideo(
            asset: asset,
            videoTrack: videoTrack,
            profile: profile,
            duration: clipDuration,
            stillTime: stillTime,
            assetIdentifier: identifier,
            outputURL: pairedVideoURL
        )
        return LivePhotoResources(photoURL: photoURL, pairedVideoURL: pairedVideoURL)
    }

    static func canSafelyDecode(videoURL: URL) async -> Bool {
        do {
            let asset = AVURLAsset(url: videoURL)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                return false
            }
            _ = try await validatedProfile(for: track, crop: .default)
            return true
        } catch {
            return false
        }
    }

    private static func writePhoto(
        asset: AVAsset,
        time: CMTime,
        maximumSize: CGSize,
        crop: WallpaperCrop,
        assetIdentifier: String,
        outputURL: URL
    ) async throws {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maximumSourceDimension, height: maximumSourceDimension)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let cgImage: CGImage
        do { cgImage = try await generator.image(at: time).image }
        catch { throw LivePhotoBuilderError.imageGeneration }

        let rendered = await WallpaperPortraitRenderer.render(
            UIImage(cgImage: cgImage),
            targetSize: maximumSize,
            crop: crop
        )
        guard let renderedCGImage = rendered.cgImage,
              let destination = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { throw LivePhotoBuilderError.photoEncoding }
        let properties: [CFString: Any] = [
            kCGImagePropertyMakerAppleDictionary: ["17": assetIdentifier],
            kCGImageDestinationLossyCompressionQuality: 0.96,
        ]
        CGImageDestinationAddImage(destination, renderedCGImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw LivePhotoBuilderError.photoEncoding
        }
    }

    private static func writePairedVideo(
        asset: AVAsset,
        videoTrack: AVAssetTrack,
        profile: VideoProfile,
        duration: CMTime,
        stillTime: CMTime,
        assetIdentifier: String,
        outputURL: URL
    ) async throws {
        let reader: AVAssetReader
        let writer: AVAssetWriter
        do {
            reader = try AVAssetReader(asset: asset)
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        } catch {
            throw LivePhotoBuilderError.writer
        }
        reader.timeRange = CMTimeRange(start: .zero, duration: duration)

        let videoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: [videoTrack],
            videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            ]
        )
        videoOutput.videoComposition = videoComposition(
            track: videoTrack,
            profile: profile,
            duration: duration
        )
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw LivePhotoBuilderError.reader }
        reader.add(videoOutput)

        let videoInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: h264Settings(for: profile)
        )
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw LivePhotoBuilderError.writer }
        writer.add(videoInput)

        let contentIdentifier = AVMutableMetadataItem()
        contentIdentifier.keySpace = .quickTimeMetadata
        contentIdentifier.key = AVMetadataKey.quickTimeMetadataKeyContentIdentifier as NSString
        contentIdentifier.value = assetIdentifier as NSString
        contentIdentifier.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [contentIdentifier]

        let metadataSpecification: [CFString: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier:
                "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType:
                kCMMetadataBaseDataType_SInt8,
        ]
        var metadataDescription: CMMetadataFormatDescription?
        let metadataStatus = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [metadataSpecification] as CFArray,
            formatDescriptionOut: &metadataDescription
        )
        guard metadataStatus == noErr, let metadataDescription else {
            throw LivePhotoBuilderError.writer
        }
        let metadataInput = AVAssetWriterInput(
            mediaType: .metadata,
            outputSettings: nil,
            sourceFormatHint: metadataDescription
        )
        metadataInput.expectsMediaDataInRealTime = false
        let metadataAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metadataInput)
        guard writer.canAdd(metadataInput) else { throw LivePhotoBuilderError.writer }
        writer.add(metadataInput)

        guard writer.startWriting(), reader.startReading() else {
            throw LivePhotoBuilderError.writer
        }
        writer.startSession(atSourceTime: .zero)

        let stillImageTime = AVMutableMetadataItem()
        stillImageTime.keySpace = .quickTimeMetadata
        stillImageTime.key = "com.apple.quicktime.still-image-time" as NSString
        stillImageTime.value = 0 as NSNumber
        stillImageTime.dataType = kCMMetadataBaseDataType_SInt8 as String
        guard metadataAdaptor.append(AVTimedMetadataGroup(
            items: [stillImageTime],
            timeRange: CMTimeRange(
                start: stillTime,
                duration: CMTime(value: 1, timescale: 30)
            )
        )) else {
            reader.cancelReading()
            writer.cancelWriting()
            throw LivePhotoBuilderError.writer
        }
        metadataInput.markAsFinished()

        try await copySamples(
            videoOutput: videoOutput,
            videoInput: videoInput,
            audioOutput: nil,
            audioInput: nil,
            reader: reader,
            writer: writer
        )
    }

    private static func validatedProfile(
        for track: AVAssetTrack,
        crop: WallpaperCrop
    ) async throws -> VideoProfile {
        let isDecodable = try await track.load(.isDecodable)
        let naturalSize = try await track.load(.naturalSize)
        let preferredTransform = try await track.load(.preferredTransform)
        let nominalFrameRate = try await track.load(.nominalFrameRate)
        let transformedRect = CGRect(origin: .zero, size: naturalSize)
            .applying(preferredTransform)
            .standardized
        let displaySize = transformedRect.size
        guard isDecodable,
              naturalSize.width.isFinite, naturalSize.height.isFinite,
              displaySize.width.isFinite, displaySize.height.isFinite,
              naturalSize.width > 0, naturalSize.height > 0,
              displaySize.width > 0, displaySize.height > 0,
              naturalSize.width <= maximumSourceDimension,
              naturalSize.height <= maximumSourceDimension,
              naturalSize.width * naturalSize.height <= maximumSourcePixels else {
            throw LivePhotoBuilderError.unsupportedVideo
        }
        let outputSize = CGSize(width: 886, height: 1_920)
        return VideoProfile(
            transformedRect: transformedRect,
            preferredTransform: preferredTransform,
            outputSize: outputSize,
            frameRate: max(1, min(30, nominalFrameRate.isFinite ? nominalFrameRate : 30)),
            crop: crop
        )
    }

    private static func videoComposition(
        track: AVAssetTrack,
        profile: VideoProfile,
        duration: CMTime
    ) -> AVVideoComposition {
        let normalize = CGAffineTransform(
            translationX: -profile.transformedRect.minX,
            y: -profile.transformedRect.minY
        )
        let scale = CGAffineTransform(
            scaleX: profile.drawRect.width / profile.transformedRect.width,
            y: profile.drawRect.height / profile.transformedRect.height
        )
        let position = CGAffineTransform(
            translationX: profile.drawRect.minX,
            y: profile.drawRect.minY
        )
        var layerConfiguration = AVVideoCompositionLayerInstruction.Configuration(assetTrack: track)
        layerConfiguration.setTransform(
            profile.preferredTransform.concatenating(normalize).concatenating(scale).concatenating(position),
            at: .zero
        )
        let layer = AVVideoCompositionLayerInstruction(configuration: layerConfiguration)
        let instruction = AVVideoCompositionInstruction(configuration: .init(
            layerInstructions: [layer],
            timeRange: CMTimeRange(start: .zero, duration: duration)
        ))
        return AVVideoComposition(configuration: .init(
            frameDuration: CMTime(
                value: 1,
                timescale: CMTimeScale(profile.frameRate.rounded())
            ),
            instructions: [instruction],
            renderSize: profile.outputSize
        ))
    }

    private static func h264Settings(for profile: VideoProfile) -> [String: Any] {
        let pixels = Int(profile.outputSize.width * profile.outputSize.height)
        let bitRate = min(12_000_000, max(2_000_000, pixels * 4))
        return [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(profile.outputSize.width),
            AVVideoHeightKey: Int(profile.outputSize.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: Int(profile.frameRate.rounded()),
                AVVideoAllowFrameReorderingKey: false,
            ],
        ]
    }

    private static func copySamples(
        videoOutput: AVAssetReaderOutput,
        videoInput: AVAssetWriterInput,
        audioOutput: AVAssetReaderOutput?,
        audioInput: AVAssetWriterInput?,
        reader: AVAssetReader,
        writer: AVAssetWriter
    ) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let state = LivePhotoCopyState(
                pendingInputs: audioInput == nil ? 1 : 2,
                reader: reader,
                writer: writer,
                continuation: continuation
            )
            state.retainUntilCompletion()
            let queue = DispatchQueue(label: "com.keiraengine.ios.live-photo-writer")
            state.pump(output: videoOutput, input: videoInput, queue: queue)
            if let audioOutput, let audioInput {
                state.pump(output: audioOutput, input: audioInput, queue: queue)
            }
        }
    }
}

private struct VideoProfile {
    let transformedRect: CGRect
    let preferredTransform: CGAffineTransform
    let outputSize: CGSize
    let frameRate: Float

    var drawRect: CGRect {
        crop.drawRect(sourceSize: transformedRect.size, targetSize: outputSize)
    }

    let crop: WallpaperCrop
}

private final class LivePhotoCopyState: @unchecked Sendable {
    private let lock = NSLock()
    private var pendingInputs: Int
    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private var continuation: CheckedContinuation<Void, any Error>?
    private var lifetime: LivePhotoCopyState?
    private var completed = false

    init(
        pendingInputs: Int,
        reader: AVAssetReader,
        writer: AVAssetWriter,
        continuation: CheckedContinuation<Void, any Error>
    ) {
        self.pendingInputs = pendingInputs
        self.reader = reader
        self.writer = writer
        self.continuation = continuation
    }

    func retainUntilCompletion() {
        lock.withLock {
            lifetime = self
        }
    }

    func pump(output: AVAssetReaderOutput, input: AVAssetWriterInput, queue: DispatchQueue) {
        let safeOutput = UncheckedSendable(value: output)
        let safeInput = UncheckedSendable(value: input)
        input.requestMediaDataWhenReady(on: queue) { [weak self, safeOutput, safeInput] in
            guard let self else { return }
            while safeInput.value.isReadyForMoreMediaData {
                if let sample = safeOutput.value.copyNextSampleBuffer() {
                    guard safeInput.value.append(sample) else {
                        self.fail(self.writer.error ?? LivePhotoBuilderError.writer)
                        return
                    }
                } else {
                    safeInput.value.markAsFinished()
                    self.finishedInput()
                    return
                }
            }
        }
    }

    private func finishedInput() {
        lock.lock()
        pendingInputs -= 1
        let shouldFinish = pendingInputs == 0 && !completed
        if shouldFinish { completed = true }
        lock.unlock()
        guard shouldFinish else { return }
        writer.finishWriting { [weak self] in
            guard let self else { return }
            if self.writer.status == .completed, self.reader.status == .completed {
                self.resume(.success(()))
            } else {
                self.resume(.failure(self.writer.error ?? self.reader.error ?? LivePhotoBuilderError.writer))
            }
        }
    }

    private func fail(_ error: any Error) {
        lock.lock()
        guard !completed else { lock.unlock(); return }
        completed = true
        lock.unlock()
        reader.cancelReading()
        writer.cancelWriting()
        resume(.failure(error))
    }

    private func resume(_ result: Result<Void, any Error>) {
        let continuation = lock.withLock {
            let continuation = continuation
            self.continuation = nil
            lifetime = nil
            return continuation
        }
        continuation?.resume(with: result)
    }
}

private struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
}
