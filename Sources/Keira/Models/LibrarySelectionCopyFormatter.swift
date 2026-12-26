import Foundation

enum LibrarySelectionCopyFormatter {
    static func identifiers(for orderedProjectIDs: [String]) -> String {
        orderedProjectIDs.joined(separator: "\n")
    }

    static func filePaths(
        for orderedProjectIDs: [String],
        projects: [WallpaperProject]
    ) -> String {
        var pathsByProjectID: [String: String] = [:]
        for project in projects where pathsByProjectID[project.id] == nil {
            pathsByProjectID[project.id] = project.directoryURL.path
        }
        return orderedProjectIDs
            .compactMap { pathsByProjectID[$0] }
            .joined(separator: "\n")
    }
}
