import Foundation
import Security

struct CompanionHostTokenStore: Sendable {
    static let account = "host-pairing-token"

    private let store: CompanionTokenStore

    init(
        service: String = CompanionTokenStore.defaultService,
        account: String = CompanionHostTokenStore.account
    ) {
        store = CompanionTokenStore(service: service, account: account)
    }

    func loadOrCreateToken() throws -> String {
        if let existing = try store.readToken() {
            return existing
        }
        let generated = try Self.generateToken()
        try store.saveToken(generated)
        // A racing Keira process may have replaced the same Keychain item.
        return try store.readToken() ?? generated
    }

    func rotateToken() throws -> String {
        let generated = try Self.generateToken()
        try store.saveToken(generated)
        return generated
    }

    static func generateToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw CompanionHostTokenError.randomGenerationFailed(status)
        }
        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

enum CompanionHostTokenError: Error, LocalizedError {
    case randomGenerationFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .randomGenerationFailed(let status):
            "Could not create a secure pairing token (OSStatus \(status))."
        }
    }
}
