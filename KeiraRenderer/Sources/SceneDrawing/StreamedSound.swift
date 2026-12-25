// SPDX-License-Identifier: MIT
import AVFoundation
import UniformTypeIdentifiers
import SceneInput

/// A unique local resource, never an authored URL. Only validated Layer III
/// and native FLAC ranges are admitted. No file extraction or redirects.
final class AudioRanges: NSObject, AVAssetResourceLoaderDelegate, Sendable {
    private let bytes: SceneAudioSlice
    private let url: URL
    private let queue = DispatchQueue(label: "Keira.AudioRanges", qos: .utility)

    init(_ bytes: SceneAudioSlice) {
        self.bytes = bytes
        let ext = bytes.format == .flac ? "flac" : "mp3"
        url = URL(string: "keira-audio://local/\(UUID().uuidString).\(ext)")!
    }

    func asset() -> AVURLAsset {
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetOverrideMIMETypeKey: bytes.format == .flac ? "audio/flac" : "audio/mpeg",
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetShouldSupportAliasDataReferencesKey: false,
            AVURLAssetAllowsCellularAccessKey: false,
            AVURLAssetAllowsConstrainedNetworkAccessKey: false,
            AVURLAssetAllowsExpensiveNetworkAccessKey: false
        ])
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard request.request.url == url else {
            request.finishLoading(with: SceneDrawingError.invalid("audio reference"))
            return true
        }
        if let info = request.contentInformationRequest {
            info.contentType = bytes.format == .flac ? UTType(filenameExtension: "flac")?.identifier : AVFileType.mp3.rawValue
            info.contentLength = Int64(bytes.count)
            info.isByteRangeAccessSupported = true
        }
        do {
            if let range = request.dataRequest {
                let start = range.currentOffset
                guard range.requestedOffset >= 0, start >= range.requestedOffset, start <= bytes.count,
                      range.requestedLength >= 0 else { throw SceneDrawingError.invalid("audio range") }
                var offset = Int(start)
                let wanted = max(0, range.requestedLength - Int(start - range.requestedOffset))
                let end = range.requestsAllDataToEndOfResource ? bytes.count : offset + min(wanted, bytes.count - offset)
                while offset < end {
                    if request.isCancelled { return true }
                    let length = min(SceneAudioSlice.chunkLimit, end - offset)
                    try autoreleasepool { range.respond(with: try bytes.read(offset: offset, length: length)) }
                    offset += length
                }
            }
            request.finishLoading()
        } catch { request.finishLoading(with: error) }
        return true
    }
}

@MainActor
final class StreamedSound {
    private let ranges: AudioRanges
    private let player: AVPlayer
    private let observations = Observations()
    private final class Observations {
        var tokens = [NSObjectProtocol]()
        deinit { for token in tokens { NotificationCenter.default.removeObserver(token) } }
    }

    init(_ bytes: SceneAudioSlice, ended: @escaping @MainActor @Sendable (StreamedSound, Bool) -> Void) {
        ranges = AudioRanges(bytes)
        let item = AVPlayerItem(asset: ranges.asset())
        item.preferredForwardBufferDuration = 2
        player = AVPlayer(playerItem: item)
        player.allowsExternalPlayback = false
        player.actionAtItemEnd = .pause
        for name in [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification] {
            let token = NotificationCenter.default.addObserver(forName: name, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let self { ended(self, name == AVPlayerItem.didPlayToEndTimeNotification) }
                }
            }
            observations.tokens.append(token)
        }
    }

    func apply(_ mix: SoundMix) {
        player.volume = mix.volume
        if mix.enabled { player.rate = mix.rate } else { player.pause() }
    }

    func rewind() { player.seek(to: .zero) }
    func stop() { player.pause(); player.replaceCurrentItem(with: nil) }
}
