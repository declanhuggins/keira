import Foundation

public enum SteamWorkshopError: Error, Equatable, LocalizedError, Sendable {
    case invalidIdentifier
    case invalidAPIKey
    case invalidResponse
    case itemUnavailable
    case wrongWorkshop
    case matureContentDisabled
    case accessDenied
    case rateLimited
    case server(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidIdentifier: "The Steam Workshop ID is invalid."
        case .invalidAPIKey: "The Steam Web API key must contain 32 hexadecimal characters."
        case .invalidResponse: "Steam returned an unreadable response."
        case .itemUnavailable: "That Workshop item is not publicly available."
        case .wrongWorkshop: "That item is not from the Wallpaper Engine Workshop."
        case .matureContentDisabled: "That wallpaper is hidden by Keira’s mature-content setting."
        case .accessDenied: "Steam rejected the API key."
        case .rateLimited: "Steam is receiving too many requests. Try again shortly."
        case .server(let status): "Steam returned HTTP \(status)."
        }
    }
}

public struct SteamWorkshopMetadata: Identifiable, Hashable, Sendable {
    public let id: WorkshopIdentifier
    public let title: String
    public let summary: String
    public let previewURL: URL?
    public let consumerAppID: Int?
    public let tags: [String]
    public let contentRating: WallpaperContentRating

    public init(
        id: WorkshopIdentifier,
        title: String,
        summary: String,
        previewURL: URL?,
        consumerAppID: Int?,
        tags: [String],
        contentRating: WallpaperContentRating
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.previewURL = previewURL
        self.consumerAppID = consumerAppID
        self.tags = tags
        self.contentRating = contentRating
    }

    public var inferredKind: WallpaperKind {
        let normalized = Set(tags.map { $0.lowercased() })
        if normalized.contains("scene") { return .scene }
        if normalized.contains("web") { return .web }
        if normalized.contains("video") { return .video }
        if normalized.contains("application") { return .application }
        if normalized.contains("image") { return .image }
        return .unknown
    }
}

public enum SteamWorkshopBrowseSort: String, CaseIterable, Codable, Hashable, Sendable {
    case trending
    case mostRecent
    case mostPopular

    fileprivate var steamValue: String {
        switch self {
        case .trending: "trend"
        case .mostRecent: "mostrecent"
        case .mostPopular: "toprated"
        }
    }

    public var title: String {
        switch self {
        case .trending: "Trending"
        case .mostRecent: "Most Recent"
        case .mostPopular: "Top Rated"
        }
    }

    public var systemImage: String {
        switch self {
        case .trending: "chart.line.uptrend.xyaxis"
        case .mostRecent: "clock"
        case .mostPopular: "star"
        }
    }
}

/// An immutable snapshot of a Workshop browse request.
///
/// Search text and page numbers are normalized at construction time so an
/// in-flight response can be correlated with the exact request that produced
/// it. Callers should compare the query returned by ``SteamWorkshopBrowsePage``
/// with their current query before applying results to UI state.
public struct SteamWorkshopBrowseQuery: Hashable, Sendable {
    public static let maximumSearchTextBytes = 256
    public static let maximumPage = 1_000

    public let searchText: String
    public let sort: SteamWorkshopBrowseSort
    public let requiredTags: [String]
    public let excludedTags: [String]
    public let page: Int

    public init(
        searchText: String = "",
        sort: SteamWorkshopBrowseSort = .trending,
        requiredTags: [String] = [],
        excludedTags: [String] = [],
        page: Int = 1
    ) {
        self.searchText = Self.normalizedSearchText(searchText)
        self.sort = sort
        self.requiredTags = Self.normalizedTags(requiredTags)
        self.excludedTags = Self.normalizedTags(excludedTags)
        self.page = min(max(page, 1), Self.maximumPage)
    }

    public var nextPage: SteamWorkshopBrowseQuery? {
        guard page < Self.maximumPage else { return nil }
        return SteamWorkshopBrowseQuery(
            searchText: searchText,
            sort: sort,
            requiredTags: requiredTags,
            excludedTags: excludedTags,
            page: page + 1
        )
    }

