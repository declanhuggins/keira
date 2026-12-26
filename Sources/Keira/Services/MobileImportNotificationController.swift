@preconcurrency import UserNotifications
import Foundation
import OSLog

enum MobileNotificationAuthorization: Equatable, Sendable {
    case notDetermined
    case enabled
    case disabled
}

@MainActor
protocol MobileImportNotifying: AnyObject {
    func authorization() async -> MobileNotificationAuthorization
    func requestAuthorization() async -> MobileNotificationAuthorization
    func sendTestNotification()
    func requestReceived(itemID: String)
    func rendering(itemID: String)
    func waitingForSteam(itemID: String)
    func renditionReady(itemID: String)
    func transfer(itemID: String, completed: Int64, total: Int64)
    func failed(itemID: String, message: String)
}

struct MobileTransferNotificationTracker: Sendable {
    private var lastProgressBucket: [String: Int] = [:]
    private var completedTransfers: Set<String> = []

    mutating func reset(itemID: String) {
        lastProgressBucket.removeValue(forKey: itemID)
        completedTransfers.remove(itemID)
    }

    mutating func shouldPublish(itemID: String, percent: Int) -> Bool {
        let boundedPercent = min(100, max(0, percent))
        let bucket = min(4, boundedPercent / 25)
        if boundedPercent >= 100 {
            guard completedTransfers.insert(itemID).inserted else { return false }
        } else {
            guard !completedTransfers.contains(itemID), lastProgressBucket[itemID] != bucket else {
                return false
            }
        }
        lastProgressBucket[itemID] = bucket
        return true
    }
}

/// Reports iPhone rendition work through Notification Center without
/// activating Keira or placing transient UI over the desktop library.
@MainActor
final class MobileImportNotificationController: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MobileImportNotificationController()

    // current() raises an Objective-C exception if Launch Services has no
    // bundle identity. Optional notification delivery must never block startup.
    private lazy var center: UNUserNotificationCenter? = {
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.bundleIdentifier?.isEmpty == false else { return nil }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        return center
    }()
    private let logger = Logger(
        subsystem: "com.keiraengine.keira",
        category: "MobileNotifications"
    )
    private var authorizationRequested = false
    private var transferTracker = MobileTransferNotificationTracker()

    override private init() {
        super.init()
    }

    func requestReceived(itemID: String) {
        transferTracker.reset(itemID: itemID)
        publish(
            itemID: itemID,
            title: "Wallpaper requested from iPhone",
            body: "Keira received Workshop \(itemID) and is checking the local library.",
            sound: false
        )
    }

    func rendering(itemID: String) {
        publish(
            itemID: itemID,
            title: "Rendering wallpaper for iPhone",
            body: "Keira is creating a phone-sized rendition of Workshop \(itemID).",
            sound: false
        )
    }

    func waitingForSteam(itemID: String) {
        publish(
            itemID: itemID,
            title: "Waiting for Steam",
            body: "Keira will render \(itemID) when Steam finishes downloading it.",
            sound: false
        )
    }

    func renditionReady(itemID: String) {
        transferTracker.reset(itemID: itemID)
        publish(
            itemID: itemID,
            title: "Wallpaper ready to send",
            body: "The full-quality iPhone rendition is ready.",
            sound: false
        )
    }

    func transfer(itemID: String, completed: Int64, total: Int64) {
        guard total > 0 else { return }
        let percent = min(100, max(0, Int((Double(completed) / Double(total) * 100).rounded())))
        guard transferTracker.shouldPublish(itemID: itemID, percent: percent) else { return }
        publish(
            itemID: itemID,
            title: percent >= 100 ? "Wallpaper sent to iPhone" : "Sending wallpaper to iPhone",
            body: percent >= 100
                ? "The verified rendition finished transferring."
                : "Transfer is \(percent)% complete.",
            sound: percent >= 100
        )
    }

    func failed(itemID: String, message: String) {
        publish(
            itemID: itemID,
            title: "iPhone wallpaper import failed",
            body: message,
            sound: true
        )
    }

    func authorization() async -> MobileNotificationAuthorization {
        guard let center else { return .disabled }
        let settings = await center.notificationSettings()
        return Self.authorization(from: settings.authorizationStatus)
    }

    func requestAuthorization() async -> MobileNotificationAuthorization {
        let current = await authorization()
        guard current == .notDetermined, let center else { return current }
        authorizationRequested = true
        let allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) == true
        logger.info("Mobile notification authorization result: \(allowed, privacy: .public)")
        return allowed ? .enabled : .disabled
    }

    func sendTestNotification() {
        publish(
            itemID: "test-\(UUID().uuidString.lowercased())",
            title: "Keira mobile notifications are working",
            body: "Requests, rendering, transfer milestones, completion, and failures will appear here.",
            sound: true
        )
    }

    private func publish(itemID: String, title: String, body: String, sound: Bool) {
        Task { [weak self] in
            guard let self, let center = self.center, await self.ensureAuthorization(center) else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.threadIdentifier = "keira.mobile-imports"
            if sound { content.sound = .default }
            let request = UNNotificationRequest(
                identifier: "keira.mobile-import.\(itemID)",
                content: content,
                trigger: nil
            )
            center.removeDeliveredNotifications(
                withIdentifiers: ["keira.mobile-import.\(itemID)"]
            )
            do {
                try await center.add(request)
            } catch {
                logger.error("Could not publish mobile notification: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func ensureAuthorization(_ center: UNUserNotificationCenter) async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            return true
        case .notDetermined:
            guard !authorizationRequested else { return false }
            return await requestAuthorization() == .enabled
        case .denied, .ephemeral:
            return false
        @unknown default:
            return false
        }
    }

    private static func authorization(
        from status: UNAuthorizationStatus
    ) -> MobileNotificationAuthorization {
        switch status {
        case .notDetermined: .notDetermined
        case .authorized, .provisional, .ephemeral: .enabled
        case .denied: .disabled
        @unknown default: .disabled
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}

extension MobileImportNotificationController: MobileImportNotifying {}
