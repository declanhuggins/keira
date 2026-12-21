import Foundation

/// Only IDs and search parameters cross from the public feed into Steam requests.
/// Titles, authorship, ratings and artwork are resolved independently through Steam.
struct WorkshopRecommendations: Equatable, Sendable {
    struct Creator: Equatable, Sendable {
        let id: String
        let cover: String
    }

    struct Topic: Hashable, Sendable {
        let keyword: String
        let exact: Bool
        let trending: Bool
        let included: Set<String>
        let excluded: Set<String>
    }

    var creators: [Creator] = []
    var collections: [String] = []
    var collectionCovers: [String: String] = [:]
    var topics: [Topic] = []

    static let endpoint = URL(string: "https://www.wallpaperengineapi.com/api/explore/v1")!
    static let byteLimit = 512 * 1024

    static func fetch() async throws -> Self {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 6
        let session = URLSession(configuration: config, delegate: SteamWorkshopAPISessionDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: endpoint)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == endpoint,
              http.expectedContentLength <= byteLimit else { throw SteamWorkshopAPIError.invalidResponse }
        var data = Data()
        for try await byte in bytes {
            guard data.count < byteLimit else { throw SteamWorkshopAPIError.invalidResponse }
            data.append(byte)
        }
        return try decode(data)
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= byteLimit,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let rows = response["items"] as? [Any], rows.count <= 1024 else {
            throw SteamWorkshopAPIError.invalidResponse
        }
        func valid(_ value: String) -> Bool {
            !value.isEmpty && value.utf8.count <= 100 && value.rangeOfCharacter(from: .controlCharacters) == nil
        }
        var result = Self()
        var keywords = Set<String>()
        var creators = Set<String>()
        for case let row as [String: Any] in rows {
            let id = row["itemid"] as? String ?? ""
            switch row["category"] as? String {
            case "creator":
                guard result.creators.count < 100, WorkshopLinks(id) != nil,
                      let cover = row["coversubmission"] as? String, WorkshopLinks(cover) != nil,
                      creators.insert(id).inserted else { continue }
                result.creators.append(Creator(id: id, cover: cover))
            case "collection":
                guard result.collections.count < 64, WorkshopLinks(id) != nil,
                      !result.collections.contains(id) else { continue }
                result.collections.append(id)
                if let cover = row["coversubmission"] as? String, WorkshopLinks(cover) != nil {
                    result.collectionCovers[id] = cover
                }
            case "keyword":
                guard result.topics.count < 128,
                      let keyword = (row["keyword"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      valid(keyword), !keyword.contains("\""),
                      let type = (row["querytypes"] as? [String])?.first,
                      ["trend_year", "top_rated"].contains(type) else { continue }
                let included = row["includetags"] as? [String] ?? []
                let excluded = row["excludetags"] as? [String] ?? []
                guard included.count + excluded.count <= 20, (included + excluded).allSatisfy(valid),
                      keywords.insert(keyword.lowercased()).inserted else { continue }
                result.topics.append(Topic(keyword: keyword, exact: row["exact"] as? Bool == true,
                                           trending: type == "trend_year",
                                           included: Set(included), excluded: Set(excluded)))
            default: continue
            }
        }
        guard result != Self() else { throw SteamWorkshopAPIError.invalidResponse }
        return result
    }
}
