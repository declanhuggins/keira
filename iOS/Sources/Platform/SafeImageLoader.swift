import Foundation
import ImageIO
import UIKit

enum SafeImageLoader {
    static let maximumSourceBytes = 256 * 1_024 * 1_024
    static let maximumSourcePixels: Int64 = 64_000_000
    static let maximumRemoteBytes = 12 * 1_024 * 1_024

    static func image(at url: URL, maximumPixelSize: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            imageSynchronously(at: url, maximumPixelSize: maximumPixelSize)
        }.value
    }

    static func imageSynchronously(at url: URL, maximumPixelSize: Int) -> UIImage? {
        guard isSafeRegularFile(url),
              let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions()),
              validate(source: source) else { return nil }
        return thumbnail(from: source, maximumPixelSize: maximumPixelSize)
    }

    static func isValidImage(at url: URL) -> Bool {
        guard isSafeRegularFile(url),
              let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions()) else {
            return false
        }
        return validate(source: source)
    }

    static func isValidImage(data: Data, maximumBytes: Int = maximumSourceBytes) -> Bool {
        guard !data.isEmpty,
              data.count <= maximumBytes,
              let source = CGImageSourceCreateWithData(data as CFData, sourceOptions()) else {
            return false
        }
        return validate(source: source)
    }

    static func remoteImage(at url: URL, maximumPixelSize: Int = 2_048) async -> UIImage? {
        guard url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        do {
            var request = URLRequest(
                url: url,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 20
            )
            request.setValue("image/*", forHTTPHeaderField: "Accept")
            let (bytes, rawResponse) = try await remoteSession.bytes(for: request)
            guard let response = rawResponse as? HTTPURLResponse,
                  (200 ... 299).contains(response.statusCode),
                  response.url?.scheme?.lowercased() == "https",
                  response.url?.host?.lowercased() == url.host?.lowercased(),
                  response.expectedContentLength <= Int64(maximumRemoteBytes) else {
                bytes.task.cancel()
                return nil
            }
            var data = Data()
            if response.expectedContentLength > 0 {
                data.reserveCapacity(Int(response.expectedContentLength))
            }
            for try await byte in bytes {
                guard data.count < maximumRemoteBytes else {
                    bytes.task.cancel()
                    return nil
                }
                data.append(byte)
            }
            return await Task.detached(priority: .utility) {
                guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions()),
                      validate(source: source) else { return nil }
                return thumbnail(from: source, maximumPixelSize: maximumPixelSize)
            }.value
        } catch {
            return nil
        }
    }

    static func image(data: Data, maximumPixelSize: Int = 2_048) async -> UIImage? {
        guard !data.isEmpty, data.count <= maximumRemoteBytes else { return nil }
        return await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions()),
                  validate(source: source) else { return nil }
            return thumbnail(from: source, maximumPixelSize: maximumPixelSize)
        }.value
    }

    private static func sourceOptions() -> CFDictionary {
        [kCGImageSourceShouldCache: false] as CFDictionary
    }

    private static let remoteSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        return URLSession(
            configuration: configuration,
            delegate: SafeImageRedirectRejector(),
            delegateQueue: nil
        )
    }()

    private static func isSafeRegularFile(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
        ])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true,
              let fileSize = values?.fileSize,
              fileSize > 0, fileSize <= maximumSourceBytes else { return false }
        return true
    }

    private static func validate(source: CGImageSource) -> Bool {
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.int64Value,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.int64Value,
              width > 0, height > 0,
              width <= 16_384, height <= 16_384 else { return false }
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        return !overflow && pixels <= maximumSourcePixels
    }

    private static func thumbnail(from source: CGImageSource, maximumPixelSize: Int) -> UIImage? {
        guard maximumPixelSize > 0 else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            return nil
        }
        return UIImage(cgImage: image, scale: 1, orientation: .up)
    }
}

private final class SafeImageRedirectRejector: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
