// SPDX-License-Identifier: MIT

import AVFoundation
import CoreImage
import Foundation
import SceneInput
import os

/// One video-only decoder driven by the scene clock. No audio output, display
/// link or independent player clock is started for a material texture.
final class SceneVideo {
    // Wallpaper Engine samples decoded SDR video like the other sRGB artwork.
    // A second broadcast transfer lifts the midtones before grading and bloom.
    // Leave explicit profiles, wide-gamut and HDR conversions to Core Image.
    static func useDesktopTransfer(_ metadata: [String: Any]) -> Bool {
        guard metadata[kCMFormatDescriptionExtension_ICCProfile as String] == nil,
              metadata[kCMFormatDescriptionExtension_GammaLevel as String] == nil else { return false }
        func matches(_ key: CFString, _ allowed: CFString...) -> Bool {
            guard let value = metadata[key as String] else { return true }
            return allowed.contains { $0 as String == value as? String }
        }
        return matches(kCMFormatDescriptionExtension_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2,
                       kCVImageBufferColorPrimaries_SMPTE_C, kCVImageBufferColorPrimaries_EBU_3213) &&
            matches(kCMFormatDescriptionExtension_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                    kCVImageBufferYCbCrMatrix_ITU_R_601_4) &&
            matches(kCMFormatDescriptionExtension_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2)
    }

    let first: CIImage
    private let source: MovieBytes
    private let movie: MovieDescriptor
    private var stream: MovieStream
    private var current: CIImage
    private var position = 0.0
    private var damaged = false

    convenience init(data: Data, remaining: inout Int) throws {
        try self.init(source: MovieBytes(data), cost: data.count, remaining: &remaining)
    }

    convenience init(slice: SceneMovieSlice, remaining: inout Int) throws {
        try self.init(source: MovieBytes(slice), cost: slice.residentBytes, remaining: &remaining)
    }

    private init(source: MovieBytes, cost encoded: Int, remaining: inout Int) throws {
        guard encoded <= remaining else { throw SceneDrawingError.budget("movie bytes") }
        let movie = try source.describe()
        // Original, current, lookahead and one frame being handed off to Core Image.
        let cost = encoded + movie.width * movie.height * 16
        guard cost <= remaining else { throw SceneDrawingError.budget("movie buffers") }
        let stream = try MovieStream(movie, start: 0)
        self.source = source
        self.movie = movie
        self.stream = stream
        first = stream.image
        current = first
        remaining -= cost
    }

    func frame(at time: Double) -> CIImage {
        guard time.isFinite, time >= 0 else { return first }
        let next = time.truncatingRemainder(dividingBy: movie.duration)
        if next == position { return current }
        if damaged && next > position {
            position = next
            return current
        }
        do {
            if next < position || next - position > 0.5 {
                stream = try MovieStream(movie, start: next)
            }
            try stream.advance(to: next)
            current = stream.image
            position = next
            damaged = false
        } catch {
            // Avoid reopening a damaged stream on every display tick. A seek
            // back to an earlier position, including a new loop, can recover.
            position = next
            damaged = true
        }
        return current
    }
}

/// AVFoundation can request only ranges of a validated local movie. The private
/// identifier is unrelated to the authored path. There is no file extraction,
/// network fallback or playlist support.
private final class MovieBytes: NSObject, AVAssetResourceLoaderDelegate, Sendable {
    private let count: Int
    private let read: @Sendable (Int, Int) throws -> Data
    private let address = URL(string: "keira-memory://asset/\(UUID().uuidString).mp4")!

    init(_ data: Data) {
        count = data.count
        read = { offset, length in
            let start = data.startIndex + offset
            return data[start..<(start + length)]
        }
    }

    init(_ slice: SceneMovieSlice) {
        count = slice.count
        read = { try slice.read(offset: $0, length: $1) }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard request.request.url == address else {
            request.finishLoading(with: SceneDrawingError.invalid("movie reference"))
            return true
        }
        if let info = request.contentInformationRequest {
            info.contentType = AVFileType.mp4.rawValue
            info.contentLength = Int64(count)
            info.isByteRangeAccessSupported = true
        }
        if let range = request.dataRequest {
            let start = range.currentOffset
            guard range.requestedOffset >= 0, start >= range.requestedOffset, start <= count,
                  range.requestedLength >= 0 else {
                request.finishLoading(with: SceneDrawingError.invalid("movie range"))
                return true
            }
            let available = count - Int(start)
            let requested = max(0, range.requestedLength - Int(start - range.requestedOffset))
            let size = range.requestsAllDataToEndOfResource ? available : min(requested, available)
            var position = Int(start)
            let end = position + size
            do {
                while position < end {
                    if request.isCancelled { return true }
                    let length = min(end - position, SceneMovieSlice.chunkLimit)
                    try autoreleasepool { range.respond(with: try read(position, length)) }
                    position += length
                }
            } catch {
                request.finishLoading(with: error)
                return true
            }
        }
        request.finishLoading()
        return true
    }

