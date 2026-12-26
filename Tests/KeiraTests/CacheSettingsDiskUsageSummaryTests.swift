import Foundation
import XCTest
@testable import Keira

final class CacheSettingsDiskUsageSummaryTests: XCTestCase {
    func testOverallDiskUseIncludesManagedCacheAndWallpaperLibraries() {
        let cache = CacheUsageSnapshot(
            categories: [
                CacheUsageCategory(
                    id: "apple-aerials",
                    title: "Apple Aerial videos",
                    directoryURL: URL(fileURLWithPath: "/cache/aerials"),
                    byteCount: 4_000,
                    fileCount: 4
                ),
            ],
            measuredAt: .distantPast
        )
        let libraries = WallpaperLibraryUsageSnapshot(
            categories: [
                WallpaperLibraryUsageCategory(
                    id: "steam",
                    kind: .steam,
                    title: "Steam Workshop (Steam)",
                    directoryURL: URL(fileURLWithPath: "/steam/workshop"),
                    byteCount: 60_000,
                    fileCount: 120
                ),
                WallpaperLibraryUsageCategory(
                    id: "imported",
                    kind: .imported,
                    title: "Imported wallpapers",
                    directoryURL: URL(fileURLWithPath: "/keira/imported"),
                    byteCount: 6_000,
                    fileCount: 12
                ),
            ],
            measuredAt: .distantPast
        )

        let summary = KeiraDiskUsageSummary(cache: cache, libraries: libraries)

        XCTAssertEqual(summary.totalByteCount, 70_000)
        XCTAssertEqual(summary.totalFileCount, 136)
    }
}
