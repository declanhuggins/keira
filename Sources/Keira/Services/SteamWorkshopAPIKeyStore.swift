import Foundation
import Observation
import Security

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

    func saveAPIKey(_ rawKey: String) throws {
        let key = try Self.validatedKey(rawKey)
        do {
            try saveAPIKey(key, using: .dataProtection)
        } catch {
            guard Self.isMissingEntitlement(error) else { throw error }
            try saveAPIKey(key, using: .fileBased)
        }
    }

    func readAPIKey() throws -> String? {
        do {
            if let key = try readAPIKey(using: .dataProtection) {
                return key
            }

            // A newly provisioned build may be opening a key created by an
            // earlier ad-hoc build. Read it once, then migrate it to the
            // data-protection Keychain without risking loss on failure.
            guard let legacyKey = try readAPIKey(using: .fileBased) else {
                return nil
            }
            do {
                try saveAPIKey(legacyKey, using: .dataProtection)
                try? deleteAPIKey(using: .fileBased)
            } catch {
                // The encrypted login-Keychain value remains usable.
            }
            return legacyKey
        } catch {
            guard Self.isMissingEntitlement(error) else { throw error }
            return try readAPIKey(using: .fileBased)
        }
    }

    func deleteAPIKey() throws {
        var dataProtectionError: Error?
        do {
            try deleteAPIKey(using: .dataProtection)
        } catch {
            if !Self.isMissingEntitlement(error) {
                dataProtectionError = error
            }
        }

        do {
            try deleteAPIKey(using: .fileBased)
        } catch {
            if dataProtectionError == nil {
                throw error
            }
        }

        if let dataProtectionError {
            throw dataProtectionError
        }
    }

    static func validatedKey(_ rawKey: String) throws -> String {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let hexadecimal = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        guard key.count == 32,
              key.unicodeScalars.allSatisfy(hexadecimal.contains) else {
            throw SteamWorkshopAPIKeyStoreError.invalidKey
        }
        return key.uppercased()
    }

    private func saveAPIKey(_ key: String, using backend: KeychainBackend) throws {
        let data = Data(key.utf8)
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

    private func readAPIKey(using backend: KeychainBackend) throws -> String? {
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
        guard let data = result as? Data,
              let key = String(data: data, encoding: .utf8),
              let validatedKey = try? Self.validatedKey(key) else {
            throw SteamWorkshopAPIKeyStoreError.invalidStoredKey
        }
        return validatedKey
    }

    private func deleteAPIKey(using backend: KeychainBackend) throws {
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
    static let shared = SteamWorkshopCredentials()

    private(set) var access: WorkshopAccess
    private(set) var communityConnected: Bool
    private(set) var downloadSession: WorkshopDownloadSession?
    private(set) var downloadBusy = false
    private(set) var keyRevision = 0
    private(set) var errorMessage: String?
    private var savedKey: String?
    @ObservationIgnored private let keyStore: SteamWorkshopAPIKeyStore
    @ObservationIgnored private let defaults: UserDefaults

    init(keyStore: SteamWorkshopAPIKeyStore = SteamWorkshopAPIKeyStore(), defaults: UserDefaults = .standard) {
        self.keyStore = keyStore
        self.defaults = defaults
        communityConnected = defaults.bool(forKey: "workshop.communityConnected")
        if let data = defaults.data(forKey: "workshop.localSession") {
            downloadSession = try? JSONDecoder().decode(WorkshopDownloadSession.self, from: data)
        }
        let key: String?
        // On first launch preserve existing API key users. Once Guest or
        // Steam is selected, leave Keychain alone until API Key is chosen.
        do { key = WorkshopAccess.selected(in: defaults, hasKey: true) == .apiKey ? try keyStore.readAPIKey() : nil }
        catch { key = nil; errorMessage = error.localizedDescription }
        savedKey = key
        access = WorkshopAccess.selected(in: defaults, hasKey: key != nil)
    }

    var apiKey: String? { access == .apiKey ? savedKey : nil }
    var hasAPIKey: Bool { apiKey != nil }
    var usesCommunity: Bool { access == .steam && communityConnected }

    var activeDownload: WorkshopDownloadSession? { access == .guest ? nil : downloadSession }

    func beginDownload() -> Bool {
        guard !downloadBusy else { return false }
        downloadBusy = true
        return true
    }

    func finishDownload() { downloadBusy = false }

    func remember(_ session: WorkshopDownloadSession) throws {
        defaults.set(try JSONEncoder().encode(session), forKey: "workshop.localSession")
        downloadSession = session
        if access == .guest { select(.steam) }
    }

    func disconnectDownload(paths: KeiraFileSystemPaths = .current) throws {
        guard !downloadBusy else { return }
        try downloadSession?.remove(in: paths)
        defaults.removeObject(forKey: "workshop.localSession")
        downloadSession = nil
    }

    func select(_ choice: WorkshopAccess) {
        defaults.set(choice.rawValue, forKey: WorkshopAccess.preference)
        if choice != .apiKey { savedKey = nil }
        else if savedKey == nil {
            do { savedKey = try keyStore.readAPIKey(); errorMessage = nil }
            catch { errorMessage = error.localizedDescription }
        }
        access = choice
        keyRevision &+= 1
    }

    func setCommunityConnected(_ connected: Bool) {
        communityConnected = connected
        defaults.set(connected, forKey: "workshop.communityConnected")
        if connected { select(.steam) }
        else if access == .steam { select(.guest) }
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
