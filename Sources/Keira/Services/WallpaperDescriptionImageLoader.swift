import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct WallpaperDescriptionLoadedImage: @unchecked Sendable {
    let stillImage: CGImage
    let animationData: Data?

    // The static Workshop loader may only have a prefix. Keep the format
    // alongside the still so a hover never re-fetches a JPEG or PNG.
    var hasGIFPreview: Bool = false

    var isAnimated: Bool { animationData != nil }
}

/// URLSession normally follows redirects automatically. Workshop descriptions
/// are untrusted, so each destination must pass the same public HTTPS policy as
/// the original image before the redirect is followed.
final class WallpaperDescriptionImageSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // URLSession calls the delegates on a serial queue. Only registration
    // crosses queues, so protect the task lookup and keep buffers per transfer.
    private final class Transfer {
        let limit: Int
        let completion: CheckedContinuation<Data?, Never>
        var nextFrameCheck: Int
        var accepted = false
        var data = Data()

        init(limit: Int, firstFrameOnly: Bool, completion: CheckedContinuation<Data?, Never>) {
            nextFrameCheck = firstFrameOnly ? 16384 : .max
            self.limit = limit
            self.completion = completion
        }
    }

    private let lock = NSLock()
    private var transfers: [Int: Transfer] = [:]

    func data(for request: URLRequest, session: URLSession, limit: Int, firstFrameOnly: Bool = false) async -> Data? {
        let task = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let registered = lock.withLock {
                    guard !Task.isCancelled else { return false }
                    transfers[task.taskIdentifier] = Transfer(limit: limit, firstFrameOnly: firstFrameOnly, completion: continuation)
                    return true
                }
                if registered { task.resume() }
                else { continuation.resume(returning: nil) }
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let transfer = lock.withLock({ transfers[dataTask.taskIdentifier] }),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              response.expectedContentLength <= Int64(transfer.limit),
              response.mimeType?.lowercased().hasPrefix("image/") != false,
              http.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("image/") != false,
              let url = response.url else {
            completionHandler(.cancel)
            return
        }
        transfer.accepted = true
        // DNS lookups must not stall unrelated thumbnails on the delegate queue.
        DispatchQueue.global(qos: .userInitiated).async {
            completionHandler(WallpaperDescriptionRemoteImagePolicy.allowsResolvedTarget(url) ? .allow : .cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let transfer = lock.withLock({ transfers[dataTask.taskIdentifier] }) else { return }
        guard transfer.accepted, data.count <= transfer.limit - transfer.data.count else {
            transfer.accepted = false
            dataTask.cancel()
            return
        }
        transfer.data.append(data)
        // Steam can return an entire animation even for a resized static tile.
        // Probe at exponentially spaced offsets. Leave rich descriptions intact.
        guard transfer.data.count >= transfer.nextFrameCheck else { return }
        guard transfer.data.starts(with: "GIF8".utf8) else {
            transfer.nextFrameCheck = .max
            return
        }
        let source = CGImageSourceCreateIncremental(nil)
        while transfer.nextFrameCheck <= transfer.data.count {
            let prefix = transfer.data.prefix(transfer.nextFrameCheck)
            transfer.nextFrameCheck *= 2
            CGImageSourceUpdateData(source, prefix as CFData, false)
            // Some GIFs report incomplete until the trailer, even after
            // ImageIO has parsed the next frame's descriptor.
            let frames = CGImageSourceGetCount(source)
            // Leave room for a complete second frame when the GIF opens
            // on black. The final descriptor can still have partial pixels.
            let completeFrames = frames > 0 && CGImageSourceGetStatusAtIndex(source, frames - 1) == .statusComplete
                ? frames : frames - 1
            if completeFrames >= 2 || (completeFrames >= 1 && prefix.count >= 128 * 1024) {
                finishPreview(prefix, task: dataTask)
                return
            }
        }
    }

    private func finishPreview(_ prefix: Data, task dataTask: URLSessionDataTask) {
        // Remove before cancellation so didComplete cannot deliver a second result.
        guard let transfer = lock.withLock({ transfers.removeValue(forKey: dataTask.taskIdentifier) }) else { return }
        dataTask.cancel()
        transfer.completion.resume(returning: prefix)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let transfer = lock.withLock({ transfers.removeValue(forKey: task.taskIdentifier) }) else { return }
        transfer.completion.resume(returning: error == nil && transfer.accepted && !transfer.data.isEmpty
                                  ? transfer.data : nil)
    }

    func validatedRedirectRequest(_ request: URLRequest) -> URLRequest? {
        guard let url = request.url,
              WallpaperDescriptionRemoteImagePolicy.allowsResolvedTarget(url) else {
            return nil
        }
        return request
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(validatedRedirectRequest(request))
    }
}

/// Bounded image loader for the safe image blocks accepted by the Workshop
/// description parser. Remote data is streamed with an explicit byte ceiling,
/// then downsampled before it reaches SwiftUI.
actor WallpaperDescriptionImageLoader {
    static let shared = WallpaperDescriptionImageLoader()

    private final class CacheEntry: NSObject {
        let content: WallpaperDescriptionLoadedImage

        init(_ content: WallpaperDescriptionLoadedImage) {
            self.content = content
        }
    }

    private enum LoadError: Error {
        case invalidResponse
        case tooLarge
    }

    // NSCache supports concurrent lookups. Entries are immutable, so SwiftUI
    // can paint a hit without first scheduling a task on the loader actor.
    private final class ImageCache: @unchecked Sendable {
        let storage = NSCache<NSString, CacheEntry>()
    }
    private nonisolated let cache = ImageCache()

    private final class Transfer {
        var task: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<WallpaperDescriptionLoadedImage?, Never>] = [:]
    }
    private var transfers: [URL: Transfer] = [:]

    private let maximumDownloadBytes: Int
    private let maximumPixelSize: Int
    private let retainsAnimation: Bool
    private let sessionDelegate: WallpaperDescriptionImageSessionDelegate
    private let session: URLSession

    init(
        maximumDownloadBytes: Int = 8 * 1_024 * 1_024,
        maximumPixelSize: Int = 1_200,
        cacheCostLimit: Int = 48 * 1_024 * 1_024,
        cacheCountLimit: Int = 24,
        maximumConnectionsPerHost: Int = 2,
        retainsAnimation: Bool = true,
        protocolClasses: [AnyClass]? = nil
    ) {
        self.maximumDownloadBytes = max(1, maximumDownloadBytes)
        self.retainsAnimation = retainsAnimation
        self.maximumPixelSize = max(1, maximumPixelSize)
        let configuration = URLSessionConfiguration.ephemeral
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.httpMaximumConnectionsPerHost = max(1, maximumConnectionsPerHost)
        let sessionDelegate = WallpaperDescriptionImageSessionDelegate()
        self.sessionDelegate = sessionDelegate
        session = URLSession(
            configuration: configuration,
            delegate: sessionDelegate,
            delegateQueue: nil
        )
        cache.storage.totalCostLimit = max(1, cacheCostLimit)
        cache.storage.countLimit = max(1, cacheCountLimit)
    }

    func image(for source: WallpaperDescriptionDocument.ImageSource) async -> CGImage? {
        await content(for: source)?.stillImage
    }

    nonisolated func cachedImage(for url: URL) -> CGImage? {
        cachedContent(for: url)?.stillImage
    }

    nonisolated func cachedContent(for url: URL) -> WallpaperDescriptionLoadedImage? {
        cache.storage.object(forKey: url.absoluteString as NSString)?.content
    }

    /// Join an existing grid request without starting a second download
    /// when a preview was opened directly in the inspector.
    func cachedOrLoadingImage(for url: URL) async -> CGImage? {
        guard transfers[url] != nil else { return cachedImage(for: url) }
        return await image(for: .remote(url))
    }

    /// Leave connections free for visible cards. Prefetch is best-effort
    /// and uses the same cancellation and validation path as a normal tile.
    func prefetch(_ url: URL) async {
        guard transfers.count < 2, transfers[url] == nil, cachedImage(for: url) == nil else { return }
        _ = await image(for: .remote(url))
    }

    func content(
        for source: WallpaperDescriptionDocument.ImageSource
    ) async -> WallpaperDescriptionLoadedImage? {
        guard !Task.isCancelled else { return nil }
        if let cached = cache.storage.object(forKey: source.url.absoluteString as NSString) {
            return cached.content
        }
        guard case let .remote(url) = source else { return await load(source) }

        // A shelf, search result and inspector can all need the same bytes.
        // A disappearing card releases only its own interest in the transfer.
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if let active = transfers[url] {
                    active.waiters[id] = continuation
                    return
                }
                let transfer = Transfer()
                transfer.waiters[id] = continuation
                transfers[url] = transfer
                transfer.task = Task {
                    let result = await load(source)
                    guard transfers[url] === transfer else { return }
                    transfers[url] = nil
                    for waiter in transfer.waiters.values { waiter.resume(returning: result) }
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id, for: url) }
        }
    }

    private func cancelWaiter(_ id: UUID, for url: URL) {
        guard let transfer = transfers[url],
              let waiter = transfer.waiters.removeValue(forKey: id) else { return }
        waiter.resume(returning: nil)
        if transfer.waiters.isEmpty {
            transfers[url] = nil
            transfer.task?.cancel()
        }
    }

    private func load(_ source: WallpaperDescriptionDocument.ImageSource) async -> WallpaperDescriptionLoadedImage? {
        guard !Task.isCancelled else { return nil }
        let data: Data
        switch source {
        case let .local(url):
            do {
                data = try localImageData(from: url)
            } catch {
                return nil
            }
        case let .remote(url):
            let targetIsAllowed = await Task.detached(priority: .utility) {
                WallpaperDescriptionRemoteImagePolicy.allowsResolvedTarget(url)
            }.value
            guard targetIsAllowed else { return nil }
            guard !Task.isCancelled, let downloaded = await remoteImageData(from: url) else { return nil }
            data = downloaded
        }

        guard !Task.isCancelled else { return nil }
        let decoded = await Task.detached(priority: Task.currentPriority) { [maximumPixelSize, retainsAnimation] in
            Self.decodeImageContent(data: data, maximumPixelSize: maximumPixelSize, retainsAnimation: retainsAnimation)
        }.value
        guard let content = decoded, !Task.isCancelled else { return nil }
        cache.storage.setObject(
            CacheEntry(content),
            forKey: source.url.absoluteString as NSString,
            cost: Self.cacheCost(of: content)
        )
        return content
    }

    private func remoteImageData(from url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.setValue("image/avif,image/webp,image/png,image/jpeg,image/gif,image/*;q=0.8", forHTTPHeaderField: "Accept")
        return await sessionDelegate.data(for: request, session: session, limit: maximumDownloadBytes,
                                          firstFrameOnly: !retainsAnimation)
    }

    private func localImageData(from url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true,
              let fileSize = values.fileSize,
              fileSize > 0 else {
            throw LoadError.invalidResponse
        }
        guard fileSize <= maximumDownloadBytes else { throw LoadError.tooLarge }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        data.reserveCapacity(fileSize)
        while true {
            guard !Task.isCancelled else { throw CancellationError() }
            let remaining = maximumDownloadBytes - data.count
            guard remaining > 0 else {
                let extraByte = try handle.read(upToCount: 1) ?? Data()
                guard extraByte.isEmpty else { throw LoadError.tooLarge }
                break
            }
            let chunk = try handle.read(upToCount: min(64 * 1_024, remaining)) ?? Data()
            guard !chunk.isEmpty else { break }
            data.append(chunk)
        }
        guard !data.isEmpty else { throw LoadError.invalidResponse }
        return data
    }

    private static func decodeImageContent(
        data: Data,
        maximumPixelSize: Int,
        retainsAnimation: Bool
    ) -> WallpaperDescriptionLoadedImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return nil }
        guard var stillImage = thumbnail(from: source, maximumPixelSize: maximumPixelSize) else {
            return nil
        }
        let sourceType = CGImageSourceGetType(source) as String?
        if !retainsAnimation, sourceType == UTType.gif.identifier, isBlack(stillImage) {
            // Limit work even for tiny GIFs with thousands of frames.
            let count = CGImageSourceGetCount(source)
            for index in (0..<count).dropFirst().prefix(7) {
                if let candidate = thumbnail(from: source, maximumPixelSize: maximumPixelSize, index: index),
                   !isBlack(candidate) {
                    stillImage = candidate
                    break
                }
            }
        }
        let animationData = retainsAnimation && sourceType == UTType.gif.identifier && CGImageSourceGetCount(source) > 1
            ? data
            : nil
        return WallpaperDescriptionLoadedImage(
            stillImage: stillImage,
            animationData: animationData,
            hasGIFPreview: sourceType == UTType.gif.identifier && supportsPreviewAnimation(source)
        )
    }

    // NSImageView plays the original frames, unlike the downsampled still.
    // Check both the streamed prefix and the complete GIF before mounting it.
    private static func supportsPreviewAnimation(_ source: CGImageSource) -> Bool {
        let count = CGImageSourceGetCount(source)
        guard (2...600).contains(count),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...2048).contains(width), (1...2048).contains(height) else { return false }
        return width * height * count <= 64 * 1024 * 1024
    }

    private static func isBlack(_ image: CGImage) -> Bool {
        // Composite transparency over black and preserve even dim artwork.
        var pixels = [UInt8](repeating: 0, count: 16 * 16)
        return pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 16, height: 16,
                                          bitsPerComponent: 8, bytesPerRow: 16,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            return buffer.allSatisfy { $0 <= 2 }
        }
    }

    private static func thumbnail(from source: CGImageSource, maximumPixelSize: Int, index: Int = 0) -> CGImage? {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, index, options)
    }

    private static func decodedCost(of image: CGImage) -> Int {
        let (cost, overflow) = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
        return overflow ? Int.max : cost
    }

    private static func cacheCost(of content: WallpaperDescriptionLoadedImage) -> Int {
        let decoded = decodedCost(of: content.stillImage)
        let (cost, overflow) = decoded.addingReportingOverflow(content.animationData?.count ?? 0)
        return overflow ? Int.max : cost
    }
}
