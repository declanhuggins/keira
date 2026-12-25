import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import Keira

final class ThumbnailImageLoaderTests: XCTestCase {
    func testSequentialRequestsReuseCachedDecode() async throws {
        let image = try makeImage(width: 4, height: 3)
        let counter = LockedCounter()
        let loader = ThumbnailImageLoader(decoder: { _, _ in
            counter.increment()
            return image
        })
        let url = URL(fileURLWithPath: "/tmp/keira-thumbnail-cache.png")

        let first = await loader.image(for: url)
        let second = await loader.image(for: url)

        XCTAssertEqual(first?.width, 4)
        XCTAssertEqual(second?.height, 3)
        XCTAssertEqual(counter.value, 1)
    }

    func testDecodedImageIsAvailableThroughSynchronousMemoryLookup() async throws {
        let image = try makeImage(width: 8, height: 6)
        let loader = ThumbnailImageLoader(decoder: { _, _ in image })
        let url = URL(fileURLWithPath: "/tmp/keira-thumbnail-synchronous-hit.png")

        XCTAssertNil(loader.memoryCachedImage(for: url, quality: .high))
        _ = await loader.image(for: url, quality: .high)

        let directHit = loader.memoryCachedImage(for: url, quality: .high)
        let bestHit = loader.bestMemoryCachedImage(for: url)
        XCTAssertEqual(directHit?.width, 8)
        XCTAssertEqual(bestHit?.image.height, 6)
        XCTAssertEqual(bestHit?.quality, .high)
    }

    func testBestSynchronousMemoryLookupFallsBackToLowQuality() async throws {
        let image = try makeImage(width: 5, height: 4)
        let loader = ThumbnailImageLoader(decoder: { _, _ in image })
        let url = URL(fileURLWithPath: "/tmp/keira-thumbnail-low-memory-hit.png")

        _ = await loader.image(for: url, quality: .low)
        let hit = loader.bestMemoryCachedImage(for: url)

        XCTAssertEqual(hit?.image.width, 5)
        XCTAssertEqual(hit?.quality, .low)
    }

    func testBestMemoryLookupDoesNotSynchronouslyValidateChangedSource() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeiraThumbnailBestMemoryLookup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("preview.png")
        try Data([0]).write(to: url)

        let image = try makeImage(width: 9, height: 7)
        let loader = ThumbnailImageLoader(decoder: { _, _ in image })
        _ = await loader.image(for: url, quality: .high)

        try Data([0, 1, 2, 3]).write(to: url)

