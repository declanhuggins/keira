import Foundation

/// PublishedFile uses fixed64 IDs for membership, but varints for changes.
/// Only individual Wallpaper Engine items and the subscriptions list are in scope.
struct SteamSubscriptionRequest: Sendable {
    private typealias P = SteamMessage
    private static let app = SteamDepot.workshop.rawValue
    private static let subscriptions: UInt64 = 1
    static let batchSize = 100
    let method: String
    let body: Data

    private static func number(_ id: String) throws -> UInt64 {
        guard WorkshopLinks(id) != nil, let number = UInt64(id), number != .max else {
            throw SteamWorkshopAPIError.invalidRequest
        }
        return number
    }

    init(checking ids: [String]) throws {
        guard (1...Self.batchSize).contains(ids.count), Set(ids).count == ids.count else {
            throw SteamWorkshopAPIError.invalidRequest
        }
        method = "PublishedFile.AreFilesInSubscriptionList"
        var data = P.uint(1, Self.app)
        for id in ids { data += P.id(2, try Self.number(id)) }
        body = data + P.uint(3, Self.subscriptions)
    }

    init(subscribe: Bool, id: String) throws {
        method = subscribe ? "PublishedFile.Subscribe" : "PublishedFile.Unsubscribe"
        var data = P.uint(1, try Self.number(id)) + P.uint(2, Self.subscriptions)
        data += P.uint(3, Self.app) + P.uint(4, 1) // notify the Steam client
        if subscribe { data += P.uint(5, 1) } // include required items
        body = data
    }

    static func subscribedIDs(in reply: SteamMessage, checking ids: [String]) throws -> Set<String> {
        var pending = Set(ids)
        var subscribed = Set<String>()
        for row in reply.all(1) {
            let entry = try P(row)
            let id = String(entry.number(1))
            guard pending.remove(id) != nil, entry.number(2) <= 1 else {
                throw SteamWorkshopAPIError.invalidResponse
            }
            if entry.number(2) == 1 { subscribed.insert(id) }
        }
        // An incomplete response must never turn an unknown state into Subscribe.
        guard pending.isEmpty else { throw SteamWorkshopAPIError.invalidResponse }
        return subscribed
    }
}

protocol SteamSubscriptionConnection: Sendable {
    func subscription(_ request: SteamSubscriptionRequest) async throws -> SteamMessage
    func close()
}

extension SteamConnection: SteamSubscriptionConnection {}

/// One instance per account revision. Never infer native subscription status
/// from a different account's Steam desktop installation.
@MainActor
final class SteamSubscriptions {
    enum Account: Equatable {
        case steam(WorkshopSteamSession)
        case apiKey(String)
    }

    let account: Account
    private var network: URLSession?
    private var idle: (any SteamSubscriptionConnection)?
    private var expiry: Task<Void, Never>?
    private var closed = false

    typealias Connect = (WorkshopSteamSession, URLSession) async throws -> any SteamSubscriptionConnection
    private let connect: Connect
    private let onExpired: () -> Void

    init(account: Account, connect: @escaping Connect = SteamSubscriptions.open,
         onExpired: @escaping () -> Void = {}) {
        self.account = account
        self.connect = connect
        self.onExpired = onExpired
    }

    private static func open(_ session: WorkshopSteamSession, network: URLSession) async throws -> any SteamSubscriptionConnection {
        let login = try await Task.detached(priority: .userInitiated) { try session.login() }.value
        try Task.checkCancellation()
        let client = try await SteamConnection.connect(using: network)
        do {
            try await client.logOn(login)
            return client
        } catch {
            client.close()
            throw error
        }
    }

    func close() {
        closed = true
        expiry?.cancel()
        idle?.close()
        idle = nil
        network?.invalidateAndCancel()
        network = nil
    }

    func subscribedIDs(_ ids: [String]) async throws -> Set<String> {
        guard !closed else { throw CancellationError() }
        if case .apiKey = account {
            let ledger = await Task.detached(priority: .utility) {
                SteamWorkshopSubscriptionLookup().subscribedItemIDs()
            }.value
            guard let ledger else { throw SubscriptionError.desktopUnavailable }
            return ledger.intersection(ids)
        }
        var result = Set<String>()
        let unique = Array(Set(ids))
        let size = SteamSubscriptionRequest.batchSize
        for offset in stride(from: 0, to: unique.count, by: size) {
            let batch = Array(unique[offset..<min(offset + size, unique.count)])
            let reply = try await send(SteamSubscriptionRequest(checking: batch))
            result.formUnion(try SteamSubscriptionRequest.subscribedIDs(in: reply, checking: batch))
        }
        return result
    }

    func set(_ subscribe: Bool, id: String, item: SteamWorkshopItem? = nil) async throws {
        guard !closed else { throw CancellationError() }
        guard WorkshopLinks(id) != nil else { throw SteamWorkshopAPIError.invalidRequest }
        if let item {
            guard !item.isCollection, item.id == id else { throw SteamWorkshopAPIError.invalidRequest }
            guard item.consumerAppID == SteamWorkshopAPIClient.wallpaperEngineAppID else {
                throw SteamWorkshopAPIError.wrongWorkshop
            }
        }
        switch account {
        case .apiKey(let key):
            try await SteamWorkshopAPIClient().setSubscription(to: subscribe, forPublishedFileID: id, apiKey: key)
        case .steam:
            _ = try await send(SteamSubscriptionRequest(subscribe: subscribe, id: id))
        }
    }

    // Lease a connection to one request at a time. A quick selection change
    // or batch can reuse it without logging on for every wallpaper.
    private func send(_ request: SteamSubscriptionRequest) async throws -> SteamMessage {
        guard !closed, case .steam(let session) = account else { throw CancellationError() }
        try Task.checkCancellation()
        var connection = idle
        idle = nil
        expiry?.cancel()
        do {
            if connection == nil {
                let network = self.network ?? SteamTransfer.network()
                self.network = network
                connection = try await connect(session, network)
            }
            try Task.checkCancellation()
            guard !closed, let connection else { throw CancellationError() }
            let response = try await connection.subscription(request)
            guard !closed else { throw CancellationError() }
            idle?.close()
            expiry?.cancel()
            idle = connection
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                self?.idle?.close()
                self?.idle = nil
            }
            return response
        } catch {
            connection?.close()
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            switch error {
            case WorkshopDownloadError.signIn:
                onExpired()
                throw error
            case WorkshopDownloadError.keychain, is SteamWorkshopAPIError:
                throw error
            case WorkshopDownloadError.license: throw SubscriptionError.denied
            default: throw SubscriptionError.unavailable
            }
        }
    }

    enum SubscriptionError: LocalizedError {
        case desktopUnavailable, denied, unavailable

        var errorDescription: String? {
            switch self {
            case .desktopUnavailable: "Couldn’t read Steam subscriptions. Open Steam and try again."
            case .denied: "Steam denied access to this Workshop item."
            case .unavailable: "Couldn’t reach Steam. Check your connection and try again."
            }
        }
    }
}