    private static func normalizedSearchText(_ source: String) -> String {
        let cleanedScalars = source.unicodeScalars.map { scalar -> String in
            CharacterSet.controlCharacters.contains(scalar) ? " " : String(scalar)
        }.joined()
        let words = cleanedScalars.split(whereSeparator: \Character.isWhitespace)
        let normalized = words.joined(separator: " ").precomposedStringWithCanonicalMapping
        return SteamWorkshopClient.utf8Prefix(
            normalized,
            maximumBytes: maximumSearchTextBytes
        )
    }

    private static func normalizedTags(_ source: [String]) -> [String] {
        var seen = Set<String>()
        return source.compactMap { value in
            let tag = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty, tag.utf8.count <= SteamWorkshopClient.maximumTagBytes else {
                return nil
            }
            let key = tag.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            return seen.insert(key).inserted ? tag : nil
        }.sorted()
    }
}

public struct SteamWorkshopBrowsePage: Equatable, Sendable {
    public let query: SteamWorkshopBrowseQuery
    public let items: [SteamWorkshopMetadata]
    public let hasMore: Bool

    public init(
        query: SteamWorkshopBrowseQuery,
        items: [SteamWorkshopMetadata],
        hasMore: Bool
    ) {
        self.query = query
        self.items = items
        self.hasMore = hasMore
    }

    public var nextQuery: SteamWorkshopBrowseQuery? {
        hasMore ? query.nextPage : nil
    }
}