        let presentationHit = loader.bestMemoryCachedImage(for: url)
        XCTAssertEqual(presentationHit?.image.width, 9)
        XCTAssertEqual(presentationHit?.quality, .high)
        XCTAssertNil(loader.memoryCachedImage(for: url, quality: .high))
        XCTAssertNil(loader.bestMemoryCachedImage(for: url))
    }

    func testPinnedImageIsAvailableIndependentlyOfEvictableMemoryCache() throws {
        let image = try makeImage(width: 7, height: 5)
        let loader = ThumbnailImageLoader(pinnedCountLimit: 2)
        let url = URL(fileURLWithPath: "/tmp/keira-thumbnail-pinned-hit.png")

        loader.pinImage(image, for: url, quality: .high)

        XCTAssertNil(loader.memoryCachedImage(for: url, quality: .high))
        let hit = loader.bestPinnedImage(for: url)
        XCTAssertEqual(hit?.image.width, 7)
        XCTAssertEqual(hit?.image.height, 5)
        XCTAssertEqual(hit?.quality, .high)
    }

    func testPinnedImageCacheIsBoundedAndEvictsLeastRecentlyUsedEntry() throws {
        let image = try makeImage(width: 3, height: 2)
        let loader = ThumbnailImageLoader(pinnedCountLimit: 2)
        let first = URL(fileURLWithPath: "/tmp/keira-thumbnail-pinned-first.png")
        let second = URL(fileURLWithPath: "/tmp/keira-thumbnail-pinned-second.png")
        let third = URL(fileURLWithPath: "/tmp/keira-thumbnail-pinned-third.png")

        loader.pinImage(image, for: first, quality: .high)
        loader.pinImage(image, for: second, quality: .high)
        XCTAssertNotNil(loader.bestPinnedImage(for: first))
        loader.pinImage(image, for: third, quality: .high)

        XCTAssertNotNil(loader.bestPinnedImage(for: first))
        XCTAssertNil(loader.bestPinnedImage(for: second))
        XCTAssertNotNil(loader.bestPinnedImage(for: third))
    }

    func testChangedFileFingerprintInvalidatesPinnedImage() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeiraThumbnailPinnedFingerprint-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("preview.png")
        try Data([0]).write(to: url)

        let image = try makeImage(width: 4, height: 4)
        let loader = ThumbnailImageLoader()
        loader.pinImage(image, for: url, quality: .high)
        XCTAssertNotNil(loader.bestPinnedImage(for: url))
        XCTAssertNotNil(loader.pinnedImage(for: url, quality: .high))

        try Data([0, 1, 2, 3]).write(to: url)

        XCTAssertNotNil(loader.bestPinnedImage(for: url))
        XCTAssertNil(loader.pinnedImage(for: url, quality: .high))
        XCTAssertNil(loader.bestPinnedImage(for: url))
    }

    func testPinningLoadedImageReusesItsCachedFingerprint() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeiraThumbnailPinnedCachedFingerprint-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("preview.png")
        try Data([0]).write(to: url)

        let decoded = try makeImage(width: 6, height: 4)
        let loader = ThumbnailImageLoader(decoder: { _, _ in decoded })
        let loadedImage = await loader.image(for: url, quality: .high)
        let loaded = try XCTUnwrap(loadedImage)

        // If pinImage performs a second stat it will attach this new
        // fingerprint. Reusing the fingerprint from the exact cached CGImage
        // correctly leaves the pin stale until the async loader refreshes it.
        try Data([0, 1, 2, 3]).write(to: url)
        loader.pinImage(loaded, for: url, quality: .high)

        XCTAssertNotNil(loader.bestPinnedImage(for: url))
        XCTAssertNil(loader.pinnedImage(for: url, quality: .high))
        XCTAssertNil(loader.bestPinnedImage(for: url))
    }

    func testValidatedBestCacheEvictsStaleMemoryAndPinnedTiersTogether() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeiraThumbnailValidateAllTiers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("preview.gif")
        try Data([0]).write(to: url)

        let image = try makeImage(width: 8, height: 8)
        let loader = ThumbnailImageLoader(decoder: { _, _ in image })
        let loadedLow = await loader.image(for: url, quality: .low)
        let loadedHigh = await loader.image(for: url, quality: .high)
        let low = try XCTUnwrap(loadedLow)
        let high = try XCTUnwrap(loadedHigh)
        loader.pinCachedImage(low, for: url, quality: .low)
        loader.pinCachedImage(high, for: url, quality: .high)

        try Data([0, 1, 2, 3]).write(to: url)

        let validatedHit = await loader.validatedBestCachedImage(for: url)
        XCTAssertNil(validatedHit)
        XCTAssertNil(loader.bestMemoryCachedImage(for: url))
        XCTAssertNil(loader.bestPinnedImage(for: url))
    }

    func testPinCachedImageRefusesPixelsThatLostTheirCacheIdentity() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeiraThumbnailPinIdentityRace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("preview.png")
        try Data([0]).write(to: url)

        let oldImage = try makeImage(width: 4, height: 4)
        let replacementImage = try makeImage(width: 5, height: 5)
        let decodeCount = LockedCounter()
        let loader = ThumbnailImageLoader(decoder: { _, _ in
            decodeCount.increment()
            return decodeCount.value == 1 ? oldImage : replacementImage
        })
        let oldCandidate = await loader.image(for: url, quality: .high)
        let loadedOldImage = try XCTUnwrap(oldCandidate)

        try Data([0, 1, 2, 3]).write(to: url)
        _ = await loader.image(for: url, quality: .high)
        loader.pinCachedImage(loadedOldImage, for: url, quality: .high)

        XCTAssertNil(loader.bestPinnedImage(for: url))
        XCTAssertEqual(loader.bestMemoryCachedImage(for: url)?.image.width, 5)
    }

    func testConcurrentRequestsCoalesceIntoOneDecode() async throws {
        let image = try makeImage(width: 2, height: 2)
        let counter = LockedCounter()
        let loader = ThumbnailImageLoader(decoder: { _, _ in
            counter.increment()
            Thread.sleep(forTimeInterval: 0.05)
            return image
        })
        let url = URL(fileURLWithPath: "/tmp/keira-thumbnail-coalescing.png")

        async let first = loader.image(for: url)
        async let second = loader.image(for: url)
        let results = await (first, second)

        XCTAssertNotNil(results.0)
        XCTAssertNotNil(results.1)
        XCTAssertEqual(counter.value, 1)
    }

    func testConfiguredPixelLimitIsPassedToDecoder() async {
        let observedLimit = LockedCounter()
        let loader = ThumbnailImageLoader(maxPixelSize: 640, decoder: { _, maxPixelSize in
            observedLimit.set(maxPixelSize)
            return nil
        })

        _ = await loader.image(for: URL(fileURLWithPath: "/tmp/keira-thumbnail-size.png"))

        XCTAssertEqual(observedLimit.value, 640)
    }

    func testLowAndHighQualityRequestsUseTheirBoundedPixelSizes() async {
        let observedLimits = LockedValues<Int>()
        let loader = ThumbnailImageLoader(
            maxPixelSize: 640,
            lowPixelSize: 96,
            decoder: { _, maxPixelSize in
                observedLimits.append(maxPixelSize)
                return nil
            }
        )
        let url = URL(fileURLWithPath: "/tmp/keira-thumbnail-progressive.png")

        _ = await loader.image(for: url, quality: .low)
        _ = await loader.image(for: url, quality: .high)

        XCTAssertEqual(observedLimits.values, [96, 640])
    }

    func testDefaultProgressiveFirstPassUsesOneHundredTwentyEightPixels() async {
        let observedLimit = LockedCounter()
        let loader = ThumbnailImageLoader(decoder: { _, maxPixelSize in
            observedLimit.set(maxPixelSize)
            return nil
        })

        _ = await loader.image(
            for: URL(fileURLWithPath: "/tmp/keira-thumbnail-default-progressive.png"),
            quality: .low
        )

        XCTAssertEqual(observedLimit.value, 128)
    }

    func testResizedDiskCacheIsReusedAcrossLoaderInstances() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeiraThumbnailDiskTests-\(UUID().uuidString)", isDirectory: true)
        let cacheDirectory = directory.appendingPathComponent("cache", isDirectory: true)
        let sourceURL = directory.appendingPathComponent("preview.source")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: sourceURL)
        defer { try? FileManager.default.removeItem(at: directory) }

        let image = try makeImage(width: 24, height: 12)
        let firstDecodeCount = LockedCounter()
        let firstLoader = ThumbnailImageLoader(
            cacheDirectoryURL: cacheDirectory,
            decoder: { _, _ in
                firstDecodeCount.increment()
                return image
            }
        )
        let firstImage = await firstLoader.image(for: sourceURL)
        XCTAssertNotNil(firstImage)
        XCTAssertEqual(firstDecodeCount.value, 1)
        await firstLoader.waitForPendingDiskOperations()

        let secondDecodeCount = LockedCounter()
        let secondLoader = ThumbnailImageLoader(
            cacheDirectoryURL: cacheDirectory,
            decoder: { _, _ in
                secondDecodeCount.increment()
                return nil
            }
        )
        let restored = await secondLoader.image(for: sourceURL)

        XCTAssertEqual(restored?.width, 24)
        XCTAssertEqual(restored?.height, 12)
        XCTAssertEqual(secondDecodeCount.value, 0)
    }

    func testChangedSourceFingerprintDoesNotReuseStaleDiskThumbnail() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeiraThumbnailDiskInvalidation-\(UUID().uuidString)", isDirectory: true)
        let cacheDirectory = directory.appendingPathComponent("cache", isDirectory: true)
        let sourceURL = directory.appendingPathComponent("preview.source")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([1]).write(to: sourceURL)
        defer { try? FileManager.default.removeItem(at: directory) }

        let image = try makeImage(width: 16, height: 8)
        let firstLoader = ThumbnailImageLoader(
            cacheDirectoryURL: cacheDirectory,
            decoder: { _, _ in image }
        )
        let firstImage = await firstLoader.image(for: sourceURL)
        XCTAssertNotNil(firstImage)
        await firstLoader.waitForPendingDiskOperations()

        try Data([1, 2, 3, 4]).write(to: sourceURL)
        let secondDecodeCount = LockedCounter()
        let secondLoader = ThumbnailImageLoader(
            cacheDirectoryURL: cacheDirectory,
            decoder: { _, _ in
                secondDecodeCount.increment()
                return image
            }
        )
        let secondImage = await secondLoader.image(for: sourceURL)
        XCTAssertNotNil(secondImage)

        XCTAssertEqual(secondDecodeCount.value, 1)
    }

    func testRemoveDiskCacheIsABarrierForQueuedWrites() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeiraThumbnailDiskRemoval-\(UUID().uuidString)", isDirectory: true)
        let cacheDirectory = directory.appendingPathComponent("cache", isDirectory: true)
        let sourceURL = directory.appendingPathComponent("preview.source")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: sourceURL)
        defer { try? FileManager.default.removeItem(at: directory) }

        let image = try makeImage(width: 512, height: 512)
        let loader = ThumbnailImageLoader(
            cacheDirectoryURL: cacheDirectory,
            decoder: { _, _ in image }
        )

        let loaded = await loader.image(for: sourceURL, quality: .high)
        XCTAssertNotNil(loaded)
        await loader.removeDiskCache()
        await loader.waitForPendingDiskOperations()

        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheDirectory.path))
        XCTAssertNil(loader.bestMemoryCachedImage(for: sourceURL))
    }

    func testChangedFileAtSameURLInvalidatesOnlyThatCachedThumbnail() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeiraThumbnailFingerprintTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("preview.png")
        try Data([0]).write(to: url)

        let image = try makeImage(width: 2, height: 2)
        let counter = LockedCounter()
        let loader = ThumbnailImageLoader(decoder: { _, _ in
            counter.increment()
            return image
        })

        _ = await loader.image(for: url)
        _ = await loader.image(for: url)
        XCTAssertEqual(counter.value, 1)

        try Data([0, 1, 2, 3]).write(to: url)
        XCTAssertNil(loader.memoryCachedImage(for: url, quality: .high))
        _ = await loader.image(for: url)

        XCTAssertEqual(counter.value, 2)
    }

    func testCancelledQueuedRequestSkipsDecode() async throws {
        let image = try makeImage(width: 2, height: 2)
        let firstDecodeStarted = DispatchSemaphore(value: 0)
        let releaseFirstDecode = DispatchSemaphore(value: 0)
        let counter = LockedCounter()
        let loader = ThumbnailImageLoader(decoder: { url, _ in
            counter.increment()
            if url.lastPathComponent == "first.png" {
                firstDecodeStarted.signal()
                releaseFirstDecode.wait()
            }
            return image
        })

        let firstTask = Task {
            await loader.image(for: URL(fileURLWithPath: "/tmp/first.png"))
        }
        XCTAssertEqual(firstDecodeStarted.wait(timeout: .now() + 1), .success)

        let cancelledTask = Task {
            await loader.image(for: URL(fileURLWithPath: "/tmp/cancelled.png"))
        }
        cancelledTask.cancel()
        releaseFirstDecode.signal()

        _ = await firstTask.value
        let cancelledImage = await cancelledTask.value
        XCTAssertNil(cancelledImage)
        XCTAssertEqual(counter.value, 1)
    }

    func testDefaultDecoderDownsamplesImageIOResource() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeiraThumbnailTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceImage = try makeImage(width: 512, height: 256)
        let sourceURL = directory.appendingPathComponent("preview.png")
        guard let destination = CGImageDestinationCreateWithURL(
            sourceURL as CFURL,
            "public.png" as CFString,
            1,
            nil
        ) else {
            throw XCTSkip("ImageIO could not create a PNG destination")
        }
        CGImageDestinationAddImage(destination, sourceImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let loader = ThumbnailImageLoader(maxPixelSize: 128)
        let thumbnail = await loader.image(for: sourceURL)

        XCTAssertEqual(thumbnail?.width, 128)
        XCTAssertEqual(thumbnail?.height, 64)
    }

    func testAnimatedPostersSkipBlackLeadInAndSurviveDiskReload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("cache")
        let url = root.appendingPathComponent("preview.GIF")
        try writeGIF([0, 0, 0, 1], to: url)
        let loader = ThumbnailImageLoader(cacheDirectoryURL: cache)
        let low = await loader.image(for: url, quality: .low)
        let high = await loader.image(for: url, quality: .high)
        await loader.waitForPendingDiskOperations()
        let reader = ThumbnailImageLoader(cacheDirectoryURL: cache, decoder: { _, _ in nil })
        let restored = await reader.image(for: url)
        for image in [low, high, restored] {
            XCTAssertGreaterThan(try brightness(image), 240)
        }
    }

    func testAnimatedPosterKeepsUsableFirstFrameAndAllBlackFallback() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = ThumbnailImageLoader()
        for level: CGFloat in [0, 0.25] {
            let url = root.appendingPathComponent("preview-\(level).gif")
            try writeGIF([level, level == 0 ? 0 : 1], to: url)
            let image = await loader.image(for: url)
            XCTAssertEqual(try brightness(image), Int(level * 255), accuracy: 5)
        }
    }

    private func writeGIF(_ levels: [CGFloat], to url: URL) throws {
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
            url as CFURL, "com.compuserve.gif" as CFString, levels.count, nil
        ))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        for level in levels {
            context.setFillColor(red: level, green: level, blue: level, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func brightness(_ image: CGImage?) throws -> Int {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(try XCTUnwrap(image), in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Int(try XCTUnwrap(context.data).load(as: UInt8.self))
    }

    private func makeImage(width: Int, height: Int) throws -> CGImage {
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let image = context.makeImage() else {
            throw XCTSkip("Core Graphics could not create a test image")
        }
        return image
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.withLock { storage }
    }

    func increment() {
        lock.withLock { storage += 1 }
    }

    func set(_ value: Int) {
        lock.withLock { storage = value }
    }
}

private final class LockedValues<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Value] = []

    var values: [Value] {
        lock.withLock { storage }
    }

    func append(_ value: Value) {
        lock.withLock { storage.append(value) }
    }
}
