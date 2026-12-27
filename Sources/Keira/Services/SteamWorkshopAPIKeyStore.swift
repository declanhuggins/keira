import Foundation
import Observation
import Security
import WebKit

enum SteamWorkshopAPIKeyStoreError: Error, Equatable, LocalizedError, Sendable {
    case invalidKey
    case invalidStoredKey
    case keychainFailure(operation: String, status: OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidKey:
            return "A Steam Web API key must contain exactly 32 hexadecimal characters."
        case .invalidStoredKey:
            return "The Steam Web API key stored in Keychain is not valid."
        case let .keychainFailure(operation, status):
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return "Could not \(operation) the Steam Web API key in Keychain: \(reason)"
        }
    }
}

/// Stores the user's Steam Web API key locally. It is deliberately separate
/// from UserDefaults so the credential never appears in Keira's preferences.
/// Properly provisioned builds use the data-protection Keychain. Ad-hoc local
/// builds have no application access group, so they fall back to the encrypted
/// login Keychain only when macOS reports a missing entitlement.
struct SteamWorkshopAPIKeyStore: Sendable {
    static let defaultService = "com.keiraengine.steam-web-api"
    static let defaultAccount = "user-api-key"

    let service: String
    let account: String

    init(
        service: String = SteamWorkshopAPIKeyStore.defaultService,
        account: String = SteamWorkshopAPIKeyStore.defaultAccount
    ) {
        self.service = service
        self.account = account
    }

    private var item: SteamKeychainItem { SteamKeychainItem(service: service, account: account) }

    func saveAPIKey(_ rawKey: String) throws {
        try item.save(Data(Self.validatedKey(rawKey).utf8))
    }

    func readAPIKey() throws -> String? {
        guard let data = try item.read() else { return nil }
        guard let key = String(data: data, encoding: .utf8), let validated = try? Self.validatedKey(key)
        else { throw SteamWorkshopAPIKeyStoreError.invalidStoredKey }
        return validated
    }

    func deleteAPIKey() throws { try item.delete() }

    static func validatedKey(_ rawKey: String) throws -> String {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let hexadecimal = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        guard key.count == 32,
              key.unicodeScalars.allSatisfy(hexadecimal.contains) else {
            throw SteamWorkshopAPIKeyStoreError.invalidKey
        }
        return key.uppercased()
    }
}

/// API keys and Steam Guard sessions use different services and account IDs.
struct SteamKeychainItem: Sendable {
    let service: String
    let account: String

    func save(_ key: Data) throws {
        do {
            try save(key, using: .dataProtection)
        } catch {
            guard Self.isMissingEntitlement(error) else { throw error }
            try save(key, using: .fileBased)
        }
    }

    func read() throws -> Data? {
        do {
            if let key = try read(using: .dataProtection) {
                return key
            }

            // A newly provisioned build may be opening a key created by an
            // earlier ad-hoc build. Read it once, then migrate it to the
            // data-protection Keychain without risking loss on failure.
            guard let legacyKey = try read(using: .fileBased) else {
                return nil
            }
            do {
                try save(legacyKey, using: .dataProtection)
                try? delete(using: .fileBased)
            } catch {
                // The encrypted login-Keychain value remains usable.
            }
            return legacyKey
        } catch {
            guard Self.isMissingEntitlement(error) else { throw error }
            return try read(using: .fileBased)
        }
    }

    func delete() throws {
        var dataProtectionError: Error?
        do {
            try delete(using: .dataProtection)
        } catch {
            if !Self.isMissingEntitlement(error) {
                dataProtectionError = error
            }
        }

        do {
            try delete(using: .fileBased)
        } catch {
            if dataProtectionError == nil {
                throw error
            }
        }

        if let dataProtectionError {
            throw dataProtectionError
        }
    }

    private func save(_ data: Data, using backend: KeychainBackend) throws {
        let query = baseQuery(using: backend)

        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw SteamWorkshopAPIKeyStoreError.keychainFailure(
                operation: "update",
                status: updateStatus
            )
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        if backend == .dataProtection {
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw SteamWorkshopAPIKeyStoreError.keychainFailure(
                operation: "save",
                status: addStatus
            )
        }
    }

    private func read(using backend: KeychainBackend) throws -> Data? {
        var query = baseQuery(using: backend)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw SteamWorkshopAPIKeyStoreError.keychainFailure(
                operation: "read",
                status: status
            )
        }
        guard let data = result as? Data else {
            throw SteamWorkshopAPIKeyStoreError.invalidStoredKey
        }
        return data
    }

    private func delete(using backend: KeychainBackend) throws {
        let status = SecItemDelete(baseQuery(using: backend) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SteamWorkshopAPIKeyStoreError.keychainFailure(
                operation: "delete",
                status: status
            )
        }
    }

    private static func isMissingEntitlement(_ error: Error) -> Bool {
        guard let error = error as? SteamWorkshopAPIKeyStoreError,
              case let .keychainFailure(_, status) = error else {
            return false
        }
        return status == errSecMissingEntitlement
    }

    private func baseQuery(using backend: KeychainBackend) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if backend == .dataProtection {
            query[kSecAttrSynchronizable as String] = kCFBooleanFalse
            query[kSecUseDataProtectionKeychain as String] = kCFBooleanTrue
        }
        return query
    }

    private enum KeychainBackend: Equatable {
        case dataProtection
        case fileBased
    }
}

enum WorkshopAccess: String, CaseIterable {
    case guest, steam, apiKey
    static let preference = "workshop.access"