public struct SteamWorkshopClient: Sendable {
    public static let wallpaperEngineAppID = 431_960
    public static let maximumBrowseItemCount = 30
    public static let maximumBrowseResponseBytes = 4 * 1_024 * 1_024
    public static let maximumDetailsResponseBytes = 2 * 1_024 * 1_024
    public static let maximumTitleBytes = 1_024
    public static let maximumSummaryBytes = 8 * 1_024
    public static let maximumTagBytes = 256

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 30
            self.session = URLSession(
                configuration: configuration,
                delegate: SteamRedirectRejector(),
                delegateQueue: nil
            )
        }
    }

    public func details(for identifier: WorkshopIdentifier) async throws -> SteamWorkshopMetadata {
        let rawItems = try await rawDetails(for: [identifier])
        guard rawItems.count == 1, let raw = rawItems.first,
              raw.result == 1 else {
            throw SteamWorkshopError.itemUnavailable
        }
        guard raw.publishedFileID == identifier.rawValue else {
            throw SteamWorkshopError.invalidResponse
        }
        guard raw.consumerAppID == Self.wallpaperEngineAppID else {
            throw SteamWorkshopError.wrongWorkshop
        }
        guard raw.banned == false, raw.visibility == 0 else {
            throw SteamWorkshopError.itemUnavailable
        }
        return Self.metadata(from: raw, identifier: identifier)
    }

    /// Browses public Wallpaper Engine Workshop results without a Steam Web API
    /// key. Steam Community supplies only the ordered result identifiers; the
    /// public details endpoint is then used to validate and enrich each item.
    public func browse(
        _ query: SteamWorkshopBrowseQuery = SteamWorkshopBrowseQuery()
    ) async throws -> SteamWorkshopBrowsePage {
        let request = try Self.browseRequest(for: query)
        let htmlData = try await responseData(
            for: request,
            expectedHost: "steamcommunity.com",
            maximumBytes: Self.maximumBrowseResponseBytes
        )
        guard let html = String(data: htmlData, encoding: .utf8) else {
            throw SteamWorkshopError.invalidResponse
        }
        let identifiers = try Self.extractIdentifiers(from: html)
        guard !identifiers.isEmpty else {
            return SteamWorkshopBrowsePage(query: query, items: [], hasMore: false)
        }

        let rawItems = try await rawDetails(for: identifiers)
        let requested = Set(identifiers)
        var rawByIdentifier: [WorkshopIdentifier: RawWorkshopItem] = [:]
        rawByIdentifier.reserveCapacity(rawItems.count)
        for raw in rawItems {
            guard let rawID = raw.publishedFileID,
                  let identifier = WorkshopIdentifier(rawValue: rawID),
                  requested.contains(identifier),
                  rawByIdentifier.updateValue(raw, forKey: identifier) == nil else {
                throw SteamWorkshopError.invalidResponse
            }
        }

        let items = identifiers.compactMap { identifier -> SteamWorkshopMetadata? in
            guard let raw = rawByIdentifier[identifier],
                  raw.result == 1,
                  raw.consumerAppID == Self.wallpaperEngineAppID,
                  raw.banned == false,
                  raw.visibility == 0 else {
                return nil
            }
            return Self.metadata(from: raw, identifier: identifier)
        }
        return SteamWorkshopBrowsePage(
            query: query,
            items: items,
            hasMore: identifiers.count == Self.maximumBrowseItemCount
        )
    }

    public func subscribe(
        to identifier: WorkshopIdentifier,
        apiKey rawAPIKey: String
    ) async throws {
        let apiKey: String
        do { apiKey = try CredentialStore.validateSteamAPIKey(rawAPIKey) }
        catch { throw SteamWorkshopError.invalidAPIKey }
        guard let url = URL(
            string: "https://api.steampowered.com/IPublishedFileService/Subscribe/v1/"
        ) else { throw SteamWorkshopError.invalidIdentifier }
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "publishedfileid", value: identifier.rawValue),
            URLQueryItem(name: "list_type", value: "1"),
            URLQueryItem(name: "appid", value: String(Self.wallpaperEngineAppID)),
            URLQueryItem(name: "notify_client", value: "1"),
            URLQueryItem(name: "include_dependencies", value: "1"),
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)
        request.setValue(apiKey, forHTTPHeaderField: "x-webapi-key")
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        _ = try await responseData(
            for: request,
            expectedHost: "api.steampowered.com",
            maximumBytes: 1_024 * 1_024
        )
    }

    private func rawDetails(
        for identifiers: [WorkshopIdentifier]
    ) async throws -> [RawWorkshopItem] {
        guard !identifiers.isEmpty,
              identifiers.count <= Self.maximumBrowseItemCount,
              let url = URL(
                string: "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/"
              ) else {
            throw SteamWorkshopError.invalidIdentifier
        }
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "itemcount", value: String(identifiers.count))]
            + identifiers.enumerated().map { index, identifier in
                URLQueryItem(
                    name: "publishedfileids[\(index)]",
                    value: identifier.rawValue
                )
            }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)
        request.setValue(
            "application/x-www-form-urlencoded; charset=utf-8",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data = try await responseData(
            for: request,
            expectedHost: "api.steampowered.com",
            maximumBytes: Self.maximumDetailsResponseBytes
        )

        let envelope: DetailsEnvelope
        do { envelope = try JSONDecoder().decode(DetailsEnvelope.self, from: data) }
        catch { throw SteamWorkshopError.invalidResponse }
        let details = envelope.response.publishedFileDetails ?? []
        guard details.count <= identifiers.count else {
            throw SteamWorkshopError.invalidResponse
        }
        return details
    }

    private func responseData(
        for request: URLRequest,
        expectedHost: String,
        maximumBytes: Int
    ) async throws -> Data {
        let bytes: URLSession.AsyncBytes
        let rawResponse: URLResponse
        do {
            (bytes, rawResponse) = try await session.bytes(
                for: request,
                delegate: SteamRedirectRejector()
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw SteamWorkshopError.invalidResponse
        }
        guard let response = rawResponse as? HTTPURLResponse,
              response.url?.scheme?.lowercased() == "https",
              response.url?.host?.lowercased() == expectedHost,
              response.url?.user == nil,
              response.url?.password == nil,
              response.url?.port == nil || response.url?.port == 443 else {
            bytes.task.cancel()
            throw SteamWorkshopError.invalidResponse
        }
        switch response.statusCode {
        case 200 ... 299: break
        case 300 ... 399:
            bytes.task.cancel()
            throw SteamWorkshopError.invalidResponse
        case 401, 403:
            bytes.task.cancel()
            throw SteamWorkshopError.accessDenied
        case 429:
            bytes.task.cancel()
            throw SteamWorkshopError.rateLimited
        default:
            bytes.task.cancel()
            throw SteamWorkshopError.server(response.statusCode)
        }
        guard response.expectedContentLength <= Int64(maximumBytes) else {
            bytes.task.cancel()
            throw SteamWorkshopError.invalidResponse
        }
        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        do {
            for try await byte in bytes {
                guard data.count < maximumBytes else {
                    bytes.task.cancel()
                    throw SteamWorkshopError.invalidResponse
                }
                data.append(byte)
            }
        } catch let error as SteamWorkshopError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw SteamWorkshopError.invalidResponse
        }
        return data
    }

    private static func browseRequest(for query: SteamWorkshopBrowseQuery) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "steamcommunity.com"
        components.path = "/workshop/browse/"
        var queryItems = [
            URLQueryItem(name: "appid", value: String(wallpaperEngineAppID)),
            URLQueryItem(name: "browsesort", value: query.sort.steamValue),
            URLQueryItem(name: "section", value: "readytouseitems"),
            URLQueryItem(name: "actualsort", value: query.sort.steamValue),
            URLQueryItem(name: "p", value: String(query.page)),
        ]
        if query.sort == .trending {
            queryItems.append(URLQueryItem(name: "days", value: "7"))
        }
        if !query.searchText.isEmpty {
            queryItems.append(URLQueryItem(name: "searchtext", value: query.searchText))
        }
        queryItems.append(contentsOf: query.requiredTags.map {
            URLQueryItem(name: "requiredtags[]", value: $0)
        })
        queryItems.append(contentsOf: query.excludedTags.map {
            URLQueryItem(name: "excludedtags[]", value: $0)
        })
        components.queryItems = queryItems
        guard let url = components.url,
              url.scheme == "https",
              url.host == "steamcommunity.com" else {
            throw SteamWorkshopError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(
            "text/html,application/xhtml+xml;q=0.9",
            forHTTPHeaderField: "Accept"
        )
        request.setValue("en-US,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        return request
    }

    private static func extractIdentifiers(from sourceHTML: String) throws -> [WorkshopIdentifier] {
        let html = sourceHTML
            .replacingOccurrences(of: #"\/"#, with: "/")
            .replacingOccurrences(of: "&amp;", with: "&")
        let pattern = #"(?i)(?:https://steamcommunity\.com|(?<![A-Za-z0-9._~:/?#\[\]@!$&'()*+,;=%-]))/sharedfiles/filedetails/?\?id=([0-9]{1,20})(?![0-9A-Za-z])"#
        let expression: NSRegularExpression
        do { expression = try NSRegularExpression(pattern: pattern) }
        catch { throw SteamWorkshopError.invalidResponse }

        var identifiers: [WorkshopIdentifier] = []
        var seen = Set<WorkshopIdentifier>()
        let range = NSRange(html.startIndex ..< html.endIndex, in: html)
        for match in expression.matches(in: html, range: range) {
            guard match.numberOfRanges == 2,
                  let idRange = Range(match.range(at: 1), in: html),
                  let identifier = WorkshopIdentifier(rawValue: String(html[idRange])),
                  seen.insert(identifier).inserted else {
                continue
            }
            identifiers.append(identifier)
            if identifiers.count == maximumBrowseItemCount { break }
        }
        return identifiers
    }

    private static func metadata(
        from raw: RawWorkshopItem,
        identifier: WorkshopIdentifier
    ) -> SteamWorkshopMetadata {
        let tags = boundedTags(raw.tags ?? [])
        let contentRating = contentRating(
            tags: tags,
            contentDescriptors: raw.contentDescriptors ?? [],
            metadataMalformed: raw.tagsMalformed || raw.contentDescriptorsMalformed
        )
        let previewURL: URL? = raw.previewURL.flatMap { URL(string: $0) }.flatMap { url -> URL? in
            guard url.scheme?.lowercased() == "https",
                  isAllowedPreviewHost(url.host),
                  url.user == nil,
                  url.password == nil,
                  url.port == nil || url.port == 443 else {
                return nil
            }
            return url
        }
        let title = raw.title.map {
            boundedText($0, maximumBytes: maximumTitleBytes)
        }?.nilIfEmpty ?? "Workshop \(identifier.rawValue)"
        let summary = raw.summary.map {
            boundedText($0, maximumBytes: maximumSummaryBytes)
        } ?? ""
        return SteamWorkshopMetadata(
            id: identifier,
            title: title,
            summary: summary,
            previewURL: previewURL,
            consumerAppID: raw.consumerAppID,
            tags: tags,
            contentRating: contentRating
        )
    }

    private static func boundedTags(_ rawTags: [RawWorkshopTag]) -> [String] {
        var seen = Set<String>()
        return rawTags.compactMap { raw in
            let tag = boundedText(raw.tag, maximumBytes: maximumTagBytes)
            guard !tag.isEmpty,
                  seen.insert(tag.lowercased(with: Locale(identifier: "en_US_POSIX"))).inserted else {
                return nil
            }
            return tag
        }.prefix(32).map { $0 }
    }

    private static func contentRating(
        tags: [String],
        contentDescriptors: [Int],
        metadataMalformed: Bool
    ) -> WallpaperContentRating {
        guard !metadataMalformed else { return .mature }
        guard contentDescriptors.isEmpty else { return .mature }
        let normalized = Set(tags.map { $0.lowercased(with: Locale(identifier: "en_US_POSIX")) })
        if normalized.contains("mature") { return .mature }
        if normalized.contains("questionable") { return .questionable }
        return normalized.contains("everyone") ? .everyone : .mature
    }

    private static func isAllowedPreviewHost(_ source: String?) -> Bool {
        guard let host = source?.lowercased() else { return false }
        let domains = ["steamusercontent.com", "steamuserimages-a.akamaihd.net", "steamstatic.com"]
        return domains.contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    private static func boundedText(_ source: String, maximumBytes: Int) -> String {
        utf8Prefix(
            source.trimmingCharacters(in: .whitespacesAndNewlines),
            maximumBytes: maximumBytes
        )
    }

    fileprivate static func utf8Prefix(_ source: String, maximumBytes: Int) -> String {
        guard source.utf8.count > maximumBytes else { return source }
        var result = ""
        result.reserveCapacity(maximumBytes)
        var byteCount = 0
        for character in source {
            let count = String(character).utf8.count
            guard byteCount + count <= maximumBytes else { break }
            result.append(character)
            byteCount += count
        }
        return result
    }
}

private struct DetailsEnvelope: Decodable {
    let response: DetailsResponse
}

private struct DetailsResponse: Decodable {
    let publishedFileDetails: [RawWorkshopItem]?

    enum CodingKeys: String, CodingKey {
        case publishedFileDetails = "publishedfiledetails"
    }
}

private struct RawWorkshopItem: Decodable {
    let publishedFileID: String?
    let result: Int?
    let title: String?
    let summary: String?
    let previewURL: String?
    let consumerAppID: Int?
    let visibility: Int?
    let banned: Bool?
    let contentDescriptors: [Int]?
    let tags: [RawWorkshopTag]?
    let contentDescriptorsMalformed: Bool
    let tagsMalformed: Bool

    enum CodingKeys: String, CodingKey {
        case result, title, tags, visibility, banned
        case publishedFileID = "publishedfileid"
        case summary = "description"
        case previewURL = "preview_url"
        case consumerAppID = "consumer_app_id"
        case alternateConsumerAppID = "consumer_appid"
        case contentDescriptors = "content_descriptors"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        publishedFileID = try? container.decode(String.self, forKey: .publishedFileID)
        result = container.flexibleInt(forKey: .result)
        title = try? container.decode(String.self, forKey: .title)
        summary = try? container.decode(String.self, forKey: .summary)
        previewURL = try? container.decode(String.self, forKey: .previewURL)
        consumerAppID = container.flexibleInt(forKey: .consumerAppID)
            ?? container.flexibleInt(forKey: .alternateConsumerAppID)
        visibility = container.flexibleInt(forKey: .visibility)
        banned = container.flexibleBool(forKey: .banned)
        if container.contains(.contentDescriptors) {
            do {
                contentDescriptors = try container.decode([Int].self, forKey: .contentDescriptors)
                contentDescriptorsMalformed = false
            } catch {
                contentDescriptors = nil
                contentDescriptorsMalformed = true
            }
        } else {
            contentDescriptors = nil
            contentDescriptorsMalformed = false
        }
        if container.contains(.tags) {
            do {
                tags = try container.decode([RawWorkshopTag].self, forKey: .tags)
                tagsMalformed = false
            } catch {
                tags = nil
                tagsMalformed = true
            }
        } else {
            tags = nil
            tagsMalformed = false
        }
    }
}

private struct RawWorkshopTag: Decodable {
    let tag: String
}

private extension KeyedDecodingContainer {
    func flexibleInt(forKey key: Key) -> Int? {
        (try? decode(Int.self, forKey: key))
            ?? (try? decode(String.self, forKey: key)).flatMap(Int.init)
    }

    func flexibleBool(forKey key: Key) -> Bool? {
        (try? decode(Bool.self, forKey: key))
            ?? flexibleInt(forKey: key).map { $0 != 0 }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

private final class SteamRedirectRejector: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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
