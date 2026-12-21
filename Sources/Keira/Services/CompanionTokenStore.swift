import Foundation
import Security

public enum CompanionTokenStoreError: Error, Equatable, LocalizedError, Sendable {
    case invalidToken
    case invalidStoredToken
    case keychainFailure(operation: String, status: OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidToken:
            return "The pairing token must contain 20–256 visible ASCII characters."
        case .invalidStoredToken:
            return "The pairing token in the Keychain is not valid UTF-8."
        case let .keychainFailure(operation, status):
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return "Could not \(operation) the companion token in the Keychain: \(reason)"
        }
    }
}

/// Stores companion credentials in the local, non-synchronizing Keychain.
/// Properly provisioned apps use the data-protection backend; ad-hoc local
/// builds fall back to the encrypted login Keychain when macOS reports that
/// the data-protection entitlement is unavailable.
public struct CompanionTokenStore: Sendable {
    public static let defaultService = "com.keiraengine.keira.companion"
    public static let defaultAccount = "pairing-token"

    public let service: String
    public let account: String

    public init(
        service: String = CompanionTokenStore.defaultService,
        account: String = CompanionTokenStore.defaultAccount
    ) {
        self.service = service
        self.account = account
    }

    public func saveToken(_ token: String) throws {
        let token = try Self.validatedToken(token)
        do {
            try saveToken(token, using: .dataProtection)
        } catch {
            guard Self.isMissingEntitlement(error) else { throw error }
            try saveToken(token, using: .fileBased)
        }
    }

    public func readToken() throws -> String? {
        do {
            if let token = try readToken(using: .dataProtection) {
                return token
            }
            guard let legacyToken = try readToken(using: .fileBased) else { return nil }
            do {
                try saveToken(legacyToken, using: .dataProtection)
                try? deleteToken(using: .fileBased)
            } catch {
                // The encrypted login-Keychain value remains usable.
            }
            return legacyToken
        } catch {
            guard Self.isMissingEntitlement(error) else { throw error }
            return try readToken(using: .fileBased)
        }
    }

    public func deleteToken() throws {
        var dataProtectionError: Error?
        do {
            try deleteToken(using: .dataProtection)
        } catch {
            if !Self.isMissingEntitlement(error) { dataProtectionError = error }
        }
        do {
            try deleteToken(using: .fileBased)
        } catch {
            if dataProtectionError == nil { throw error }
        }
        if let dataProtectionError { throw dataProtectionError }
    }

    private func saveToken(_ token: String, using backend: KeychainBackend) throws {
        let tokenData = Data(token.utf8)
        let query = baseQuery(using: backend)

        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: tokenData] as CFDictionary
        )
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw CompanionTokenStoreError.keychainFailure(
                operation: "update",
                status: updateStatus
            )
        }

        var addQuery = query
        addQuery[kSecValueData as String] = tokenData
        if backend == .dataProtection {
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw CompanionTokenStoreError.keychainFailure(operation: "save", status: addStatus)
        }
    }

    private func readToken(using backend: KeychainBackend) throws -> String? {
        var query = baseQuery(using: backend)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw CompanionTokenStoreError.keychainFailure(operation: "read", status: status)
        }
        guard let data = result as? Data,
              let token = String(data: data, encoding: .utf8) else {
            throw CompanionTokenStoreError.invalidStoredToken
        }
        guard let validated = try? Self.validatedToken(token) else {
            throw CompanionTokenStoreError.invalidStoredToken
        }
        return validated
    }

    private func deleteToken(using backend: KeychainBackend) throws {
        let status = SecItemDelete(baseQuery(using: backend) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CompanionTokenStoreError.keychainFailure(operation: "delete", status: status)
        }
    }

    public static func validatedToken(_ token: String) throws -> String {
        guard (20 ... 256).contains(token.utf8.count),
              token.unicodeScalars.allSatisfy({ (0x21 ... 0x7E).contains($0.value) }) else {
            throw CompanionTokenStoreError.invalidToken
        }
        return token
    }

    private static func isMissingEntitlement(_ error: Error) -> Bool {
        guard let error = error as? CompanionTokenStoreError,
              case let .keychainFailure(_, status) = error else { return false }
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
