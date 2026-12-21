import Foundation

/// Shared wire contract for zero-configuration Keira pairing.
///
/// The bearer token is carried only by the user-visible QR payload. Bonjour is
/// intentionally non-secret discovery metadata and must never contain it.
enum CompanionPairingContract {
    static let protocolVersion = 1
    static let wallpaperEngineAppID = "431960"
    static let bonjourServiceType = "_keira._tcp"

    static func bonjourTXTRecord(displayName: String?) -> [String: String] {
        var record = [
            "v": String(protocolVersion),
            "appId": wallpaperEngineAppID,
        ]
        if let displayName = boundedDisplayName(displayName) {
            record["name"] = displayName
        }
        return record
    }

    /// Builds the exact deep-link form consumed by Keira for iOS.
    ///
    /// Values are encoded once with the RFC 3986 unreserved set, including the
    /// nested base URL's `:` and `/` characters. `URLComponents.queryItems` on
    /// the receiving side performs the corresponding single decode.
    static func pairingURL(
        baseURL: URL,
        token: String,
        displayName: String?
    ) throws -> URL {
        guard baseURL.scheme?.lowercased() == "http" || baseURL.scheme?.lowercased() == "https",
              baseURL.host != nil,
              baseURL.user == nil,
              baseURL.password == nil,
              baseURL.query == nil,
              baseURL.fragment == nil,
              baseURL.path.isEmpty || baseURL.path == "/" else {
            throw CompanionPairingContractError.invalidBaseURL
        }
        let token = try CompanionTokenStore.validatedToken(token)

        var components = URLComponents()
        components.scheme = "keira"
        components.host = "pair"
        var queryItems = [
            ("v", String(protocolVersion)),
            ("url", normalizedBaseURL(baseURL).absoluteString),
            ("token", token),
        ]
        if let displayName = boundedDisplayName(displayName) {
            queryItems.append(("name", displayName))
        }
        components.percentEncodedQuery = queryItems
            .map { "\($0.0)=\(percentEncodeQueryValue($0.1))" }
            .joined(separator: "&")
        guard let url = components.url else {
            throw CompanionPairingContractError.invalidBaseURL
        }
        return url
    }

    static func boundedDisplayName(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value
            .precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }

        var result = ""
        for scalar in normalized.unicodeScalars {
            let candidate = result + String(scalar)
            guard candidate.utf8.count <= 128 else { break }
            result = candidate
        }
        return result.isEmpty ? nil : result
    }

    /// DNS-SD service instance labels are limited to 63 UTF-8 bytes. Keep the
    /// richer 128-byte display name in TXT/QR metadata, but use this narrower
    /// form for `NWListener.Service(name:)`.
    static func bonjourServiceInstanceName(_ value: String?) -> String {
        let normalized = boundedDisplayName(value) ?? "Keira"
        var result = ""
        for scalar in normalized.unicodeScalars {
            let candidate = result + String(scalar)
            guard candidate.utf8.count <= 63 else { break }
            result = candidate
        }
        return result.isEmpty ? "Keira" : result
    }

    private static func normalizedBaseURL(_ url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.path = ""
        return components?.url ?? url
    }

    private static func percentEncodeQueryValue(_ value: String) -> String {
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
}

enum CompanionPairingContractError: Error, Equatable, LocalizedError {
    case invalidBaseURL

    var errorDescription: String? {
        "Keira could not construct a safe local pairing address."
    }
}
