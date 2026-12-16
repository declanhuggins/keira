import Foundation

public enum PairingContractError: Error, Equatable, LocalizedError, Sendable {
    case malformedLink
    case unexpectedRoute
    case missingField(String)
    case duplicateField(String)
    case unexpectedField(String)
    case unsupportedVersion
    case invalidDisplayName
    case invalidAdvertisement(String)

    public var errorDescription: String? {
        switch self {
        case .malformedLink:
            "That QR code is not a valid Keira pairing code."
        case .unexpectedRoute:
            "That link is not a Keira Desktop pairing link."
        case .missingField(let field):
            "The pairing code is missing its \(field)."
        case .duplicateField(let field):
            "The pairing code contains \(field) more than once."
        case .unexpectedField(let field):
            "The pairing code contains an unsupported field: \(field)."
        case .unsupportedVersion:
            "This pairing code was created by an incompatible version of Keira Desktop."
        case .invalidDisplayName:
            "The desktop name in the pairing code is invalid."
        case .invalidAdvertisement(let reason):
            "That nearby service is not a compatible Keira Desktop: \(reason)."
        }
    }
}

/// The secret-bearing pairing handoff displayed by KEIRA Desktop.
///
/// The token must never be included in Bonjour TXT records. Parsing validates
/// the complete endpoint and credential before either value reaches UI state.
public struct PairingInvite: Equatable, Sendable {
    public static let scheme = "keira"
    public static let route = "pair"
    public static let version = "1"
    public static let maximumLinkBytes = 8 * 1_024
    public static let maximumDisplayNameBytes = 128

    public let baseURL: URL
    public let token: String
    public let displayName: String?

    public init(parsing source: String) throws {
        guard !source.isEmpty, source.utf8.count <= Self.maximumLinkBytes,
              Self.hasValidPercentEscapes(source),
              let url = URL(string: source) else {
            throw PairingContractError.malformedLink
        }
        try self.init(url: url)
    }

    public init(url: URL) throws {
        guard url.absoluteString.utf8.count <= Self.maximumLinkBytes,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw PairingContractError.malformedLink
        }
        guard components.scheme?.lowercased() == Self.scheme,
              components.host?.lowercased() == Self.route,
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.fragment == nil,
              components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/" else {
            throw PairingContractError.unexpectedRoute
        }

        let fields = try Self.parseQuery(components.percentEncodedQuery)

        guard let version = fields["v"] else {
            throw PairingContractError.missingField("protocol version")
        }
        guard version == Self.version else { throw PairingContractError.unsupportedVersion }
        guard let address = fields["url"] else {
            throw PairingContractError.missingField("desktop address")
        }
        guard let enteredURL = URL(string: address) else {
            throw CompanionClientError.invalidEndpoint("the QR address could not be read")
        }
        let baseURL = try CompanionClient.validate(baseURL: enteredURL)
        guard let rawToken = fields["token"] else {
            throw PairingContractError.missingField("pairing credential")
        }
        let token = try CredentialStore.validatePairingToken(rawToken)
        guard token == rawToken else { throw CredentialStoreError.invalidValue }
        let name = try fields["name"].map(Self.validateDisplayName)

        self.baseURL = baseURL
        self.token = token
        displayName = name
    }

    private static func fieldTitle(_ field: String) -> String {
        switch field {
        case "v": "protocol version"
        case "url": "desktop address"
        case "token": "pairing credential"
        case "name": "desktop name"
        default: field
        }
    }

    private static func parseQuery(_ query: String?) throws -> [String: String] {
        guard let query, !query.isEmpty else { throw PairingContractError.malformedLink }
        let allowedFields = Set(["v", "url", "token", "name"])
        var fields: [String: String] = [:]

        for field in query.split(separator: "&", omittingEmptySubsequences: false) {
            guard !field.isEmpty,
                  let separator = field.firstIndex(of: "=") else {
                throw PairingContractError.malformedLink
            }
            let name = String(field[..<separator])
            let encodedValue = String(field[field.index(after: separator)...])
            guard allowedFields.contains(name) else {
                throw PairingContractError.unexpectedField(name)
            }
            guard fields[name] == nil else {
                throw PairingContractError.duplicateField(name)
            }
            guard !encodedValue.isEmpty,
                  isRFC3986EncodedValue(encodedValue),
                  let value = encodedValue.removingPercentEncoding,
                  !value.isEmpty else {
                throw PairingContractError.missingField(fieldTitle(name))
            }
            fields[name] = value
        }
        return fields
    }

    /// Desktop encodes query values using the RFC 3986 unreserved set. Requiring
    /// reserved bytes to be escaped prevents ambiguous nested URLs and tokens.
    private static func isRFC3986EncodedValue(_ source: String) -> Bool {
        let bytes = Array(source.utf8)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            let isUnreserved = (0x41 ... 0x5a).contains(byte)
                || (0x61 ... 0x7a).contains(byte)
                || (0x30 ... 0x39).contains(byte)
                || [0x2d, 0x2e, 0x5f, 0x7e].contains(byte)
            if isUnreserved {
                index += 1
                continue
            }
            guard byte == 0x25, index + 2 < bytes.count,
                  isHex(bytes[index + 1]), isHex(bytes[index + 2]) else {
                return false
            }
            index += 3
        }
        return true
    }

    private static func isHex(_ byte: UInt8) -> Bool {
        (0x30 ... 0x39).contains(byte)
            || (0x41 ... 0x46).contains(byte)
            || (0x61 ... 0x66).contains(byte)
    }

    private static func hasValidPercentEscapes(_ source: String) -> Bool {
        let bytes = Array(source.utf8)
        var index = 0
        while index < bytes.count {
            guard bytes[index] == 0x25 else {
                index += 1
                continue
            }
            guard index + 2 < bytes.count,
                  isHex(bytes[index + 1]), isHex(bytes[index + 2]) else {
                return false
            }
            index += 3
        }
        return true
    }

    public static func validateDisplayName(_ source: String) throws -> String {
        let name = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              name.utf8.count <= maximumDisplayNameBytes,
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw PairingContractError.invalidDisplayName
        }
        return name
    }
}

