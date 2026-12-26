import Foundation
import Security

public enum CredentialStoreError: Error, Equatable, LocalizedError, Sendable {
    case invalidValue
    case unreadableValue
    case keychain(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidValue: "The credential has an invalid format."
        case .unreadableValue: "The Keychain credential is not valid UTF-8."
        case .keychain(let status):
            SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
        }
    }
}

public struct CredentialStore: Sendable {
    /// Matches both the native macOS host and the dependency-free Companion.
    public static let maximumPairingTokenBytes = 256

    public let service: String

    public init(service: String = "com.keiraengine.keira.ios") {
        self.service = service
    }

    public func save(_ value: String, account: String) throws {
        guard !value.isEmpty, !account.isEmpty else { throw CredentialStoreError.invalidValue }
        let query = baseQuery(account: account)
        let data = Data(value.utf8)
        let update = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw CredentialStoreError.keychain(update) }
        var addition = query
        addition[kSecValueData as String] = data
        addition[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(addition as CFDictionary, nil)
        guard status == errSecSuccess else { throw CredentialStoreError.keychain(status) }
    }

    public func read(account: String) throws -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw CredentialStoreError.keychain(status) }
        guard let data = value as? Data, let result = String(data: data, encoding: .utf8) else {
            throw CredentialStoreError.unreadableValue
        }
        return result
    }

    public func delete(account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CredentialStoreError.keychain(status)
        }
    }

    public static func validatePairingToken(_ token: String) throws -> String {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = Array(token.utf8)
        guard bytes.count >= 20,
              bytes.count <= maximumPairingTokenBytes,
              bytes.allSatisfy({ (0x21 ... 0x7e).contains($0) }) else {
            throw CredentialStoreError.invalidValue
        }
        return token
    }

    public static func validateSteamAPIKey(_ key: String) throws -> String {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.count == 32,
              key.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) }) else {
            throw CredentialStoreError.invalidValue
        }
        return key
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecUseDataProtectionKeychain as String: kCFBooleanTrue as Any,
        ]
    }
}
