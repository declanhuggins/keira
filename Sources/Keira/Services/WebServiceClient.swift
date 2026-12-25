import Foundation
import KeiraWebTransport

/// No page-provided URL, headers, coordinates or search text enter this client.
enum WebServiceRequest: Hashable, Sendable {
    case lyrics(title: String, artist: String)
    case spotifyCover(String)
    case weather(WebWeatherLocation)
    case font(String)
    case image(String)

    var url: URL? {
        switch self {
        case .lyrics(let title, let artist):
            guard [title, artist].allSatisfy({ !$0.isEmpty && $0.utf8.count <= 512 }) else { return nil }
            var components = URLComponents(string: "https://lrclib.net/api/search")!
            components.queryItems = [
                URLQueryItem(name: "track_name", value: title),
                URLQueryItem(name: "artist_name", value: artist),
            ]
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            return components.url
        case .spotifyCover(let value):
            guard value.wholeMatch(of: #/https:\/\/i\.scdn\.co\/image\/[a-fA-F0-9]{40}/#) != nil else { return nil }
            return URL(string: value)
        case .weather(let location):
            guard location.isValid else { return nil }
            return URL(
                string:
                    "https://api.open-meteo.com/v1/forecast?latitude=\(location.latitude)&longitude=\(location.longitude)&current=temperature_2m,relative_humidity_2m,apparent_temperature,is_day,precipitation,weather_code,wind_speed_10m,wind_direction_10m&current_weather=true"
            )
        case .font(let name):
            guard name.wholeMatch(of: #/[A-Za-z][A-Za-z0-9 ]{0,47}/#) != nil else { return nil }
            let slug = name.lowercased().replacingOccurrences(of: " ", with: "-")
            return URL(string: "https://cdn.jsdelivr.net/fontsource/fonts/\(slug)@latest/latin-400-normal.woff2")
        case .image(let id):
            guard id.wholeMatch(of: #/[0-9]{13}-[0-9a-f]{12}/#) != nil else { return nil }
            return URL(string: "https://images.unsplash.com/photo-\(id)?w=1920&fm=jpg")
        }
    }

    private var limit: Int {
        switch self {
        case .lyrics: 1_048_576
        case .weather: 65_536
        case .spotifyCover, .image: 4_194_304
        case .font: 262_144
        }
    }

    private func accepts(_ type: String) -> Bool {
        switch self {
        case .lyrics, .weather: type == "application/json"
        case .spotifyCover, .image: ["image/jpeg", "image/png"].contains(type)
        case .font: ["font/woff2", "application/octet-stream"].contains(type)
        }
    }

    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 3
        return queue
    }()

    func download() async throws -> Data {
        guard let url else { throw URLError(.badURL) }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"
        let cancellation = Progress(totalUnitCount: 1)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // The queue must always run the continuation, even if already cancelled.
                Self.queue.addOperation {
                    let token = Unmanaged.passUnretained(cancellation).toOpaque()
                    var bytes = Data(count: limit)
                    var result = bytes.withUnsafeMutableBytes { buffer in
                        KeiraWebGet(
                            url.absoluteString, "Keira v\(version) (https://keiraengine.com)",
                            buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count, token,
                            { Unmanaged<Progress>.fromOpaque($0!).takeUnretainedValue().isCancelled })
                    }
                    let mime = withUnsafeBytes(of: &result.mimeType) {
                        String(decoding: $0.prefix { $0 != 0 && $0 != 59 }, as: UTF8.self).lowercased()
                    }
                    if cancellation.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if result.status == 429 || result.retryAfter > 0 {
                        continuation.resume(
                            throwing: WebServiceBackoff(seconds: max(1, result.retryAfter > 0 ? result.retryAfter : 60))
                        )
                    } else if result.status == 200, accepts(mime), result.length > 0 {
                        bytes.count = result.length
                        continuation.resume(returning: bytes)
                    } else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                    }
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }
}

struct WebServiceBackoff: Error {
    let seconds: Int64
}

struct WebWeatherLocation: Codable, Hashable, Sendable {
    let latitude: Double
    let longitude: Double
    var isValid: Bool { (-90...90).contains(latitude) && (-180...180).contains(longitude) }
}

/// Shared across displays. Cancelling one renderer releases just its own interest.
@MainActor
final class WebServiceClient {
    static let shared = WebServiceClient()
    typealias Download = @Sendable (WebServiceRequest) async throws -> Data
    private let download: Download
    private struct Pending {
        let task: Task<Data, Error>
        var consumers: Set<UUID>
    }
    private var pending: [WebServiceRequest: Pending] = [:]
    private var cache: [WebServiceRequest: (data: Data, expiry: Date)] = [:]
    private var retry: [String: Date] = [:]

    init(download: @escaping Download = { try await $0.download() }) { self.download = download }

    func data(for request: WebServiceRequest) async throws -> Data {
        try Task.checkCancellation()
        guard let host = request.url?.host else { throw URLError(.badURL) }
        if let hit = cache[request], hit.expiry > Date() { return hit.data }
        let id = UUID()
        let task: Task<Data, Error>
        if let active = pending[request] {
            pending[request]?.consumers.insert(id)
            task = active.task
        } else {
            guard pending.count < 24, retry[host] ?? .distantPast <= Date() else {
                throw URLError(.resourceUnavailable)
            }
            task = Task { [download] in try await download(request) }
            pending[request] = Pending(task: task, consumers: [id])
        }
        return try await withTaskCancellationHandler {
            defer { release(request, id: id) }
            do {
                let data = try await task.value
                try Task.checkCancellation()
                let lifetime: TimeInterval
                switch request {
                case .weather: lifetime = 900
                case .lyrics: lifetime = 300
                default: lifetime = 1800
                }
                cache = cache.filter { $0.value.expiry > Date() }
                while cache.count >= 24 || cache.values.reduce(data.count, { $0 + $1.data.count }) > 16_777_216 {
                    guard let key = cache.min(by: { $0.value.expiry < $1.value.expiry })?.key else { break }
                    cache[key] = nil
                }
                cache[request] = (data, Date().addingTimeInterval(lifetime))
                return data
            } catch {
                if let backoff = error as? WebServiceBackoff {
                    retry[host] = Date().addingTimeInterval(Double(backoff.seconds))
                } else if !Task.isCancelled, host == "lrclib.net" || host == "api.open-meteo.com" {
                    retry[host] = Date().addingTimeInterval(5)
                }
                throw error
            }
        } onCancel: {
            Task { @MainActor in self.release(request, id: id) }
        }
    }

    private func release(_ request: WebServiceRequest, id: UUID) {
        guard pending[request]?.consumers.remove(id) != nil, pending[request]?.consumers.isEmpty == true else { return }
        pending.removeValue(forKey: request)?.task.cancel()
    }
}

struct WebLyricRecord: Codable, Sendable {
    let trackName: String
    let artistName: String
    let duration: Double?
    let syncedLyrics: String
    let lyricsfile: String?

    static func filtered(_ data: Data, duration: Double) throws -> [Self] {
        guard data.count <= 1_048_576,
            let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            list.count <= 100
        else { throw URLError(.cannotParseResponse) }
        return list.compactMap { item -> Self? in
            guard let track = item["trackName"] as? String, track.utf8.count <= 512,
                let artist = item["artistName"] as? String, artist.utf8.count <= 512,
                let lines = item["syncedLyrics"] as? String, lines.utf8.count <= 65_536,
                lines.matches(of: #/\[\d{1,3}:\d\d(?:\.\d+)?\]/#).count >= 3
            else { return nil }
            let words = item["lyricsfile"] as? String
            return Self(
                trackName: track, artistName: artist, duration: item["duration"] as? Double,
                syncedLyrics: lines, lyricsfile: words.flatMap { $0.utf8.count <= 131_072 ? $0 : nil })
        }.sorted { abs(($0.duration ?? 0) - duration) < abs(($1.duration ?? 0) - duration) }
    }
}