/// Public metadata advertised over Bonjour. This intentionally has no token.
public struct PairingAdvertisement: Equatable, Sendable {
    public static let serviceType = "_keira._tcp"

    public let displayName: String
    public let protocolVersion: Int
    public let appID: String

    public init(serviceName: String, txt: [String: String]) throws {
        let supportedKeys = Set(["v", "appId", "name"])
        let normalizedKeys = Set(txt.keys.map { $0.lowercased() })
        guard normalizedKeys.isDisjoint(with: ["token", "secret", "authorization"]) else {
            throw PairingContractError.invalidAdvertisement("credentials must not be advertised")
        }
        guard Set(txt.keys).isSubset(of: supportedKeys) else {
            throw PairingContractError.invalidAdvertisement("unsupported TXT fields")
        }
        guard txt["v"] == PairingInvite.version else {
            throw PairingContractError.invalidAdvertisement("unsupported protocol version")
        }
        guard txt["appId"] == CompanionClient.wallpaperEngineAppID else {
            throw PairingContractError.invalidAdvertisement("unexpected Steam App ID")
        }
        let name = try PairingInvite.validateDisplayName(txt["name"] ?? serviceName)

        displayName = name
        protocolVersion = CompanionClient.protocolVersion
        appID = CompanionClient.wallpaperEngineAppID
    }
}

public enum PairingMethod: String, CaseIterable, Equatable, Sendable {
    case scan
    case nearby
    case manual
}

public enum PairingInviteProvenance: Equatable, Sendable {
    /// Read directly by KEIRA's in-app camera scanner after a user chooses Scan.
    case inAppQRScanner
    /// Delivered by the operating system from another app or system surface.
    case externalURL
}

public enum PairingFlowPhase: Equatable, Sendable {
    case idle
    case scanning
    case resolving
    case verifying
    case failed(String)
    case verified

    public var isBusy: Bool {
        switch self {
        case .resolving, .verifying: true
        default: false
        }
    }
}

/// Value state shared by the pairing UI and hermetic transition tests.
public struct PairingFlowState: Equatable, Sendable {
    public var method: PairingMethod
    public var address: String
    public var token: String
    public var displayName: String?
    public private(set) var phase: PairingFlowPhase
    public private(set) var inviteProvenance: PairingInviteProvenance?

    public init(
        method: PairingMethod = .scan,
        address: String = "",
        token: String = "",
        displayName: String? = nil,
        phase: PairingFlowPhase = .idle,
        inviteProvenance: PairingInviteProvenance? = nil
    ) {
        self.method = method
        self.address = address
        self.token = token
        self.displayName = displayName
        self.phase = phase
        self.inviteProvenance = inviteProvenance
    }

    public mutating func beginScanning() {
        method = .scan
        phase = .scanning
        inviteProvenance = nil
    }

    public mutating func apply(
        _ invite: PairingInvite,
        provenance: PairingInviteProvenance
    ) {
        address = invite.baseURL.absoluteString
        token = invite.token
        displayName = invite.displayName
        inviteProvenance = provenance
        switch provenance {
        case .inAppQRScanner:
            phase = .verifying
        case .externalURL:
            method = .manual
            phase = .idle
        }
    }

    public mutating func beginResolving() {
        phase = .resolving
    }

    public mutating func prefill(address: URL, displayName: String) {
        method = .manual
        self.address = address.absoluteString
        self.displayName = displayName
        phase = .idle
        inviteProvenance = nil
    }

    public mutating func beginVerification() {
        phase = .verifying
    }

    public mutating func fail(_ message: String) {
        phase = .failed(message)
    }

    public mutating func complete() {
        phase = .verified
    }

    public mutating func retry() {
        phase = method == .scan ? .scanning : .idle
    }
}