    func describe() throws -> MovieDescriptor {
        let asset = AVURLAsset(url: address, options: [
            AVURLAssetOverrideMIMETypeKey: "video/mp4",
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetShouldSupportAliasDataReferencesKey: false,
            AVURLAssetAllowsCellularAccessKey: false,
            AVURLAssetAllowsConstrainedNetworkAccessKey: false,
            AVURLAssetAllowsExpensiveNetworkAccessKey: false
        ])
        asset.resourceLoader.setDelegate(self, queue: DispatchQueue(label: "Keira.MovieBytes"))
        // Graph construction is synchronous. Keep AVFoundation metadata and
        // resource callbacks off the caller's queue and bound startup latency.
        let result = OSAllocatedUnfairLock<Result<MovieDescriptor, Error>?>(initialState: nil)
        let ready = DispatchSemaphore(value: 0)
        let task = Task.detached {
            defer { ready.signal() }
            do {
                let info = try await MovieDescriptor(asset: asset)
                result.withLock { $0 = .success(info) }
            } catch {
                result.withLock { $0 = .failure(error) }
            }
        }
        guard ready.wait(timeout: .now() + 4) == .success,
              let outcome = result.withLock({ $0 }) else {
            task.cancel()
            asset.cancelLoading()
            throw SceneDrawingError.invalid("movie metadata timeout")
        }
        return try outcome.get()
    }
}

// AVAssetTrack lacks Sendable. Its owning asset is immutable and the metadata
// task publishes it exactly once, then only the serial render queue uses it.
private struct MovieDescriptor: @unchecked Sendable {
    let asset: AVURLAsset
    let track: AVAssetTrack
    let width: Int
    let height: Int
    let duration: Double
    let transform: CGAffineTransform
    let colorSpace: CGColorSpace?

    init(asset: AVURLAsset) async throws {
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard tracks.count == 1, let track = tracks.first else {
            throw SceneDrawingError.unsupported("movie video tracks")
        }
        let duration = try await asset.load(.duration).seconds
        let (size, rotation, fps, descriptions) = try await track.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions
        )
        guard (0.001...3600).contains(duration), (0...240).contains(fps),
              let w = Int(exactly: size.width), let h = Int(exactly: size.height),
              (1...8192).contains(w), (1...8192).contains(h), w * h <= 16_777_216,
              descriptions.count == 1, let description = descriptions.first,
              [kCMVideoCodecType_H264, kCMVideoCodecType_HEVC].contains(CMFormatDescriptionGetMediaSubType(description)),
              [rotation.a, rotation.b, rotation.c, rotation.d].allSatisfy({ [0, -1, 1].contains($0) }),
              abs(rotation.a * rotation.d - rotation.b * rotation.c) == 1 else {
            throw SceneDrawingError.unsupported("movie format or dimensions")
        }
        let encoded = CMVideoFormatDescriptionGetDimensions(description)
        guard encoded.width > 0, encoded.height > 0, encoded.width <= 8192, encoded.height <= 8192,
              Int(encoded.width) * Int(encoded.height) <= 16_777_216 else {
            throw SceneDrawingError.budget("movie dimensions")
        }
        self.asset = asset
        self.track = track
        self.duration = duration
        let metadata = CMFormatDescriptionGetExtensions(description) as? [String: Any]
        colorSpace = metadata.map(SceneVideo.useDesktopTransfer) == true ? CGColorSpace(name: CGColorSpace.sRGB) : nil
        width = w
        height = h
        // Track matrices describe top-left pixels. CIImage has a bottom-left origin.
        transform = CGAffineTransform(a: rotation.a, b: -rotation.b, c: -rotation.c, d: rotation.d, tx: 0, ty: 0)
    }
}

private final class MovieStream {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let movie: MovieDescriptor
    private var pending: (time: Double, image: CIImage)?
    private(set) var image = CIImage.empty()

    init(_ movie: MovieDescriptor, start: Double) throws {
        self.movie = movie
        reader = try AVAssetReader(asset: movie.asset)
        output = AVAssetReaderTrackOutput(track: movie.track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw SceneDrawingError.unsupported("movie output") }
        reader.add(output)
        if start > 0 {
            reader.timeRange = CMTimeRange(
                start: CMTime(seconds: start, preferredTimescale: 60000), duration: .positiveInfinity
            )
        }
        guard reader.startReading(), let first = try sample() else {
            throw SceneDrawingError.invalid("movie first frame")
        }
        image = first.image
        pending = try sample()
    }

    deinit { reader.cancelReading() }

    func advance(to seconds: Double) throws {
        var count = 0
        while let next = pending, next.time <= seconds {
            count += 1
            guard count <= 128 else { throw SceneDrawingError.budget("movie samples per frame") }
            image = next.image
            pending = try sample()
        }
    }

    private func sample() throws -> (time: Double, image: CIImage)? {
        guard let buffer = output.copyNextSampleBuffer() else {
            if let error = reader.error { throw error }
            return nil
        }
        let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
        guard time.isFinite, let pixels = CMSampleBufferGetImageBuffer(buffer),
              CVPixelBufferGetWidth(pixels) == movie.width, CVPixelBufferGetHeight(pixels) == movie.height else {
            throw SceneDrawingError.invalid("movie sample")
        }
        let options: [CIImageOption: Any] = movie.colorSpace.map { [.colorSpace: $0] } ?? [:]
        let image = CIImage(cvPixelBuffer: pixels, options: options).transformed(by: movie.transform)
        let origin = image.extent.origin
        return (time, image.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y)))
    }
}
