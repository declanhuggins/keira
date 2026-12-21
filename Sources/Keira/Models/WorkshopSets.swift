import Foundation

/// Desktop sets have a stable Workshop destination even when Steam omits the
/// parent from its public metadata API. Covers are submission IDs, never URLs.
struct WorkshopSet: Sendable {
    let id: String
    let title: String
    let cover: String
    let creator: String
    let season: ClosedRange<Int>?

    init(_ id: String, _ title: String, _ cover: String, season: ClosedRange<Int>? = nil,
         creator: String = "76561197980238112") {
        self.id = id
        self.title = title
        self.cover = cover
        self.creator = creator
        self.season = season
    }

    static let catalog = [
        WorkshopSet("1884277090", "Spring Wallpapers", "1604548597", season: 320...420),
        WorkshopSet("1884277844", "Summer Wallpapers", "1444402117", season: 619...731),
        WorkshopSet("1884263373", "Fall Wallpapers", "1334736987", season: 923...1023),
        WorkshopSet("1873353144", "Halloween Wallpapers", "1855243564", season: 1024...1102),
        WorkshopSet("1884258271", "Winter Wallpapers", "1275921440", season: 1201...1331),
        WorkshopSet("2383361385", "Audio Visualizers", "2067939514"),
        WorkshopSet("2852303026", "Day / Night Cycle Wallpapers", "2406282996"),
        WorkshopSet("2840422685", "Cars", "1443280386"),
        WorkshopSet("2833488043", "Vaporwave Aesthetic", "2596848703"),
        WorkshopSet("3726996007", "Calm & Minimal", "1888636115"),
        WorkshopSet("2366342505", "3D", "1979606285"),
        WorkshopSet("845902785", "Audio Visualizers", "786782443", creator: "76561197975619619")
    ]

    static func definition(_ id: String) -> Self? { catalog.first { $0.id == id } }

    var hasUnlistedPage: Bool { season != nil || id == "2383361385" }

    static func active(on date: Date) -> String? {
        let calendar = Calendar(identifier: .gregorian)
        let day = calendar.component(.month, from: date) * 100 + calendar.component(.day, from: date)
        // Treat January as month 13 for the winter window.
        return catalog.first { $0.season?.contains(day < 200 ? day + 1200 : day) == true }?.id
    }

    // This is a local navigation card. Never display an unrated parent's title,
    // description or artwork to a restricted account. Members are checked separately.
    func shortcut(using artwork: SteamWorkshopItem) -> SteamWorkshopItem? {
        guard !artwork.isCollection, artwork.consumerAppID == SteamWorkshopAPIClient.wallpaperEngineAppID,
              artwork.contentRating == .everyone, let image = artwork.previewURL else { return nil }
        return SteamWorkshopItem(
            publishedFileID: id, title: title, description: "", creatorID: creator,
            consumerAppID: artwork.consumerAppID, previewURL: image, additionalPreviewURLs: [],
            createdAt: nil, updatedAt: nil, subscriptions: 0, lifetimeSubscriptions: 0,
            favorites: 0, views: 0,
            tags: artwork.tags.filter { $0.caseInsensitiveCompare("Everyone") == .orderedSame },
            isCollection: true, isSetShortcut: true)
    }

    /// Spread both lists across the whole page without changing Steam's relative
    /// rankings. Keep picks stable across Back and Forward within a calendar day.
    static func mixed(_ picks: [SteamWorkshopItem], into listing: SteamWorkshopPage,
                      showsMatureContent: Bool = false, searchText: String = "",
                      on date: Date = Date()) -> SteamWorkshopPage {
        var seen = Set<String>()
        let unique = picks.filter {
            $0.isVisible(showsMatureContent: showsMatureContent)
                && (searchText.isEmpty || $0.title.localizedStandardContains(searchText))
                && seen.insert($0.id).inserted
        }
        let community = listing.items.filter {
            $0.isVisible(showsMatureContent: showsMatureContent) && seen.insert($0.id).inserted
        }
        let active = active(on: date)
        let season = unique.filter { $0.id == active }
        let years = unique.filter { $0.collectionYear != nil }
        var others = unique.filter { $0.collectionYear == nil && $0.id != active }
        if !others.isEmpty {
            let day = Calendar(identifier: .gregorian).ordinality(of: .day, in: .year, for: date) ?? 1
            let pivot = day % others.count
            others = Array(others[pivot...]) + others[..<pivot]
        }
        let featured = season + interleave(years, others)
        let items = interleave(featured, community)
        let total = min(listing.total, Int.max - years.count) + years.count
        return SteamWorkshopPage(items: items, total: max(items.count, total), nextCursor: listing.nextCursor)
    }

    private static func interleave(_ first: [SteamWorkshopItem], _ second: [SteamWorkshopItem]) -> [SteamWorkshopItem] {
        guard !first.isEmpty else { return second }
        var result: [SteamWorkshopItem] = []
        for (index, item) in first.enumerated() {
            result.append(item)
            let lower = index * second.count / first.count
            let upper = (index + 1) * second.count / first.count
            result.append(contentsOf: second[lower..<upper])
        }
        return result
    }
}
