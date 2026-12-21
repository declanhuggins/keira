import XCTest
@testable import Keira

@MainActor
final class CacheNetworkPreferencesTests: XCTestCase {
    func testDefaultsAndPersistence() {
        let suite = "CacheNetworkPreferencesTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let preferences = CacheNetworkPreferences(defaults: defaults)
        XCTAssertEqual(preferences.appleMediaNetworkMode, .streamAndDownload)
        XCTAssertEqual(preferences.managedCacheBudget, .eightGB)
        XCTAssertTrue(preferences.automaticallyPrunesCache)

        preferences.appleMediaNetworkMode = .offline
        preferences.managedCacheBudget = .fourGB
        preferences.automaticallyPrunesCache = false

        let restored = CacheNetworkPreferences(defaults: defaults)
        XCTAssertEqual(restored.appleMediaNetworkMode, .offline)
        XCTAssertEqual(restored.managedCacheBudget, .fourGB)
        XCTAssertFalse(restored.automaticallyPrunesCache)
    }
}
