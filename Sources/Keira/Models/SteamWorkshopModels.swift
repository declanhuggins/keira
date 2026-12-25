import Foundation

struct WorkshopLinks {
    let id: String
    let page: URL
    let steam: URL

    init?(_ id: String) {
        guard let number = UInt64(id), number > 0, String(number) == id,
              let page = URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=\(id)"),
              let steam = URL(string: "steam://url/CommunityFilePage/\(id)") else { return nil }
        self.id = id
        self.page = page
        self.steam = steam
    }
}

struct SteamWorkshopItem: Identifiable, Hashable, Sendable {
    let publishedFileID: String
    let title: String
    let description: String
    let creatorID: String
    let consumerAppID: Int?
    let previewURL: URL?
    let additionalPreviewURLs: [URL]
    let createdAt: Date?
    let updatedAt: Date?
    let subscriptions: Int
    let lifetimeSubscriptions: Int
    let favorites: Int
    let views: Int
    let tags: [String]
    var hasFullDetails = false
    var isCollection = false
    var collectionYear: Int?
    var isSetShortcut = false
    var itemCount: Int?
    var votes: Votes?
    var fileSize: Int64?
    var manifestID: UInt64?

    var displaySize: String? {
        guard let fileSize, fileSize > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    var displayResolution: String? { Self.displayResolution(in: tags) }

    static func displayResolution(in tags: [String]) -> String? {
        for tag in tags {
            if let match = tag.firstMatch(of: /\b([0-9]{3,5})\s*[xX×]\s*([0-9]{3,5})\b/) {
                return "\(match.1) × \(match.2)"
            }
        }
        return resolutionTag(in: tags)
    }

    func inspectorSummary(fallback: SteamWorkshopItem? = nil) -> String {
        [wallpaperType ?? fallback?.wallpaperType, displayResolution ?? fallback?.displayResolution,
         displaySize ?? fallback?.displaySize].compactMap { $0 }.joined(separator: " · ")
    }

    struct Votes: Hashable, Sendable {
        let total: Int
        let positiveFraction: Double

        init?(up: Int, down: Int) {
            guard UInt32(exactly: up) != nil, UInt32(exactly: down) != nil, up + down > 0 else { return nil }
            total = up + down
            positiveFraction = Double(up) / Double(total)
        }
    }

    var id: String { publishedFileID }

    var isWorkshopApproved: Bool {
        !isCollection && tags.contains { $0.caseInsensitiveCompare("Approved") == .orderedSame }
    }

    var relatedGenres: [String] {
        SidebarFilterSchema.group(.genre).workshopTags.filter { genre in
            tags.contains { $0.caseInsensitiveCompare(genre) == .orderedSame }
        }
    }

    var wallpaperType: String? {
        let types = ["Scene", "Video", "Web", "Application"]
        return types.first { candidate in
            tags.contains { $0.localizedCaseInsensitiveCompare(candidate) == .orderedSame }
        }
    }

    var resolution: String? { Self.resolutionTag(in: tags) }

    private static func resolutionTag(in tags: [String]) -> String? {
        tags.first { tag in
            let lowercased = tag.lowercased()
            return lowercased == "dynamic resolution"
                || lowercased == "other resolution"
                || lowercased.hasSuffix("standard definition")
                || tag.range(
                    of: #"\b\d{3,5}\s*x\s*\d{3,5}\b"#,
                    options: [.regularExpression, .caseInsensitive]
                ) != nil
        }
    }

    /// Missing ratings are unknown. Resolve conflicting tags conservatively.
    var contentRating: WallpaperContentRating? {
        let ratings = Set(tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        if ratings.contains("mature") { return .mature }
        if ratings.contains("questionable") { return .questionable }
        return ratings.contains("everyone") ? .everyone : nil
    }

    func isVisible(showsMatureContent: Bool) -> Bool {
        showsMatureContent || contentRating == .everyone
    }
}

enum SteamWorkshopSort: String, CaseIterable, Identifiable, Sendable {
    case trending
    case topRated
    case newest
    case mostSubscribed
    case recentlyUpdated
    case relevance

    var id: String { rawValue }

    var title: String {
        switch self {
        case .trending: "Trending"
        case .topRated: "Top Rated"
        case .newest: "Newest"
        case .mostSubscribed: "Most Subscribed"
        case .recentlyUpdated: "Recently Updated"
        case .relevance: "Relevance"
        }
    }

    /// Values from Steam's EPublishedFileQueryType enumeration.
    var queryType: Int {
        switch self {
        case .trending: 3
        case .topRated: 0
        case .newest: 1
        case .mostSubscribed: 9
        case .recentlyUpdated: 21
        case .relevance: 12
        }
    }
}

enum SteamWorkshopTrendingPeriod: Int, CaseIterable, Identifiable, Sendable {
    case today = 1
    case oneWeek = 7
    case thirtyDays = 30
    case threeMonths = 90
    case sixMonths = 180
    case oneYear = 365
    case allTime = 0

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .today: "Today"
        case .oneWeek: "One Week"
        case .thirtyDays: "Thirty Days"
        case .threeMonths: "Three Months"
        case .sixMonths: "Six Months"
        case .oneYear: "One Year"
        case .allTime: "All Time"
        }
    }