    static func selected(in defaults: UserDefaults, hasKey: Bool) -> Self {
        defaults.string(forKey: preference).flatMap(Self.init(rawValue:)) ?? (hasKey ? .apiKey : .guest)
    }
}

@MainActor
@Observable
final class SteamWorkshopCredentials {
    static let shared: SteamWorkshopCredentials = {
        let credentials = SteamWorkshopCredentials()
        // Retire only the old, isolated Steam sign-in store. Never read its
        // cookies or touch Safari, the Steam app or a wallpaper's web data.
        if credentials.defaults.object(forKey: "workshop.communityConnected") != nil {
            Task { @MainActor in
                let storeID = UUID(uuidString: "850A8098-7966-4DA8-A817-AB89316BF5D5")!
                await credentials.clearLegacyBrowser(WKWebsiteDataStore(forIdentifier: storeID))
            }
        }
        return credentials
    }()

    // Clear data through an initialized store, as the old Sign Out action did.
    // Removing a store by identifier during cold launch can crash WebKit.
    func clearLegacyBrowser(_ store: WKWebsiteDataStore) async {
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        defaults.removeObject(forKey: "workshop.communityConnected")
    }

    private(set) var access: WorkshopAccess
    private(set) var subscriptions: SteamSubscriptions?
    private(set) var steamSession: WorkshopSteamSession?
    private(set) var downloadBusy = false
    private var expired = false
    private(set) var keyRevision = 0
    private(set) var errorMessage: String?
    private var savedKey: String?
    @ObservationIgnored private let keyStore: SteamWorkshopAPIKeyStore
    @ObservationIgnored private let defaults: UserDefaults

    init(keyStore: SteamWorkshopAPIKeyStore = SteamWorkshopAPIKeyStore(), defaults: UserDefaults = .standard) {
        self.keyStore = keyStore
        self.defaults = defaults
        if let data = defaults.data(forKey: "workshop.localSession") {
            steamSession = try? JSONDecoder().decode(WorkshopSteamSession.self, from: data)
        }
        let key: String?
        // On first launch preserve existing API key users. Once Guest or
        // Steam is selected, leave Keychain alone until API Key is chosen.
        do { key = WorkshopAccess.selected(in: defaults, hasKey: true) == .apiKey ? try keyStore.readAPIKey() : nil }
        catch { key = nil; errorMessage = error.localizedDescription }
        savedKey = key
        access = WorkshopAccess.selected(in: defaults, hasKey: key != nil)
        updateSubscriptions()
    }

    var apiKey: String? { access == .apiKey ? savedKey : nil }
    var hasAPIKey: Bool { apiKey != nil }
    var canManageSubscriptions: Bool { subscriptions != nil }

    var needsSteamSignIn: Bool {
        guard let steamSession else { return true }
        return expired || steamSession.isLegacy || !WorkshopSteamSession.validName(steamSession.name)
    }
    var activeSteamSession: WorkshopSteamSession? { access == .guest || needsSteamSignIn ? nil : steamSession }

    func beginDownload() -> Bool {
        guard !downloadBusy else { return false }
        downloadBusy = true
        return true
    }

    func finishDownload() { downloadBusy = false }

    func remember(_ session: WorkshopSteamSession, paths: KeiraFileSystemPaths = .current) throws {
        let data = try JSONEncoder().encode(session)
        if let previous = steamSession, previous.id != session.id { try previous.remove(in: paths) }
        defaults.set(data, forKey: "workshop.localSession")
        steamSession = session
        expired = false
        select(access == .guest ? .steam : access)
    }

    func signOutOfSteam(paths: KeiraFileSystemPaths = .current) throws {
        guard !downloadBusy else { return }
        try steamSession?.remove(in: paths)
        defaults.removeObject(forKey: "workshop.localSession")
        steamSession = nil
        expired = false
        select(access == .steam ? .guest : access)
    }

    func select(_ choice: WorkshopAccess) {
        defaults.set(choice.rawValue, forKey: WorkshopAccess.preference)
        if choice != .apiKey { savedKey = nil }
        else if savedKey == nil {
            do { savedKey = try keyStore.readAPIKey(); errorMessage = nil }
            catch { errorMessage = error.localizedDescription }
        }
        access = choice
        updateSubscriptions()
        keyRevision &+= 1
    }

    func expire(_ session: WorkshopSteamSession) {
        guard session == activeSteamSession else { return }
        expired = true
        if access == .steam {
            updateSubscriptions()
            keyRevision &+= 1
        }
    }

    private func updateSubscriptions() {
        subscriptions?.close()
        if let apiKey {
            subscriptions = SteamSubscriptions(account: .apiKey(apiKey))
        } else if access == .steam, let activeSteamSession {
            subscriptions = SteamSubscriptions(account: .steam(activeSteamSession), onExpired: { [weak self] in
                self?.expire(activeSteamSession)
            })
        } else {
            subscriptions = nil
        }
    }

    var maskedAPIKey: String? {
        guard let savedKey else { return nil }
        return "••••••••••••••••••••••••\(savedKey.suffix(8))"
    }

    func save(_ rawKey: String) throws {
        let key = try SteamWorkshopAPIKeyStore.validatedKey(rawKey)
        try keyStore.saveAPIKey(key)
        savedKey = key
        errorMessage = nil
        select(.apiKey)
    }

    func remove() throws {
        try keyStore.deleteAPIKey()
        savedKey = nil
        errorMessage = nil
        if access == .apiKey { select(.guest) }
    }
}
