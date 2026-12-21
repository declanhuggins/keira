import Foundation

/// Only the ranked topic names survive a scan. The Wallpaper Engine feed never
/// receives library data. Steam receives each term as its shelf comes into view.
enum WorkshopLibraryInterests {
    struct Revision: Hashable, Sendable {
        let generation: UInt64
        let favorites: Set<String>
        let hidden: Set<String>
        let showsMatureContent: Bool
    }

    private static func words(_ text: String) -> [String] {
        text.prefix(256).lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(24).map(String.init)
    }

    private static let noise: Set<String> = [
        "the", "and", "with", "for", "from", "of", "by", "in", "on", "to", "a", "an",
        "wallpaper", "wallpapers", "engine", "animated", "live", "animation", "version",
        "audio", "reactive", "responsive", "visualizer", "clock", "customizable", "hd",
        "uhd", "fps", "hdr", "edit", "loop", "video", "scene", "background", "music",
        "interactive", "mouse", "effects", "original", "remastered", "official", "updated"
    ]

    static func ranked(projects: [WallpaperProject], revision: Revision,
                       topics: [WorkshopRecommendations.Topic]) -> [String] {
        let catalog = topics.map(\.keyword) + WorkshopFeed.Category.fallbackTopics.map(\.rawValue)
        var names: [String: String] = [:]
        var abbreviations: [String: String] = [:]
        for name in catalog {
            let tokens = words(name)
            let key = tokens.joined(separator: " ")
            if names[key] == nil { names[key] = name }
            if tokens.count >= 3 {
                abbreviations[String(tokens.compactMap(\.first))] = key
            }
        }
        let genre = Set(SidebarFilterSchema.group(.genre).workshopTags.map { $0.lowercased() })
        var scores: [String: Int] = [:]
        var occurrences: [String: Int] = [:]
        var genreScores: [String: Int] = [:]
        var seen = Set<String>()
        for project in projects {
            if Task.isCancelled { return [] }
            guard let id = project.workshopID, WorkshopLinks(id) != nil,
                  project.sourceHint == nil || project.sourceHint == .workshop,
                  project.kind != .application, !revision.hidden.contains(project.id),
                  revision.showsMatureContent || project.contentRating == .everyone,
                  seen.insert(id).inserted else { continue }
            let weight = revision.favorites.contains(project.id) ? 3 : 1
            let tokens = words(project.title)
            var hits = Set<String>()
            var matched = Set<Int>()
            // Match longer names first. A title like "Sword Art Online" can
            // match the live keyword "SAO" without also boosting "Sword".
            for length in stride(from: min(4, tokens.count), through: 1, by: -1) {
                for start in tokens.indices where start + length <= tokens.count {
                    let range = start..<(start + length)
                    guard matched.isDisjoint(with: range) else { continue }
                    let slice = tokens[range]
                    let text = slice.joined(separator: " ")
                    let initials = String(slice.compactMap(\.first))
                    if let key = names[text] != nil ? text : abbreviations[text] {
                        hits.insert(key)
                        matched.formUnion(range)
                    } else if length >= 3, let acronym = names[initials], acronym == acronym.uppercased() {
                        hits.insert(initials)
                        matched.formUnion(range)
                    } else if (2...3).contains(length), length < tokens.count,
                              text.utf8.count <= 56, slice.allSatisfy({
                                  $0.count >= 2 && $0.allSatisfy(\.isLetter) && !noise.contains($0)
                              }) {
                        hits.insert(text)
                    }
                }
            }
            for key in hits {
                occurrences[key, default: 0] += 1
                scores[key, default: 0] += weight * 4
            }
            for tag in Set(project.tags.prefix(24).map({ $0.lowercased() }))
                where genre.contains(tag) && names[tag] != nil && !hits.contains(tag) {
                genreScores[tag, default: 0] += weight
            }
        }
        // A broad genre on hundreds of items should not bury specific titles.
        for (tag, count) in genreScores { scores[tag, default: 0] += min(3, count) }
        let candidates = scores.keys.filter { names[$0] != nil || occurrences[$0, default: 0] >= 2 }
        let ordered = candidates.sorted {
            let a = scores[$0, default: 0], b = scores[$1, default: 0]
            if a != b { return a > b }
            if $0.count != $1.count { return $0.count > $1.count }
            return $0 < $1
        }
        var selected: [String] = []
        var used = Set<String>()
        for key in ordered {
            let parts = key.split(separator: " ").map(String.init)
            guard used.isDisjoint(with: parts) else { continue }
            selected.append(names[key] ?? key.capitalized)
            used.formUnion(parts)
            if selected.count == 24 { break }
        }
        return selected
    }
}
