#if DEBUG
import AppKit
import Darwin
import Foundation
import Observation

@MainActor
@Observable
final class CompanionHostController {
    private(set) var state: NativeCompanionServiceState = .stopped
    private(set) var baseURL: URL?
    private(set) var alternativeBaseURLs: [URL] = []
    private(set) var pairingURL: URL?
    private(set) var pairingToken = ""
    private(set) var isEnabled: Bool
    private(set) var notificationAuthorization: MobileNotificationAuthorization = .notDetermined

    let displayName: String

    @ObservationIgnored private let projectProvider: NativeCompanionCatalog.ProjectProvider
    @ObservationIgnored private let mobileRenditionProvider:
        NativeCompanionCatalog.MobileRenditionProvider?
    @ObservationIgnored private let mobilePreviewProvider:
        NativeCompanionCatalog.MobilePreviewProvider?
    @ObservationIgnored private let projectRefresher: @MainActor @Sendable () -> Void
    @ObservationIgnored private let requestStore: CompanionHostRequestStore
    @ObservationIgnored private var service: NativeCompanionService?
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?
    @ObservationIgnored private var serviceGeneration = UUID()
    @ObservationIgnored private var blockedRefreshIDs: Set<String> = []
    @ObservationIgnored private var lastProjectRefreshRequest = Date.distantPast
    @ObservationIgnored private let importNotifications: any MobileImportNotifying

    init(
        isEnabled: Bool,
        displayName: String = Host.current().localizedName ?? "Keira on Mac",
        requestStore: CompanionHostRequestStore = CompanionHostRequestStore(),
        importNotifications: any MobileImportNotifying = MobileImportNotificationController.shared,
        projectRefresher: @escaping @MainActor @Sendable () -> Void = {},
        projectProvider: @escaping NativeCompanionCatalog.ProjectProvider,
        mobileRenditionProvider: NativeCompanionCatalog.MobileRenditionProvider? = nil,
        mobilePreviewProvider: NativeCompanionCatalog.MobilePreviewProvider? = nil
    ) {
        self.isEnabled = isEnabled
        self.displayName = CompanionPairingContract.boundedDisplayName(displayName)
            ?? "Keira on Mac"
        self.requestStore = requestStore
        self.importNotifications = importNotifications
        self.projectRefresher = projectRefresher
        self.projectProvider = projectProvider
        self.mobileRenditionProvider = mobileRenditionProvider
        self.mobilePreviewProvider = mobilePreviewProvider
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        refreshNotificationAuthorization()
        if isEnabled { start() }
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if enabled { start() } else { stop() }
    }

    func retry() {
        guard isEnabled else { return }
        stop()
        start()
    }

    func rotatePairingToken() throws {
        let token = try CompanionHostTokenStore().rotateToken()
        pairingToken = token
        guard isEnabled else {
            updatePairingURLs(port: nil)
            return
        }
        stop()
        try start(using: token)
    }

    func refreshNotificationAuthorization() {
        Task { [weak self, importNotifications] in
            let value = await importNotifications.authorization()
            self?.notificationAuthorization = value
        }
    }

    func enableNotifications() async {
        notificationAuthorization = await importNotifications.requestAuthorization()
    }

    func sendTestNotification() {
        importNotifications.sendTestNotification()
    }