    var compactTitle: String {
        switch self {
        case .today: "1D"
        case .oneWeek: "1W"
        case .thirtyDays: "30D"
        case .threeMonths: "3M"
        case .sixMonths: "6M"
        case .oneYear: "1Y"
        case .allTime: "All"
        }
    }

    /// Steam's trend ranking accepts a bounded day window. Its all-time
    /// equivalent is the lifetime vote ranking and therefore has no day value.
    var apiDays: Int? {
        self == .allTime ? nil : rawValue
    }
}

enum SteamWorkshopScope: Hashable, Sendable {
    case wallpapers
    case collections
    case creator(String)
    case collection(String)
    case bestOf(Int)
}

struct SteamWorkshopQuery: Hashable, Sendable {
    var searchText = ""
    var sort: SteamWorkshopSort = .trending
    var trendingPeriod: SteamWorkshopTrendingPeriod = .oneWeek
    var requiredTags: Set<String> = []
    var excludedTags: Set<String> = []
    var cursor = "*"
    var pageSize = 30
    var scope: SteamWorkshopScope = .wallpapers

    var boundedPageSize: Int { min(max(pageSize, 1), 100) }

    // GetUserFiles and curated collections use numeric pages, unlike QueryFiles.
    func pageNumber() throws -> Int {
        if cursor == "*" || cursor.isEmpty { return 1 }
        guard let page = Int(cursor), (1...100_000).contains(page) else {
            throw SteamWorkshopAPIError.invalidRequest
        }
        return page
    }
}

struct SteamWorkshopPage: Equatable, Sendable {
    let items: [SteamWorkshopItem]
    let total: Int
    let nextCursor: String?
}

extension WorkshopLinks {
    /// Extract only a canonical ID. Never fetch or forward a pasted URL.
    static func lookupID(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Leave years and resolution searches alone.
        if value.count >= 7, WorkshopLinks(value) != nil { return value }
        guard value.utf8.count <= 2048, let parts = URLComponents(string: value),
              parts.scheme?.lowercased() == "https", parts.host?.lowercased() == "steamcommunity.com",
              parts.user == nil, parts.password == nil, parts.port == nil,
              ["/sharedfiles/filedetails", "/workshop/filedetails"].contains(
                parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path),
              let ids = parts.queryItems?.filter({ $0.name == "id" }), ids.count == 1,
              let id = ids.first?.value, WorkshopLinks(id) != nil else { return nil }
        return id
    }

    static func browseURL(search: String, collections: Bool, everyoneOnly: Bool) -> URL {
        var parts = URLComponents(string: "https://steamcommunity.com/workshop/browse/")!
        var parameters = [URLQueryItem(name: "appid", value: "431960")]
        if collections { parameters.append(.init(name: "section", value: "collections")) }
        if everyoneOnly { parameters.append(.init(name: "requiredtags[]", value: "Everyone")) }
        if !search.isEmpty { parameters.append(.init(name: "searchtext", value: String(search.prefix(200)))) }
        parts.queryItems = parameters
        return parts.url!
    }

    static func creatorURL(_ id: String) -> URL? {
        guard WorkshopLinks(id) != nil else { return nil }
        return URL(string: "https://steamcommunity.com/profiles/\(id)/myworkshopfiles/?appid=431960")
    }
}
