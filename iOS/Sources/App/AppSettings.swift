import Foundation

struct AppSettings: Codable, Equatable, Sendable {
    var allowsMatureContent = false
    var motionEffectsEnabled = true
    var hapticsEnabled = true
    var automaticallyCheckHost = true
    var experimentalPrivateHandoff = false
}

struct PairedHost: Codable, Equatable, Sendable {
    let baseURL: URL
    let displayName: String
}

struct PendingAcquisition: Codable, Equatable, Identifiable, Sendable {
    let itemID: WorkshopIdentifier
    let requestedAt: Date

    var id: String { itemID.rawValue }
}

enum AppPersistence {
    private static let settingsKey = "ios.settings.v1"
    private static let pairedHostKey = "ios.paired-host.v1"
    private static let favoritesKey = "ios.favorites.v1"
    private static let hiddenKey = "ios.hidden-workshop-items.v1"
    private static let pendingKey = "ios.pending-acquisitions.v1"

    static func loadSettings(defaults: UserDefaults = .standard) -> AppSettings {
        decode(AppSettings.self, key: settingsKey, defaults: defaults) ?? AppSettings()
    }

    static func saveSettings(_ settings: AppSettings, defaults: UserDefaults = .standard) {
        encode(settings, key: settingsKey, defaults: defaults)
    }

    static func loadPairedHost(defaults: UserDefaults = .standard) -> PairedHost? {
        decode(PairedHost.self, key: pairedHostKey, defaults: defaults)
    }

    static func savePairedHost(_ host: PairedHost?, defaults: UserDefaults = .standard) {
        if let host { encode(host, key: pairedHostKey, defaults: defaults) }
        else { defaults.removeObject(forKey: pairedHostKey) }
    }

    static func loadFavorites(defaults: UserDefaults = .standard) -> Set<String> {
        Set(decode([String].self, key: favoritesKey, defaults: defaults) ?? [])
    }

    static func saveFavorites(_ favorites: Set<String>, defaults: UserDefaults = .standard) {
        encode(favorites.sorted(), key: favoritesKey, defaults: defaults)
    }

    static func loadHidden(defaults: UserDefaults = .standard) -> Set<String> {
        Set(decode([String].self, key: hiddenKey, defaults: defaults) ?? [])
    }

    static func saveHidden(_ hidden: Set<String>, defaults: UserDefaults = .standard) {
        encode(hidden.sorted(), key: hiddenKey, defaults: defaults)
    }

    static func loadPending(defaults: UserDefaults = .standard) -> [PendingAcquisition] {
        decode([PendingAcquisition].self, key: pendingKey, defaults: defaults) ?? []
    }

    static func savePending(_ pending: [PendingAcquisition], defaults: UserDefaults = .standard) {
        encode(pending, key: pendingKey, defaults: defaults)
    }

    private static func encode<T: Encodable>(
        _ value: T,
        key: String,
        defaults: UserDefaults
    ) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private static func decode<T: Decodable>(
        _ type: T.Type,
        key: String,
        defaults: UserDefaults
    ) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
