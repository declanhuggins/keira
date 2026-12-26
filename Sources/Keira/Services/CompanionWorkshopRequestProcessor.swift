import Foundation

enum CompanionWorkshopRequestAutomationResult: Equatable, Sendable {
    case noAPIKey
    case submittedToSteam
    case rejected
}

/// Best-effort bridge from a persisted mobile request to Steam's existing
/// subscription flow. Persistence and the HTTP response never depend on this
/// experimental API call succeeding.
struct CompanionWorkshopRequestProcessor: Sendable {
    typealias APIKeyProvider = @Sendable () throws -> String?
    typealias DetailsProvider = @Sendable (String) async throws -> SteamWorkshopItem
    typealias SubscriptionSubmitter = @Sendable (SteamWorkshopItem, String) async throws -> Void

    private let apiKeyProvider: APIKeyProvider
    private let detailsProvider: DetailsProvider
    private let subscriptionSubmitter: SubscriptionSubmitter

    init(
        keyStore: SteamWorkshopAPIKeyStore = SteamWorkshopAPIKeyStore(),
        client: SteamWorkshopAPIClient = SteamWorkshopAPIClient()
    ) {
        apiKeyProvider = {
            guard WorkshopAccess.selected(in: .standard, hasKey: true) == .apiKey else { return nil }
            return try keyStore.readAPIKey()
        }
        detailsProvider = { try await client.details(for: $0) }
        subscriptionSubmitter = { item, key in
            try await client.setSubscription(to: true, for: item, apiKey: key)
        }
    }

    init(
        apiKeyProvider: @escaping APIKeyProvider,
        detailsProvider: @escaping DetailsProvider,
        subscriptionSubmitter: @escaping SubscriptionSubmitter
    ) {
        self.apiKeyProvider = apiKeyProvider
        self.detailsProvider = detailsProvider
        self.subscriptionSubmitter = subscriptionSubmitter
    }

    func process(itemID: String) async -> CompanionWorkshopRequestAutomationResult {
        do {
            guard let apiKey = try apiKeyProvider() else { return .noAPIKey }
            let item = try await detailsProvider(itemID)
            guard item.publishedFileID == itemID,
                  item.consumerAppID == SteamWorkshopAPIClient.wallpaperEngineAppID else {
                return .rejected
            }
            try await subscriptionSubmitter(item, apiKey)
            return .submittedToSteam
        } catch {
            return .rejected
        }
    }
}
