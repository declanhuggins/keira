import AVFoundation
import CoreMedia
import CoreVideo

enum VideoWallpaperColorPolicy {
    static func playbackAsset(for url: URL) async -> AVAsset {
        let original = AVURLAsset(url: url)
        // An invalid local container can leave AVMutableMovie's async track
        // request without a completion callback. Probe the original URL asset
        // before opening an editable movie, including on cancelled imports.
        guard url.isFileURL, !Task.isCancelled,
              (try? await original.load(.isPlayable)) == true, !Task.isCancelled
        else { return original }

        // Change only the in-memory sample description. The movie still refers
        // to the original compressed samples, so playback stays on AVPlayer.
        let movie = AVMutableMovie(url: url, options: [
            AVMovieReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
        ])
        do {
            let tracks = try await movie.loadTracks(withMediaType: .video)
            guard tracks.count == 1, let track = tracks.first else { return original }
            let descriptions = try await track.load(.formatDescriptions)
            guard descriptions.count == 1, let description = descriptions.first,
                  let replacement = sdrDescription(for: description) else { return original }

            try Task.checkCancellation()
            track.replaceFormatDescription(description, with: replacement)
            if let snapshot = movie.copy() as? AVMovie, try await snapshot.load(.isPlayable) {
                return snapshot
            }
        } catch {
            // Unsupported containers retain the ordinary AVURLAsset path.
        }
        return original
    }

    static func sdrDescription(for description: CMVideoFormatDescription) -> CMVideoFormatDescription? {
        guard CMFormatDescriptionGetMediaType(description) == kCMMediaType_Video,
              CMFormatDescriptionGetMediaSubType(description) == kCMVideoCodecType_H264,
              var extensions = CMFormatDescriptionGetExtensions(description) as? [String: Any],
              extensions[kCMFormatDescriptionExtension_ICCProfile as String] == nil,
              extensions[kCMFormatDescriptionExtension_GammaLevel as String] == nil else { return nil }

        // Wallpaper Engine presents SDR video code values directly on an
        // sRGB desktop. Applying the broadcast transfer a second time lifts
        // the midtones. Preserve the source's YCbCr decoding matrix and range.
        let matrixKey = kCMFormatDescriptionExtension_YCbCrMatrix as String
        let primariesKey = kCMFormatDescriptionExtension_ColorPrimaries as String
        let transferKey = kCMFormatDescriptionExtension_TransferFunction as String
        let matrix = extensions[matrixKey] as? String
        let untagged = extensions[matrixKey] == nil &&
            extensions[primariesKey] == nil && extensions[transferKey] == nil
        if !untagged {
            let knownMatrix = matrix == kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String ||
                matrix == kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String
            let primaries = extensions[primariesKey] as? String
            let knownPrimaries = extensions[primariesKey] == nil ||
                primaries == kCVImageBufferColorPrimaries_ITU_R_709_2 as String ||
                primaries == kCVImageBufferColorPrimaries_EBU_3213 as String ||
                primaries == kCVImageBufferColorPrimaries_SMPTE_C as String
            let broadcastSDR = extensions[transferKey] == nil ||
                extensions[transferKey] as? String == kCVImageBufferTransferFunction_ITU_R_709_2 as String
            guard knownMatrix, knownPrimaries, broadcastSDR else { return nil }
        }

        let size = CMVideoFormatDescriptionGetDimensions(description)
        guard size.width > 0, size.height > 0 else { return nil }
        // AVMutableMovie prefers verbatim entries if present, including over
        // a newly assigned transfer function. Keep the codec configuration.
        extensions.removeValue(forKey: kCMFormatDescriptionExtension_VerbatimSampleDescription as String)
        extensions.removeValue(forKey: kCMFormatDescriptionExtension_VerbatimISOSampleEntry as String)
        extensions[primariesKey] = kCVImageBufferColorPrimaries_ITU_R_709_2
        extensions[transferKey] = kCMFormatDescriptionTransferFunction_sRGB
        if untagged {
            // Untagged desktop previews switch at the SD scan-line limit,
            // even for a narrow portrait or a very wide cropped movie.
            extensions[matrixKey] = size.height <= 576
                ? kCVImageBufferYCbCrMatrix_ITU_R_601_4
                : kCVImageBufferYCbCrMatrix_ITU_R_709_2
        }

        var corrected: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_H264,
            width: size.width,
            height: size.height,
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &corrected
        )
        return status == noErr ? corrected : nil
    }
}
