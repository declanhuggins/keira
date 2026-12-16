import Foundation

struct WorkshopFeed {
    struct Category: Hashable, Sendable {
        let rawValue: String
        let topic: WorkshopRecommendations.Topic?

        private init(_ title: String, topic: WorkshopRecommendations.Topic? = nil) {
            rawValue = title
            self.topic = topic
        }

        static let approved = Self("Recently Approved Wallpapers")
        static let popular = Self("Popular Right Now")
        static let collections = Self("Workshop Collections")
        static let winter = Self("Winter")
        static let spring = Self("Spring")
        static let summer = Self("Summer")
        static let autumn = Self("Autumn")
        static let landscape = Self("Landscape")
        static let cyberpunk = Self("Cyberpunk")
        static let nature = Self("Nature")
        static let pixel = Self("Pixel art")
        static let space = Self("Space")
        static let anime = Self("Anime")
        static let relaxing = Self("Relaxing")
        static let desert = Self("Desert")
        static let sports = Self("Sports")
        static let abstract = Self("Abstract")
        static let animal = Self("Animal")
        static let music = Self("Music")
        static let city = Self("City Lights")
        static let fantasy = Self("Fantasy")
        static let ocean = Self("Ocean")
        static let vehicle = Self("Vehicle")
        static let retro = Self("Retro")
        static let technology = Self("Technology")
        static let rain = Self("Rain")
        static let medieval = Self("Medieval")
        static let game = Self("Game")
        static let scifi = Self("Sci-Fi")
        static let sunset = Self("Sunset")
        static let forest = Self("Forest")
        static let mountains = Self("Mountains")
        static let stars = Self("Stars")
        static let minimal = Self("Minimalist")
        static let neon = Self("Neon")
        static let relaxingPiano = Self("Piano")
        static let snow = Self("Snow")
        static let underwater = Self("Underwater")
        static let aurora = Self("Aurora")
        static let clouds = Self("Clouds")
        static let beach = Self("Beach")
        static let flowers = Self("Flowers")
        static let dayNight = Self("Day Night Cycle")
        static let visualizer = Self("Audio Visualizer")

        static let fallbackTopics: [Self] = [
            .landscape, .cyberpunk, .nature, .pixel, .space, .anime, .relaxing,
            .desert, .sports, .abstract, .animal, .music, .city,
            .fantasy, .ocean, .vehicle, .retro, .technology, .rain, .medieval,
            .game, .scifi, .sunset, .forest, .mountains, .stars, .minimal,
            .neon, .relaxingPiano, .snow, .underwater, .aurora, .clouds, .beach,
            .flowers, .dayNight, .visualizer,
        ]

        var shelfTitle: String {
            switch self {
            case .approved, .popular: rawValue
            case .collections: "Recommended Collections"
            case .spring, .summer, .autumn, .winter: "Recommended \(rawValue) Wallpapers"
            default: "Popular \(rawValue) Wallpapers"
            }
        }

        static func schedule(month: Int, dayOfYear: Int = 1, live: [WorkshopRecommendations.Topic] = [],
                             interests: [String] = []) -> [Self] {
            let season: Self = switch month {
            case 3...5: .spring
            case 6...8: .summer
            case 9...11: .autumn
            default: .winter
            }
            let leading: [Self] = [.approved, .popular, season, .collections]
            let topics = live.isEmpty ? fallbackTopics : live.map { Self($0.keyword, topic: $0) }
            let offset = max(0, dayOfYear - 1) % topics.count
            let rotated = topics.dropFirst(offset) + topics.prefix(offset)
            guard !interests.isEmpty else { return leading + rotated }

            // Keep familiar topics and new discoveries adjacent. Rotate within
            // a few similarly ranked picks instead of permanently pinning one.
            let personal = interests.map { name in
                topics.first { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame } ?? Self(name)
            }
            var mixed = leading
            let keys = Set(interests.map { $0.lowercased() })
            var other = rotated.filter { !keys.contains($0.rawValue.lowercased()) }.makeIterator()
            for start in stride(from: 0, to: personal.count, by: 4) {
                let group = personal.dropFirst(start).prefix(4)
                let index = max(0, dayOfYear - 1) % group.count
                for category in group.dropFirst(index) + group.prefix(index) {
                    mixed.append(category)
                    if let discovery = other.next() { mixed.append(discovery) }
                }
            }
            mixed.append(contentsOf: other)
            return mixed
        }

        func query(in scope: SteamWorkshopDiscoveryQuerySignature) -> SteamWorkshopQuery {
            var query = SteamWorkshopQuery(trendingPeriod: scope.trendingPeriod,
                                           requiredTags: Set(scope.requiredTags),
                                           excludedTags: Set(scope.excludedTags))
            if let topic {
                query.searchText = topic.exact ? "\"\(topic.keyword)\"" : topic.keyword
                query.sort = topic.trending ? .trending : .topRated
                if topic.trending { query.trendingPeriod = .oneYear }
                query.requiredTags.formUnion(topic.included)
                query.excludedTags.formUnion(topic.excluded)
                return query
            }
            switch self {
            case .approved:
                query.requiredTags.insert("Approved")
                query.sort = .newest
            case .popular: break
            case .collections:
                query.scope = .collections
                query.sort = .topRated
                query.requiredTags = scope.showsMatureContent ? [] : ["Everyone"]
                query.excludedTags = []
            default:
                if SidebarFilterSchema.group(.genre).workshopTags.contains(rawValue) {
                    query.requiredTags.insert(rawValue)
                } else {
                    query.searchText = rawValue.lowercased()
                }
            }
            return query
        }
    }

    struct Shelf: Identifiable {
        let title: String
        let items: [SteamWorkshopItem]
        let category: Category?
        var id: String { title }
    }

    let shelves: [Shelf]

    // Keep spotlight rows between the intro and the topics even when an
    // individual query is empty or every result appeared in an earlier row.
    let introCount: Int

    init(items: [SteamWorkshopItem], pages: [Category: [SteamWorkshopItem]] = [:],
         schedule: [Category]) {
        var rows: [Shelf] = []
        var used = Set<String>()
        var intro = 0
        let opening = Set(schedule.prefix(while: { $0 != .collections }))
        for category in schedule where category != .collections {
            let choices = category == .popular ? items : pages[category] ?? []
            let picks = choices.filter { used.insert($0.id).inserted }
            guard !picks.isEmpty else { continue }
            rows.append(Shelf(title: category.shelfTitle, items: picks, category: category))
            if opening.contains(category) { intro += 1 }
        }
        introCount = intro
        shelves = rows
    }
}
