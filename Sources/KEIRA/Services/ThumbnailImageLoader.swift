import CoreGraphics
import Foundation
import ImageIO

/// Loads project previews away from the main actor and shares resized thumbnails
/// between every view that displays the same file.
actor ThumbnailImageLoader {
    enum Quality: Hashable, Sendable {
        case low
        case high
    }

    typealias Decoder = @Sendable (_ url: URL, _ maxPixelSize: Int) -> CGImage?

    struct MemoryCacheHit: Sendable {
        let image: CGImage
        let quality: Quality
    }

    static let shared = ThumbnailImageLoader(
        cacheDirectoryURL: defaultCacheDirectoryURL
    )

    private final class CacheEntry: NSObject {
        let image: CGImage
        let fingerprint: FileFingerprint

        init(image: CGImage, fingerprint: FileFingerprint) {
            self.image = image
            self.fingerprint = fingerprint
        }
    }

    private final class MemoryCache: @unchecked Sendable {
        private let lock = NSLock()
        private let storage = NSCache<NSString, CacheEntry>()

        init(totalCostLimit: Int, countLimit: Int) {
            storage.totalCostLimit = max(1, totalCostLimit)
            storage.countLimit = max(1, countLimit)
        }

        func image(forKey key: NSString, fingerprint: FileFingerprint) -> CGImage? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = storage.object(forKey: key) else { return nil }
            guard entry.fingerprint == fingerprint else {
                storage.removeObject(forKey: key)
                return nil
            }
            return entry.image
        }

        /// Returns the latest pixels stored for a source and quality tier
        /// without touching the file system. The asynchronous load path still
        /// validates the entry's fingerprint before treating it as current.
        func image(forKey key: NSString) -> CGImage? {
            lock.lock()
            defer { lock.unlock() }
            return storage.object(forKey: key)?.image
        }

        func fingerprint(forKey key: NSString, matching image: CGImage) -> FileFingerprint? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = storage.object(forKey: key),
                  entry.image === image else { return nil }
            return entry.fingerprint
        }

        func insert(
            _ image: CGImage,
            fingerprint: FileFingerprint,
            key: NSString,
            cost: Int
        ) {
            lock.lock()
            defer { lock.unlock() }
            storage.setObject(
                CacheEntry(image: image, fingerprint: fingerprint),
                forKey: key,
                cost: cost
            )
        }

        func removeAllImages() {
            lock.lock()
            defer { lock.unlock() }
            storage.removeAllObjects()
        }
    }

    /// A tiny, explicit LRU for previews that are currently presented in a
    /// persistent surface such as the inspector. Unlike `NSCache`, these
    /// entries are not discarded under ordinary cache pressure, so rebuilding
    /// a SwiftUI subtree cannot turn an already-rendered hero back into a
    /// placeholder while the library is decoding other thumbnails.
    private final class PinnedCache: @unchecked Sendable {
        private let lock = NSLock()
        private let countLimit: Int
        private var storage: [NSString: CacheEntry] = [:]
        private var recency: [NSString] = []

        init(countLimit: Int) {
            self.countLimit = max(1, countLimit)
        }

        func image(forKey key: NSString, fingerprint: FileFingerprint) -> CGImage? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = storage[key], entry.fingerprint == fingerprint else {
                removeLocked(key)
                return nil
            }
            markRecentlyUsedLocked(key)
            return entry.image
        }

        func image(forKey key: NSString) -> CGImage? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = storage[key] else { return nil }
            markRecentlyUsedLocked(key)
            return entry.image
        }

        func fingerprint(forKey key: NSString, matching image: CGImage) -> FileFingerprint? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = storage[key], entry.image === image else { return nil }
            return entry.fingerprint
        }

        func insert(_ image: CGImage, fingerprint: FileFingerprint, key: NSString) {
            lock.lock()
            defer { lock.unlock() }
            storage[key] = CacheEntry(image: image, fingerprint: fingerprint)
            markRecentlyUsedLocked(key)
            while storage.count > countLimit, let oldest = recency.first {
                removeLocked(oldest)
            }
        }

        func removeAllImages() {
            lock.lock()
            defer { lock.unlock() }
            storage.removeAll(keepingCapacity: false)
            recency.removeAll(keepingCapacity: false)
        }

        private func markRecentlyUsedLocked(_ key: NSString) {
            recency.removeAll { $0 == key }
            recency.append(key)
        }

        private func removeLocked(_ key: NSString) {
            storage.removeValue(forKey: key)
            recency.removeAll { $0 == key }
        }
    }

    private struct FileFingerprint: Equatable, Sendable {
        let modificationDate: Date?
        let fileSize: Int?

        var cacheComponent: String {
            let timestamp = modificationDate?.timeIntervalSince1970.bitPattern ?? 0
            return "\(timestamp)-\(fileSize ?? -1)"
        }
    }

    /// Serializes thumbnail-cache maintenance away from the loader actor. A
    /// Dispatch queue is used instead of awaiting another actor so enqueueing a
    /// write never waits behind an earlier PNG encode. Generation checks make
    /// cache removal a barrier: work submitted before removal either finishes
    /// before the directory is deleted or becomes a no-op afterward.
    private final class DiskCacheWriter: @unchecked Sendable {
        private let queue = DispatchQueue(
            label: "com.keiraengine.keira.thumbnail-disk-cache",
            qos: .utility
        )
        private let cacheDirectoryURL: URL
        private let maximumDiskBytes: Int
        private let maximumDiskEntries: Int

        /// Accessed only from `queue`.
        private var activeGeneration: UInt64 = 0
        private var diskWritesSincePrune = 0

        init(
            cacheDirectoryURL: URL,
            maximumDiskBytes: Int,
            maximumDiskEntries: Int
        ) {
            self.cacheDirectoryURL = cacheDirectoryURL
            self.maximumDiskBytes = maximumDiskBytes
            self.maximumDiskEntries = maximumDiskEntries
        }

        func schedulePersist(_ image: CGImage, to url: URL, generation: UInt64) {
            queue.async { [self] in
                autoreleasepool {
                    guard generation == activeGeneration else { return }
                    persist(image, to: url)
                }
            }
        }

        func scheduleTouch(_ url: URL, generation: UInt64) {
            queue.async { [self] in
                guard generation == activeGeneration else { return }
                Self.touch(url)
            }
        }

        func removeAll(generation: UInt64) async {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    // A stale removal must not roll the writer back to an older
                    // generation if callers issue two removals close together.
                    if generation >= activeGeneration {
                        activeGeneration = generation
                        diskWritesSincePrune = 0
                        try? FileManager.default.removeItem(at: cacheDirectoryURL)
                    }
                    continuation.resume()
                }
            }
        }

        /// Test and shutdown barrier for work already submitted to the queue.
        func waitUntilIdle() async {
            await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume()
                }
            }
        }

        private func persist(_ image: CGImage, to url: URL) {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                data,
                "public.png" as CFString,
                1,
                nil
            ) else { return }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return }

            do {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try (data as Data).write(to: url, options: .atomic)
                diskWritesSincePrune += 1
                if diskWritesSincePrune >= 24 {
                    diskWritesSincePrune = 0
                    pruneDiskCacheIfNeeded()
                }
            } catch {
                // A missing or read-only cache must never prevent a preview.
            }
        }

        private func pruneDiskCacheIfNeeded() {
            let keys: Set<URLResourceKey> = [
                .contentModificationDateKey,
                .fileSizeKey,
                .isRegularFileKey,
            ]
            guard let urls = try? FileManager.default.contentsOfDirectory(
                at: cacheDirectoryURL,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            ) else { return }

            let entries = urls.compactMap { url -> (url: URL, date: Date, size: Int)? in
                guard let values = try? url.resourceValues(forKeys: keys),
                      values.isRegularFile == true else { return nil }
                return (url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
            }
            var remainingBytes = entries.reduce(0) { partial, entry in
                let (sum, overflow) = partial.addingReportingOverflow(entry.size)
                return overflow ? Int.max : sum
            }
            var remainingCount = entries.count

            for entry in entries.sorted(by: { $0.date < $1.date })
            where remainingBytes > maximumDiskBytes || remainingCount > maximumDiskEntries {
                if (try? FileManager.default.removeItem(at: entry.url)) != nil {
                    remainingBytes = max(0, remainingBytes - entry.size)
                    remainingCount -= 1
                }
            }
        }

        private static func touch(_ url: URL) {
            try? FileManager.default.setAttributes(
                [.modificationDate: Date()],
                ofItemAtPath: url.path
            )
        }
    }

    private static let defaultCacheDirectoryURL = FileManager.default.urls(
        for: .cachesDirectory,
        in: .userDomainMask
    ).first?.appendingPathComponent("com.keiraengine.keira/Thumbnails-v2", isDirectory: true)

    nonisolated private let memoryCache: MemoryCache
    nonisolated private let pinnedCache: PinnedCache
    nonisolated private let lowPixelSize: Int
    nonisolated private let highPixelSize: Int
    private let decoder: Decoder
    private let cacheDirectoryURL: URL?
    private let diskCacheWriter: DiskCacheWriter?
    private var diskCacheGeneration: UInt64 = 0

    init(
        maxPixelSize: Int = 512,
        lowPixelSize: Int = 128,
        totalCostLimit: Int = 96 * 1_024 * 1_024,
        countLimit: Int = 320,
        pinnedCountLimit: Int = 8,
        cacheDirectoryURL: URL? = nil,
        maximumDiskBytes: Int = 256 * 1_024 * 1_024,
        maximumDiskEntries: Int = 4_096,
        decoder: @escaping Decoder = ThumbnailImageLoader.decodeThumbnail
    ) {
        highPixelSize = max(1, maxPixelSize)
        self.lowPixelSize = min(max(1, lowPixelSize), highPixelSize)
        self.decoder = decoder
        self.cacheDirectoryURL = cacheDirectoryURL
        if let cacheDirectoryURL {
            diskCacheWriter = DiskCacheWriter(
                cacheDirectoryURL: cacheDirectoryURL,
                maximumDiskBytes: max(1, maximumDiskBytes),
                maximumDiskEntries: max(1, maximumDiskEntries)
            )
        } else {
            diskCacheWriter = nil
        }
        memoryCache = MemoryCache(
            totalCostLimit: totalCostLimit,
            countLimit: countLimit
        )
        pinnedCache = PinnedCache(countLimit: pinnedCountLimit)
    }

    /// Thread-safe lookup for callers that explicitly need synchronous source
    /// validation. SwiftUI presentation should use `bestMemoryCachedImage` so
    /// view construction never waits on file metadata.
    nonisolated func memoryCachedImage(
        for url: URL,
        quality: Quality
    ) -> CGImage? {
        let normalizedURL = url.standardizedFileURL
        let fingerprint = Self.fingerprint(for: normalizedURL)
        return memoryCachedImage(
            for: normalizedURL,
            fingerprint: fingerprint,
            quality: quality
        )
    }

    /// Returns the sharpest already-decoded representation without crossing
    /// the actor, yielding a frame, or consulting the file system. This is a
    /// presentation fast path: `image(for:quality:)` validates the fingerprint
    /// asynchronously and replaces these pixels if the source has changed.
    nonisolated func bestMemoryCachedImage(for url: URL) -> MemoryCacheHit? {
        let normalizedURL = url.standardizedFileURL
        if let image = memoryCache.image(
            forKey: Self.memoryKey(
                for: normalizedURL,
                pixelSize: pixelSize(for: .high)
            )
        ) {
            return MemoryCacheHit(image: image, quality: .high)
        }
        if let image = memoryCache.image(
            forKey: Self.memoryKey(
                for: normalizedURL,
                pixelSize: pixelSize(for: .low)
            )
        ) {
            return MemoryCacheHit(image: image, quality: .low)
        }
        return nil
    }

    /// Synchronously returns the latest image deliberately retained for a
    /// persistent presentation surface without consulting the file system.
    /// `pinnedImage(for:quality:)` remains available when a caller explicitly
    /// needs fingerprint validation.
    nonisolated func bestPinnedImage(for url: URL) -> MemoryCacheHit? {
        let normalizedURL = url.standardizedFileURL
        if let image = pinnedCache.image(
            forKey: Self.memoryKey(
                for: normalizedURL,
                pixelSize: pixelSize(for: .high)
            )
        ) {
            return MemoryCacheHit(image: image, quality: .high)
        }
        if let image = pinnedCache.image(
            forKey: Self.memoryKey(
                for: normalizedURL,
                pixelSize: pixelSize(for: .low)
            )
        ) {
            return MemoryCacheHit(image: image, quality: .low)
        }
        return nil
    }

    /// Validates a pinned representation against current source metadata.
    /// Persistent SwiftUI surfaces use `bestPinnedImage(for:)` for first paint,
    /// then the asynchronous loader validates and refreshes it.
    nonisolated func pinnedImage(
        for url: URL,
        quality: Quality
    ) -> CGImage? {
        let normalizedURL = url.standardizedFileURL
        let fingerprint = Self.fingerprint(for: normalizedURL)
        return validatedPinnedImage(
            for: normalizedURL,
            fingerprint: fingerprint,
            quality: quality
        )
    }

    /// Keeps a bounded strong reference for a persistent presentation surface.
    /// Normal grid thumbnails never call this and remain freely evictable.
    nonisolated func pinImage(
        _ image: CGImage,
        for url: URL,
        quality: Quality
    ) {
        let normalizedURL = url.standardizedFileURL
        let key = Self.memoryKey(
            for: normalizedURL,
            pixelSize: pixelSize(for: quality)
        )
        // A normal ProjectPreview pins the exact image the loader just cached,
        // so carry its already-computed fingerprint across without another
        // metadata read on the UI path. The identity check prevents an older
        // image from borrowing a replacement entry's newer fingerprint.
        let fingerprint = memoryCache.fingerprint(forKey: key, matching: image)
            ?? pinnedCache.fingerprint(forKey: key, matching: image)
            ?? Self.fingerprint(for: normalizedURL)
        pinnedCache.insert(image, fingerprint: fingerprint, key: key)
    }

    /// Pins pixels only when they still have an exact identity match in one of
    /// this loader's caches. ProjectPreview uses this race-safe path: if a
    /// replacement won the cache key between first paint and pinning, the old
    /// pixels must not be labeled with the replacement file's fingerprint.
    nonisolated func pinCachedImage(
        _ image: CGImage,
        for url: URL,
        quality: Quality
    ) {
        let normalizedURL = url.standardizedFileURL
        let key = Self.memoryKey(
            for: normalizedURL,
            pixelSize: pixelSize(for: quality)
        )
        guard let fingerprint = memoryCache.fingerprint(forKey: key, matching: image)
            ?? pinnedCache.fingerprint(forKey: key, matching: image) else { return }
        pinnedCache.insert(image, fingerprint: fingerprint, key: key)
    }

    /// Actor isolation deliberately permits only one ImageIO decode at a time.
    /// Resize-driven lazy-grid churn can otherwise enqueue hundreds of stale,
    /// memory-heavy jobs before their view tasks have a chance to cancel.
    func image(for url: URL, quality: Quality = .high) async -> CGImage? {
        let normalizedURL = url.standardizedFileURL
        let fingerprint = Self.fingerprint(for: normalizedURL)
        let pixelSize = pixelSize(for: quality)
        let memoryKey = Self.memoryKey(
            for: normalizedURL,
            pixelSize: pixelSize
        )

        if let cached = memoryCache.image(forKey: memoryKey, fingerprint: fingerprint) {
            return cached
        }

        guard !Task.isCancelled else { return nil }

        if quality == .high, let diskURL = diskCacheURL(
            for: normalizedURL,
            fingerprint: fingerprint,
            pixelSize: pixelSize
        ), let image = Self.decodeThumbnail(url: diskURL, maxPixelSize: pixelSize) {
            guard !Task.isCancelled else { return nil }
            cacheImage(image, fingerprint: fingerprint, key: memoryKey)
            diskCacheWriter?.scheduleTouch(
                diskURL,
                generation: diskCacheGeneration
            )
            return image
        }

        guard !Task.isCancelled else { return nil }
        let image = decoder(normalizedURL, pixelSize)
        guard !Task.isCancelled else { return nil }

        if let image {
            cacheImage(image, fingerprint: fingerprint, key: memoryKey)
            // The first-paint tier is intentionally memory-only. The sharper
            // tier is the reusable on-disk representation, and its PNG encode
            // is serialized on a utility queue so it cannot delay this result.
            if quality == .high, let diskURL = diskCacheURL(
                for: normalizedURL,
                fingerprint: fingerprint,
                pixelSize: pixelSize
            ) {
                diskCacheWriter?.schedulePersist(
                    image,
                    to: diskURL,
                    generation: diskCacheGeneration
                )
            }
        }
        return image
    }

    /// Validates every cached tier for a source with one off-main metadata
    /// lookup, removing stale evictable and pinned entries before returning the
    /// sharpest current image. Animated previews use this after their no-stat
    /// first paint so an in-place replacement cannot repeatedly resurrect an
    /// older high-quality frame.
    func validatedBestCachedImage(for url: URL) -> MemoryCacheHit? {
        let normalizedURL = url.standardizedFileURL
        let fingerprint = Self.fingerprint(for: normalizedURL)
        let highKey = Self.memoryKey(
            for: normalizedURL,
            pixelSize: pixelSize(for: .high)
        )
        let lowKey = Self.memoryKey(
            for: normalizedURL,
            pixelSize: pixelSize(for: .low)
        )

        // Evaluate all four lookups before choosing a result: each lookup also
        // evicts a fingerprint mismatch from its respective cache.
        let pinnedHigh = pinnedCache.image(forKey: highKey, fingerprint: fingerprint)
        let memoryHigh = memoryCache.image(forKey: highKey, fingerprint: fingerprint)
        let pinnedLow = pinnedCache.image(forKey: lowKey, fingerprint: fingerprint)
        let memoryLow = memoryCache.image(forKey: lowKey, fingerprint: fingerprint)

        if let image = pinnedHigh ?? memoryHigh {
            return MemoryCacheHit(image: image, quality: .high)
        }
        if let image = pinnedLow ?? memoryLow {
            return MemoryCacheHit(image: image, quality: .low)
        }
        return nil
    }

    func removeAllImages() {
        memoryCache.removeAllImages()
        pinnedCache.removeAllImages()
    }

    func removeDiskCache() async {
        guard let diskCacheWriter else { return }
        diskCacheGeneration &+= 1
        memoryCache.removeAllImages()
        pinnedCache.removeAllImages()
        await diskCacheWriter.removeAll(generation: diskCacheGeneration)
    }

    /// Waits for disk work already submitted by this loader. Production image
    /// requests never await this; it is useful for deterministic maintenance
    /// and tests that create a second loader immediately after a write.
    func waitForPendingDiskOperations() async {
        await diskCacheWriter?.waitUntilIdle()
    }

    nonisolated private func pixelSize(for quality: Quality) -> Int {
        switch quality {
        case .low: lowPixelSize
        case .high: highPixelSize
        }
    }

    private func cacheImage(_ image: CGImage, fingerprint: FileFingerprint, key: NSString) {
        memoryCache.insert(
            image,
            fingerprint: fingerprint,
            key: key,
            cost: Self.decodedCost(of: image)
        )
    }

    nonisolated private func memoryCachedImage(
        for normalizedURL: URL,
        fingerprint: FileFingerprint,
        quality: Quality
    ) -> CGImage? {
        memoryCache.image(
            forKey: Self.memoryKey(
                for: normalizedURL,
                pixelSize: pixelSize(for: quality)
            ),
            fingerprint: fingerprint
        )
    }

    nonisolated private func validatedPinnedImage(
        for normalizedURL: URL,
        fingerprint: FileFingerprint,
        quality: Quality
    ) -> CGImage? {
        pinnedCache.image(
            forKey: Self.memoryKey(
                for: normalizedURL,
                pixelSize: pixelSize(for: quality)
            ),
            fingerprint: fingerprint
        )
    }

    private func diskCacheURL(
        for sourceURL: URL,
        fingerprint: FileFingerprint,
        pixelSize: Int
    ) -> URL? {
        guard let cacheDirectoryURL else { return nil }
        // Bypass GIF posters cached when we always displayed frame zero.
        let variant = sourceURL.pathExtension.lowercased() == "gif" ? "|poster-v2" : ""
        let identity = "\(sourceURL.path)|\(fingerprint.cacheComponent)|\(pixelSize)\(variant)"
        let filename = "\(Self.stableHash(identity))-\(pixelSize).png"
        return cacheDirectoryURL.appendingPathComponent(filename, isDirectory: false)
    }

    private static func memoryKey(
        for url: URL,
        pixelSize: Int
    ) -> NSString {
        "\(url.path)|\(pixelSize)" as NSString
    }

    private static func decodedCost(of image: CGImage) -> Int {
        let (cost, overflow) = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
        return overflow ? Int.max : cost
    }

    private static func fingerprint(for url: URL) -> FileFingerprint {
        let values = try? url.resourceValues(forKeys: [
            .contentModificationDateKey,
            .fileSizeKey,
        ])
        return FileFingerprint(
            modificationDate: values?.contentModificationDate,
            fileSize: values?.fileSize
        )
    }

    private static func stableHash(_ value: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }

    private static func decodeThumbnail(url: URL, maxPixelSize: Int) -> CGImage? {
        let sourceOptions = [
            kCGImageSourceShouldCache: false
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
            return nil
        }

        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary
        let first = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions)
        guard url.pathExtension.lowercased() == "gif" else { return first }
        let lastIndex = CGImageSourceGetCount(source) - 1
        guard lastIndex > 0 else { return first }
        if let first, !isBlankPoster(first) { return first }

        // Some Workshop GIFs start with a black or transparent frame. Limit
        // both the number of probes and how far ImageIO must composite.
        for probe in [1, 2, 4, 8, 16, 32] {
            guard !Task.isCancelled else { return nil }
            let index = min(probe, lastIndex)
            if let candidate = CGImageSourceCreateThumbnailAtIndex(source, index, thumbnailOptions),
               !isBlankPoster(candidate) {
                return candidate
            }
            if index == lastIndex { break }
        }
        return first
    }

    private static func isBlankPoster(_ image: CGImage) -> Bool {
        // Sample over black so transparent pixels don't count as artwork.
        let side = 16
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ), let data = context.data else { return false }
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        context.clear(bounds)
        context.draw(image, in: bounds)
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        for offset in stride(from: 0, to: side * side * 4, by: 4) {
            if max(pixels[offset], pixels[offset + 1], pixels[offset + 2]) > 8 { return false }
        }
        return true
    }
}
