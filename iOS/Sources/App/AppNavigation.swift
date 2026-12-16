import Foundation

enum AppTab: String, Hashable, CaseIterable {
    case home
    case discover
    case library
    case settings
}

enum AppRoute: Hashable {
    case project(String)
    case player(String)
    case hostPairing
    case export(String)
}

enum AppSheet: Identifiable, Hashable {
    /// Exact-ID lookup routes through the required paired desktop workflow.
    case acquire
    case pairHost
    case export(String)

    var id: String {
        switch self {
        case .acquire: "acquire"
        case .pairHost: "pair-host"
        case .export(let projectID): "export:\(projectID)"
        }
    }
}

struct AppNotice: Identifiable, Equatable {
    enum Kind: Equatable {
        case success
        case information
        case error
    }

    let id = UUID()
    let kind: Kind
    let title: String
    let message: String
}

struct ProjectPresentation: Identifiable, Hashable {
    let projectID: String

    var id: String { projectID }
}
