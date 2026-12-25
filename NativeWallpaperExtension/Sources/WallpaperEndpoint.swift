// SPDX-License-Identifier: MIT
import ExtensionFoundation
import Foundation
import Security

#if !KEIRA_PROVIDER_TESTS
@main
struct KeiraWallpaperExtension: AppExtension {
    var configuration: some AppExtensionConfiguration { AgentConnection() }
}
#endif

struct AgentConnection: AppExtensionConfiguration {
    // ExtensionFoundation may supply a service-backed NSXPCConnection without
    // a libxpc peer handle. Setting a requirement on that handle crashes before
    // the first request. Authenticate the token on the accepted connection
    // before publishing any objects. A PID alone can be reused.
    private nonisolated static func authenticate(_ peer: NSXPCConnection) -> OSStatus {
        guard peer.responds(to: #selector(getter: NSXPCConnection.auditToken)) else {
            return errSecUnimplemented
        }
        let token = withUnsafeBytes(of: peer.auditToken) { Data($0) }
        let attributes = [kSecGuestAttributeAudit as String: token] as CFDictionary
        var client: SecCode?
        let lookup = SecCodeCopyGuestWithAttributes(nil, attributes, [], &client)
        guard lookup == errSecSuccess else { return lookup }
        var rule: SecRequirement?
        let status = SecRequirementCreateWithString("anchor apple" as CFString, [], &rule)
        guard status == errSecSuccess else { return status }
        guard let client, let rule else { return errSecParam }
        return SecCodeCheckValidity(client, [], rule)
    }

    func accept(connection: NSXPCConnection) -> Bool {
        let authentication = Self.authenticate(connection)
        guard authentication == errSecSuccess else {
            extensionLog("Rejected wallpaper connection (\(authentication))")
            return false
        }
        guard let service = WallpaperKit.interface(), let callbacks = WallpaperKit.interface(proxy: true) else {
            extensionLog("WallpaperExtensionKit protocols unavailable")
            return false
        }
        connection.exportedInterface = service
        connection.remoteObjectInterface = callbacks
        let endpoint = WallpaperEndpoint(connection: connection)
        connection.exportedObject = endpoint
        DispatchQueue.main.async { WallpaperProvider.shared.connect(endpoint) }
        connection.resume()
        return true
    }
}

// Selectors belong to the runtime protocol, including the NSNumber download
// reply on macOS 27. The OS supplies the secure classes for each argument.
@objc private protocol SettingsUpdates {
    @objc(updateSettingsViewModels:reply:) func sendCatalog(_ catalog: AnyObject, reply: @escaping (NSError?) -> Void)
    @objc(invalidateSnapshotsWithReply:) func resetSnapshots(_ reply: @escaping (NSError?) -> Void)
}

final class WallpaperEndpoint: NSObject, @unchecked Sendable {
    typealias Done = @Sendable (NSError?) -> Void
    typealias Result = @Sendable (AnyObject?, NSError?) -> Void
    private weak var connection: NSXPCConnection?

    private let provider: @MainActor @Sendable () -> WallpaperProvider

    init(connection: NSXPCConnection, provider: @escaping @MainActor @Sendable () -> WallpaperProvider = { .shared }) {
        self.connection = connection
        self.provider = provider
    }

