import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

enum DepthHEICExporterError: Error, LocalizedError {
    case unreadableImage
    case noSubject
    case destinationFailure

    var errorDescription: String? {
        switch self {
        case .unreadableImage: "Keira could not read the wallpaper artwork."
        case .noSubject: "Keira could not isolate a foreground subject in this artwork."
        case .destinationFailure: "Keira could not create a depth-aware HEIC file."
        }
    }
}

enum DepthHEICExporter {
    /// Keeps the RGBA decode, Vision mask, Float32 disparity plane, and HEIC
    /// encoder comfortably below the memory envelope of supported iPhones.
    private static let maximumWorkingDimension = 2_560

    static func write(imageAt sourceURL: URL, to destinationURL: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            let subject: DepthSubjectMask
            do {
                subject = try DepthSubjectMaskBuilder.build(
                    from: sourceURL,
                    maximumPixelSize: maximumWorkingDimension
                )
            } catch DepthSubjectMaskError.unreadableImage {
                throw DepthHEICExporterError.unreadableImage
            } catch DepthSubjectMaskError.noSubject {
                throw DepthHEICExporterError.noSubject
            } catch {
                throw DepthHEICExporterError.destinationFailure
            }
            try write(
                cgImage: subject.cgImage,
                mask: subject.pixelBuffer,
                to: destinationURL
            )
        }.value
    }

    /// Internal seam used by the deterministic app-target regression test.
    /// Production callers normally use `write(imageAt:to:)`, which creates the
    /// mask with Vision before entering this validated encoding path.
    static func write(
        cgImage: CGImage,
        mask: CVPixelBuffer,
        to destinationURL: URL
    ) throws {
        guard cgImage.width == CVPixelBufferGetWidth(mask),
              cgImage.height == CVPixelBufferGetHeight(mask) else {
            throw DepthHEICExporterError.destinationFailure
        }
        let disparity = try normalizedDisparityInfo(from: mask)
        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            UTType.heic.identifier as CFString,
            1,
            nil
        ) else { throw DepthHEICExporterError.destinationFailure }
        CGImageDestinationAddImage(
            destination,
            cgImage,
            [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary
        )
        CGImageDestinationAddAuxiliaryDataInfo(destination, disparity.type, disparity.info)
        guard CGImageDestinationFinalize(destination) else {
            throw DepthHEICExporterError.destinationFailure
        }
        try validateWrittenDepthImage(at: destinationURL, auxiliaryType: disparity.type)
    }

    /// Image I/O accepts a primitive auxiliary-data dictionary, but routing it
    /// through AVDepthData first is important. AVDepthData validates the map
    /// layout and emits the canonical representation Photos expects to retain
    /// when it imports the HEIC resource.
    private static func normalizedDisparityInfo(
        from mask: CVPixelBuffer
    ) throws -> (type: CFString, info: CFDictionary) {
        let raw = try makeDisparityInfo(from: mask)
        let depthData: AVDepthData
        do {
            depthData = try AVDepthData(fromDictionaryRepresentation: raw)
        } catch {
            throw DepthHEICExporterError.destinationFailure
        }

        var auxiliaryType: NSString?
        guard let normalized = depthData.dictionaryRepresentation(
            forAuxiliaryDataType: &auxiliaryType
        ), let auxiliaryType else {
            throw DepthHEICExporterError.destinationFailure
        }
        return (auxiliaryType as CFString, normalized as CFDictionary)
    }

    private static func makeDisparityInfo(
        from mask: CVPixelBuffer
    ) throws -> [AnyHashable: Any] {
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(mask) else {
            throw DepthHEICExporterError.destinationFailure
        }
        let width = CVPixelBufferGetWidth(mask)
        let height = CVPixelBufferGetHeight(mask)
        let sourceRowBytes = CVPixelBufferGetBytesPerRow(mask)
        let destinationRowBytes = width * MemoryLayout<Float32>.size
        var data = Data(count: destinationRowBytes * height)
        data.withUnsafeMutableBytes { destinationBytes in
            guard let destinationBase = destinationBytes.baseAddress else { return }
            for y in 0 ..< height {
                let sourceRow = baseAddress.advanced(by: y * sourceRowBytes)
                    .assumingMemoryBound(to: Float32.self)
                let destinationRow = destinationBase.advanced(by: y * destinationRowBytes)
                    .assumingMemoryBound(to: Float32.self)
                for x in 0 ..< width {
                    let foreground = max(0, min(1, sourceRow[x]))
                    destinationRow[x] = 0.2 + foreground * 0.8
                }
            }
        }
        let description: [AnyHashable: Any] = [
            kCGImagePropertyWidth: width,
            kCGImagePropertyHeight: height,
            kCGImagePropertyBytesPerRow: destinationRowBytes,
            kCGImagePropertyPixelFormat: kCVPixelFormatType_DisparityFloat32,
        ]
        return [
            kCGImageAuxiliaryDataInfoData: data,
            kCGImageAuxiliaryDataInfoDataDescription: description,
        ]
    }

    private static func validateWrittenDepthImage(
        at url: URL,
        auxiliaryType: CFString
    ) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) == 1,
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil,
              let auxiliary = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
                  source,
                  0,
                  auxiliaryType
              ) as? [AnyHashable: Any] else {
            throw DepthHEICExporterError.destinationFailure
        }
        do {
            _ = try AVDepthData(fromDictionaryRepresentation: auxiliary)
        } catch {
            throw DepthHEICExporterError.destinationFailure
        }
    }
}
