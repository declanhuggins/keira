import Darwin
import Foundation
@preconcurrency import Network
import Observation
import dnssd

struct DiscoveredDesktopHost: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let serviceName: String
    let detail: String
    fileprivate let serviceType: String
    fileprivate let domain: String
}

@MainActor
@Observable
final class DesktopHostDiscovery {
    enum Status: Equatable {
        case idle
        case searching
        case ready
        case permissionDenied
        case failed(String)
    }

    private(set) var hosts: [DiscoveredDesktopHost] = []
    private(set) var status: Status = .idle

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private let queue = DispatchQueue(
        label: "com.keiraengine.keira.ios.desktop-discovery",
        qos: .userInitiated
    )

    func start() {
        guard browser == nil else { return }
        generation &+= 1
        let currentGeneration = generation
        status = .searching

        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: PairingAdvertisement.serviceType, domain: nil),
            using: parameters
        )
        self.browser = browser
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.handle(state, generation: currentGeneration)
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                self?.handle(results, generation: currentGeneration)
            }
        }
        browser.start(queue: queue)
    }

    func restart() {
        stop()
        start()
    }

    func stop() {
        generation &+= 1
        browser?.cancel()
        browser = nil
        hosts = []
        if status != .permissionDenied { status = .idle }
    }

    func resolve(_ host: DiscoveredDesktopHost) async throws -> URL {
        guard hosts.contains(host) else {
            throw DesktopHostDiscoveryError.serviceUnavailable
        }
        let resolvedURL = try await BonjourServiceResolver(host: host).resolve()
        return try CompanionClient.validate(baseURL: resolvedURL)
    }

    private func handle(_ state: NWBrowser.State, generation: UInt64) {
        guard generation == self.generation else { return }
        switch state {
        case .setup:
            status = .searching
        case .ready:
            status = .ready
        case .waiting(let error):
            if case .dns(let code) = error,
               code == kDNSServiceErr_PolicyDenied {
                status = .permissionDenied
            } else {
                status = .failed("Nearby discovery is waiting for the local network. Try again when Wi-Fi is available.")
            }
        case .failed(let error):
            status = .failed("Nearby discovery stopped: \(error.localizedDescription)")
            browser?.cancel()
            browser = nil
        case .cancelled:
            if status != .permissionDenied { status = .idle }
        @unknown default:
            status = .failed("Nearby discovery entered an unknown state.")
        }
    }

    private func handle(_ results: Set<NWBrowser.Result>, generation: UInt64) {
        guard generation == self.generation else { return }
        var nextHosts: [DiscoveredDesktopHost] = []
        for result in results {
            guard case .service(let serviceName, let type, let domain, _) = result.endpoint,
                  type.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    == PairingAdvertisement.serviceType,
                  case .bonjour(let record) = result.metadata,
                  let advertisement = try? PairingAdvertisement(
                    serviceName: serviceName,
                    txt: record.dictionary
                  ) else {
                continue
            }
            let id = "\(serviceName)|\(type)|\(domain)"
            nextHosts.append(DiscoveredDesktopHost(
                id: id,
                displayName: advertisement.displayName,
                serviceName: serviceName,
                detail: "Keira Desktop · Same network",
                serviceType: type,
                domain: domain
            ))
        }

        hosts = nextHosts.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        if browser != nil { status = .ready }
    }
}

enum DesktopHostDiscoveryError: Error, LocalizedError {
    case serviceUnavailable
    case resolutionFailed
    case timedOut

    var errorDescription: String? {
        switch self {
        case .serviceUnavailable:
            "That desktop is no longer advertising on the local network."
        case .resolutionFailed:
            "Keira could not resolve that desktop’s local address."
        case .timedOut:
            "The desktop did not respond on the local network."
        }
    }
}

@MainActor
private final class BonjourServiceResolver: NSObject, @preconcurrency NetServiceDelegate {
    private let service: NetService
    private var continuation: CheckedContinuation<URL, any Error>?

    init(host: DiscoveredDesktopHost) {
        let type = host.serviceType.hasSuffix(".")
            ? host.serviceType
            : host.serviceType + "."
        let domain = host.domain.hasSuffix(".") ? host.domain : host.domain + "."
        service = NetService(domain: domain, type: type, name: host.serviceName)
        super.init()
        service.delegate = self
    }

    func resolve() async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                if Task.isCancelled {
                    finish(.failure(CancellationError()))
                    return
                }
                service.resolve(withTimeout: 8)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finish(.failure(CancellationError()))
            }
        }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard sender.port > 0,
              sender.port <= Int(UInt16.max) else {
            finish(.failure(DesktopHostDiscoveryError.resolutionFailed))
            return
        }
        do {
            let url = try BonjourResolvedAddressSelector.select(
                numericHosts: (sender.addresses ?? []).compactMap(Self.numericHost),
                fallbackHost: sender.hostName,
                port: sender.port
            )
            finish(.success(url))
        } catch {
            finish(.failure(DesktopHostDiscoveryError.resolutionFailed))
        }
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        let code = errorDict[NetService.errorCode]?.intValue
        finish(.failure(
            code == -72_007 // NSNetServicesTimeoutError
                ? DesktopHostDiscoveryError.timedOut
                : DesktopHostDiscoveryError.resolutionFailed
        ))
    }

    private func finish(_ result: Result<URL, any Error>) {
        let continuation = continuation
        self.continuation = nil
        guard let continuation else { return }
        service.stop()
        service.delegate = nil
        continuation.resume(with: result)
    }

    private static func numericHost(from data: Data) -> String? {
        data.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress,
                  bytes.count >= MemoryLayout<sockaddr>.size else { return nil }
            let address = baseAddress.assumingMemoryBound(to: sockaddr.self)
            guard address.pointee.sa_family == UInt8(AF_INET)
                    || address.pointee.sa_family == UInt8(AF_INET6) else { return nil }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(
                address,
                socklen_t(address.pointee.sa_len),
                &host,
                socklen_t(host.count),
                nil,
                0,
                NI_NUMERICHOST
            ) == 0 else { return nil }
            let bytes = host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            return String(decoding: bytes, as: UTF8.self)
        }
    }
}

enum BonjourResolvedAddressSelector {
    static func select(
        numericHosts: [String],
        fallbackHost: String?,
        port: Int
    ) throws -> URL {
        var candidates = numericHosts.sorted { addressRank($0) < addressRank($1) }
        if let fallbackHost { candidates.append(fallbackHost) }
        var seen = Set<String>()
        for host in candidates where seen.insert(host.lowercased()).inserted {
            var components = URLComponents()
            components.scheme = "http"
            components.host = host
            components.port = port
            guard let url = components.url,
                  let validated = try? CompanionClient.validate(baseURL: url) else { continue }
            return validated
        }
        throw DesktopHostDiscoveryError.resolutionFailed
    }

    private static func addressRank(_ host: String) -> Int {
        let unscoped = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
        let bytes = unscoped.split(separator: ".").compactMap { UInt8($0) }
        guard bytes.count == 4 else {
            return unscoped.contains(":") ? 3 : 8
        }
        if bytes[0] == 192 && bytes[1] == 168 { return 0 }
        if bytes[0] == 10 { return 0 }
        if bytes[0] == 172 && (16 ... 31).contains(bytes[1]) { return 0 }
        if bytes[0] == 169 && bytes[1] == 254 { return 1 }
        if bytes[0] == 100 && (64 ... 127).contains(bytes[1]) { return 2 }
        if bytes[0] == 127 { return 9 }
        return 7
    }
}