    func start() {
        guard isEnabled, service == nil else { return }
        do {
            try start(using: CompanionHostTokenStore().loadOrCreateToken())
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func stop() {
        serviceGeneration = UUID()
        service?.stop()
        service = nil
        state = .stopped
        baseURL = nil
        alternativeBaseURLs = []
        pairingURL = nil
    }

    private func start(using token: String) throws {
        pairingToken = try CompanionTokenStore.validatedToken(token)
        state = .starting
        serviceGeneration = UUID()
        let generation = serviceGeneration
        let service = NativeCompanionService(
            token: pairingToken,
            displayName: displayName,
            projectProvider: projectProvider,
            mobileRenditionProvider: mobileRenditionProvider,
            mobilePreviewProvider: mobilePreviewProvider,
            requestStore: requestStore,
            requestEventHandler: { [weak self] event in
                self?.handleRequestEvent(event)
            }
        ) { [weak self] state in
            guard let self, self.serviceGeneration == generation else { return }
            self.state = state
            if case .ready(let port) = state {
                self.updatePairingURLs(port: port)
            } else if case .failed = state {
                self.baseURL = nil
                self.alternativeBaseURLs = []
                self.pairingURL = nil
            }
        }
        self.service = service
        service.start()
    }

    private func handleRequestEvent(_ event: CompanionHostRequestEvent) {
        switch event {
        case .queued(let itemID):
            blockedRefreshIDs.remove(itemID)
            importNotifications.requestReceived(itemID: itemID)
        case .renderingStarted(let itemID):
            blockedRefreshIDs.remove(itemID)
            importNotifications.rendering(itemID: itemID)
        case .renditionPrepared(let itemID):
            blockedRefreshIDs.remove(itemID)
            importNotifications.renditionReady(itemID: itemID)
        case .preparationFailed(let itemID, let message):
            blockedRefreshIDs.insert(itemID)
            importNotifications.failed(itemID: itemID, message: message)
        case .automationCompleted(let itemID, .noAPIKey):
            blockedRefreshIDs.insert(itemID)
            importNotifications.waitingForSteam(itemID: itemID)
        case .automationCompleted(let itemID, .submittedToSteam):
            blockedRefreshIDs.remove(itemID)
            importNotifications.waitingForSteam(itemID: itemID)
        case .automationCompleted(let itemID, .rejected):
            blockedRefreshIDs.insert(itemID)
            importNotifications.failed(itemID: itemID, message: "Steam could not subscribe automatically.")
        case .availabilityChanged(let itemID, let available):
            if available {
                blockedRefreshIDs.remove(itemID)
            } else if !blockedRefreshIDs.contains(itemID) {
                let now = Date()
                if now.timeIntervalSince(lastProjectRefreshRequest) >= 4 {
                    lastProjectRefreshRequest = now
                    projectRefresher()
                }
            }
        case .transferProgress(let itemID, let completed, let total):
            blockedRefreshIDs.remove(itemID)
            importNotifications.transfer(itemID: itemID, completed: completed, total: total)
        }
    }

    private func updatePairingURLs(port: UInt16?) {
        guard let port else {
            baseURL = nil
            alternativeBaseURLs = []
            pairingURL = nil
            return
        }
        let privateAddresses = Self.privateIPv4Addresses()
        var candidates = privateAddresses.compactMap {
            URL(string: "http://\($0):\(port)")
        }
        // QR pairing should not make iOS resolve a multicast hostname a
        // second time after the Mac already knows its concrete LAN address.
        // Keep the friendly .local name as a manual fallback.
        if let localHost = Self.localMulticastHostName(),
           let url = URL(string: "http://\(localHost):\(port)") {
            candidates.append(url)
        }
        var seen = Set<String>()
        candidates = candidates.filter { seen.insert($0.absoluteString).inserted }
        baseURL = candidates.first
        alternativeBaseURLs = Array(candidates.dropFirst())
        pairingURL = baseURL.flatMap {
            try? CompanionPairingContract.pairingURL(
                baseURL: $0,
                token: pairingToken,
                displayName: displayName
            )
        }
    }

    private static func localMulticastHostName() -> String? {
        let raw = ProcessInfo.processInfo.hostName
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !raw.isEmpty else { return nil }
        if raw == "localhost" || raw.hasSuffix(".local") { return raw }
        // A routed enterprise hostname is not safe to advertise over plain
        // HTTP. The private address candidates below remain available.
        return nil
    }

    private static func privateIPv4Addresses() -> [String] {
        var firstAddress: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&firstAddress) == 0, let firstAddress else { return [] }
        defer { freeifaddrs(firstAddress) }

        var addresses: [String] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddress
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            guard let address = current.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET),
                  current.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  current.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else {
                continue
            }
            var storage = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(address.pointee.sa_len)
            guard getnameinfo(
                address,
                length,
                &storage,
                socklen_t(storage.count),
                nil,
                0,
                NI_NUMERICHOST
            ) == 0 else { continue }
            let value = String(
                decoding: storage.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
                as: UTF8.self
            )
            guard isPrivateIPv4(value) else { continue }
            addresses.append(value)
        }
        return Array(Set(addresses)).sorted { lhs, rhs in
            let leftRank = addressRank(lhs)
            let rightRank = addressRank(rhs)
            return leftRank == rightRank ? lhs < rhs : leftRank < rightRank
        }
    }

    private static func isPrivateIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 10
            || (parts[0] == 172 && (16 ... 31).contains(parts[1]))
            || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 169 && parts[1] == 254)
            || (parts[0] == 100 && (64 ... 127).contains(parts[1]))
    }

    private static func addressRank(_ value: String) -> Int {
        let parts = value.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4 else { return 9 }
        if parts[0] == 192 && parts[1] == 168 { return 0 }
        if parts[0] == 10 { return 1 }
        if parts[0] == 172 { return 2 }
        if parts[0] == 100 { return 3 } // Tailscale / CGNAT
        return 4
    }
}
#endif
