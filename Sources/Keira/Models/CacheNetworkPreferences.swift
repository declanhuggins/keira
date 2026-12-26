import Foundation
import Observation

enum AppleMediaNetworkMode: String, Codable, CaseIterable, Sendable {
    case offline
    case streamOnly
    case streamAndDownload

    var allowsStreaming: Bool { self != .offline }
    var allowsDownloads: Bool { self == .streamAndDownload }
}

enum ManagedCacheBudget: Int64, Codable, CaseIterable, Sendable {
    case twoGB = 2_147_483_648
    case fourGB = 4_294_967_296
    case eightGB = 8_589_934_592
    case sixteenGB = 17_179_869_184

    var byteCount: Int64 { rawValue }
}

@MainActor
@Observable
final class CacheNetworkPreferences {
    var appleMediaNetworkMode: AppleMediaNetworkMode { didSet { persist() } }
    var managedCacheBudget: ManagedCacheBudget { didSet { persist() } }
    var automaticallyPrunesCache: Bool { didSet { persist() } }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var isLoading = true

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appleMediaNetworkMode = defaults.string(forKey: Keys.appleMediaNetworkMode)
            .flatMap(AppleMediaNetworkMode.init(rawValue:)) ?? .streamAndDownload
        managedCacheBudget = defaults.object(forKey: Keys.managedCacheBudget) == nil
            ? .eightGB
            : ManagedCacheBudget(rawValue: defaults.object(forKey: Keys.managedCacheBudget) as? Int64
                ?? Int64(defaults.integer(forKey: Keys.managedCacheBudget))) ?? .eightGB
        automaticallyPrunesCache =
            defaults.object(forKey: Keys.automaticallyPrunesCache) as? Bool ?? true
        isLoading = false
    }

    private func persist() {
        guard !isLoading else { return }
        defaults.set(appleMediaNetworkMode.rawValue, forKey: Keys.appleMediaNetworkMode)
        defaults.set(managedCacheBudget.rawValue, forKey: Keys.managedCacheBudget)
        defaults.set(automaticallyPrunesCache, forKey: Keys.automaticallyPrunesCache)
    }

    private enum Keys {
        static let appleMediaNetworkMode = "cache.appleMediaNetworkMode"
        static let managedCacheBudget = "cache.managedCacheBudget"
        static let automaticallyPrunesCache = "cache.automaticallyPrunes"
    }
}