    @MainActor func refresh(_ catalog: AnyObject?) {
        guard let connection else { return }
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            extensionLog("WallpaperAgent refresh failed (\((error as NSError).code))")
        } as AnyObject
        if let catalog { proxy.sendCatalog?(catalog) { _ in } }
        proxy.resetSnapshots? { _ in }
    }

    @objc(acquireWithId:request:reply:)
    func acquire(_ identifier: AnyObject, _ input: AnyObject, _ reply: @escaping Result) {
        guard let key = WallpaperKit.identifier(identifier) else { reply(nil, Self.invalid); return }
        let event = PresentationEvent(input)
        DispatchQueue.main.async { self.provider().acquire(key, event: event, reply: reply) }
    }

    @objc(updateWithId:request:reply:)
    func update(_ identifier: AnyObject, _ input: AnyObject, _ reply: @escaping Done) {
        guard let key = WallpaperKit.identifier(identifier) else { reply(Self.invalid); return }
        let event = PresentationEvent(input)
        DispatchQueue.main.async {
            self.provider().update(key, event: event)
            reply(nil)
        }
    }

    @objc(invalidateWithId:reply:)
    func invalidate(_ identifier: AnyObject, _ reply: @escaping Done) {
        guard let key = WallpaperKit.identifier(identifier) else { reply(Self.invalid); return }
        DispatchQueue.main.async {
            self.provider().invalidate(key)
            reply(nil)
        }
    }

    @objc(snapshotWithId:reply:)
    func snapshot(_ identifier: AnyObject, _ reply: @escaping Result) {
        guard let key = WallpaperKit.identifier(identifier) else { reply(nil, Self.invalid); return }
        Task { @MainActor in reply(await self.provider().surfaces[key]?.snapshot(), nil) }
    }

    @objc(provideSettingsViewModelsWithContentTypes:reply:)
    func settings(_ types: AnyObject?, _ reply: @escaping Result) {
        DispatchQueue.main.async {
            let catalog = self.provider().catalog()
            reply(catalog, catalog == nil ? Self.invalid : nil)
            extensionLog(catalog == nil ? "Wallpaper Settings catalog encoding failed" : "Returned Wallpaper Settings catalog")
        }
    }

    @objc(restoreSelectedChoicesFor:reply:)
    func restore(_ choices: AnyObject?, _ reply: @escaping Done) { select(choices, reply) }

    @objc(selectedChoicesDidChangeFor:reply:)
    func select(_ choice: AnyObject?, _ reply: @escaping Done) {
        let request = WallpaperChoiceRequest(choice)
        DispatchQueue.main.async {
            self.provider().reload(updateCatalog: false, fallback: request.entryID)
            reply(nil)
        }
    }

    @objc(handleNotificationWithNamed:reply:)
    func refreshSelection(_ name: AnyObject?, _ reply: @escaping Done) {
        DispatchQueue.main.async {
            self.provider().preferencesChanged()
            self.provider().reload(updateCatalog: false)
            reply(nil)
        }
    }

    // Settings cannot mutate the host's one local choice. It has no download
    // jobs, shuffle targets, external menus or settings migrations.
    private static var invalid: NSError { CocoaError(.coderInvalidValue) as NSError }
    private static var unsupported: NSError { CocoaError(.featureUnsupported) as NSError }

    @objc(isChoiceDownloadedWith:reply:)
    func local(_ choice: AnyObject?, _ reply: (NSNumber, NSError?) -> Void) {
        reply(NSNumber(value: PublicationStore.current.selected() != nil), nil)
    }

    @objc(downloadWithChoiceID:reply:)
    func download(_ choice: AnyObject?, _ reply: Done) -> Progress? { reply(nil); return nil }

    @objc(removeDownloadFor:reply:)
    func preserve(_ choice: AnyObject?, _ reply: Done) { reply(nil) }

    @objc(resumeDownloadFor:reply:)
    func resume(_ choice: AnyObject?, _ reply: Done) { reply(nil) }

    @objc(pauseDownloadFor:reply:)
    func pause(_ choice: AnyObject?, _ reply: Done) { reply(nil) }

    @objc(cancelDownloadFor:reply:)
    func cancel(_ choice: AnyObject?, _ reply: Done) { reply(nil) }

    @objc(canSkipShuffledContentWithId:reply:)
    func canShuffle(_ id: AnyObject?, _ reply: (Bool, NSError?) -> Void) { reply(false, nil) }

    @objc(skipShuffledContentWithId:reply:)
    func shuffle(_ id: AnyObject?, _ reply: Done) { reply(Self.unsupported) }

    @objc(invokeContextMenuActionWithMenuItemID:groupItemID:reply:)
    func menu(_ menu: AnyObject?, _ group: AnyObject?, _ reply: Done) { reply(Self.unsupported) }

    @objc(addChoiceRequestWithChoiceRequest:onBehalfOfProcess:reply:)
    func insert(_ choice: AnyObject?, _ client: AnyObject?, _ reply: Result) { reply(nil, Self.unsupported) }

    @objc(removeChoiceRequestWithChoiceRequest:reply:)
    func remove(_ choice: AnyObject?, _ reply: Done) { reply(nil) }

    @objc(migrateSelectedChoiceFor:reply:)
    func migrateChoice(_ choice: AnyObject?, _ reply: Result) { reply(nil, nil) }

    @objc(migrateFrom:to:reply:)
    func migrate(_ earlier: AnyObject?, _ later: AnyObject?, _ reply: Done) { reply(nil) }

    @objc(handleDebugRequestFor:reply:)
    func debug(_ request: AnyObject?, _ reply: Result) { reply(nil, Self.unsupported) }
}
