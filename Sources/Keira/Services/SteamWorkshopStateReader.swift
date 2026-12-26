import Foundation

struct SteamWorkshopState: Equatable, Sendable {
    let isGloballyComplete: Bool
    let completedItemIDs: Set<String>
    let itemStates: [String: SteamWorkshopItemState]

    init(
        isGloballyComplete: Bool,
        completedItemIDs: Set<String>,
        itemStates: [String: SteamWorkshopItemState] = [:]
    ) {
        self.isGloballyComplete = isGloballyComplete
        self.completedItemIDs = completedItemIDs
        self.itemStates = itemStates
    }
}

/// Timestamp fields Steam persists locally for an installed Workshop item.
/// `timeupdated` is the Workshop payload update time, not a subscription date.
/// Steam commonly writes `timetouched` as zero, so it is retained only when it
/// contains a valid Unix timestamp.
struct SteamWorkshopItemState: Equatable, Sendable {
    let updatedAt: Date?
    let touchedAt: Date?
    let subscribedAt: Date?

    init(updatedAt: Date?, touchedAt: Date?, subscribedAt: Date? = nil) {
        self.updatedAt = updatedAt
        self.touchedAt = touchedAt
        self.subscribedAt = subscribedAt
    }

    func withSubscribedAt(_ date: Date) -> SteamWorkshopItemState {
        SteamWorkshopItemState(
            updatedAt: updatedAt,
            touchedAt: touchedAt,
            subscribedAt: date
        )
    }
}

/// Per-account subscription timestamps from Steam's `userdata/<account>/ugc`
/// ledger. Unlike `appworkshop_431960.acf`, this file records the date the
/// signed-in account actually subscribed to each Workshop item.
struct SteamWorkshopSubscriptionState: Equatable, Sendable {
    let subscribedItemIDs: Set<String>
    let subscribedAtByItemID: [String: Date]

    init(
        subscribedItemIDs: Set<String> = [],
        subscribedAtByItemID: [String: Date] = [:]
    ) {
        self.subscribedItemIDs = subscribedItemIDs
        self.subscribedAtByItemID = subscribedAtByItemID
    }
}

enum SteamWorkshopStateError: Error, LocalizedError {
    case unreadable(String)
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let reason): "Steam Workshop state could not be read: \(reason)"
        case .invalid(let reason): "Steam Workshop state is invalid: \(reason)"
        }
    }
}

/// Reads Steam's completion ledger without treating partially-created content folders as installed.
struct SteamWorkshopStateReader: Sendable {
    func read(manifestURL: URL) throws -> SteamWorkshopState {
        let source: String
        do {
            source = try String(contentsOf: manifestURL, encoding: .utf8)
        } catch {
            throw SteamWorkshopStateError.unreadable(error.localizedDescription)
        }

        let document: VDFValue
        do {
            document = try VDFParser().parse(source)
        } catch {
            throw SteamWorkshopStateError.invalid(error.localizedDescription)
        }
        guard let documentObject = document.objectValue,
              let appWorkshop = value(named: "AppWorkshop", in: documentObject)?.objectValue else {
            throw SteamWorkshopStateError.invalid("missing AppWorkshop object")
        }
        if let appID = value(named: "appid", in: appWorkshop)?.stringValue,
           appID != SteamLibraryLocator.wallpaperEngineAppID {
            throw SteamWorkshopStateError.invalid("unexpected app ID \(appID)")
        }

        let isComplete = value(named: "NeedsUpdate", in: appWorkshop)?.stringValue == "0"
            && value(named: "NeedsDownload", in: appWorkshop)?.stringValue == "0"

        guard let installed = value(named: "WorkshopItemsInstalled", in: appWorkshop)?.objectValue,
              let details = value(named: "WorkshopItemDetails", in: appWorkshop)?.objectValue else {
            return SteamWorkshopState(isGloballyComplete: isComplete, completedItemIDs: [])
        }

        var completedItemIDs = Set<String>()
        var itemStates: [String: SteamWorkshopItemState] = [:]
        for (itemID, installedValue) in installed where isDecimalIdentifier(itemID) {
            guard let installedFields = installedValue.objectValue,
                  let detailFields = value(named: itemID, in: details)?.objectValue,
                  let installedManifest = value(named: "manifest", in: installedFields)?.stringValue,
                  !installedManifest.isEmpty else { continue }
            itemStates[itemID] = SteamWorkshopItemState(
                updatedAt: unixDate(value(named: "timeupdated", in: installedFields)?.stringValue),
                touchedAt: unixDate(value(named: "timetouched", in: detailFields)?.stringValue),
                subscribedAt: nil
            )
            let latestManifest = value(named: "latest_manifest", in: detailFields)?.stringValue
                ?? value(named: "manifest", in: detailFields)?.stringValue
            if latestManifest == installedManifest {
                completedItemIDs.insert(itemID)
            }
        }

        return SteamWorkshopState(
            isGloballyComplete: isComplete,
            completedItemIDs: completedItemIDs,
            itemStates: itemStates
        )
    }

    private func value(named name: String, in object: [String: VDFValue]) -> VDFValue? {
        object.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    private func isDecimalIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy(\.isNumber)
    }

    private func unixDate(_ value: String?) -> Date? {
        guard let value, let seconds = TimeInterval(value), seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}

/// Reads Steam's account-specific `431960_subscriptions.vdf` file.
struct SteamWorkshopSubscriptionStateReader: Sendable {
    func read(subscriptionURL: URL) throws -> SteamWorkshopSubscriptionState {
        let source: String
        do {
            source = try String(contentsOf: subscriptionURL, encoding: .utf8)
        } catch {
            throw SteamWorkshopStateError.unreadable(error.localizedDescription)
        }

        let document: VDFValue
        do {
            document = try VDFParser().parse(source)
        } catch {
            throw SteamWorkshopStateError.invalid(error.localizedDescription)
        }
        guard let documentObject = document.objectValue,
              let subscriptions = value(named: "subscribedfiles", in: documentObject)?.objectValue else {
            throw SteamWorkshopStateError.invalid("missing subscribedfiles object")
        }
        if let appID = value(named: "appid", in: subscriptions)?.stringValue,
           appID != SteamLibraryLocator.wallpaperEngineAppID {
            throw SteamWorkshopStateError.invalid("unexpected app ID \(appID)")
        }

        var subscribedItemIDs: Set<String> = []
        var subscribedAtByItemID: [String: Date] = [:]
        for (index, entryValue) in subscriptions
        where !index.isEmpty && index.allSatisfy(\.isNumber) {
            guard let entry = entryValue.objectValue,
                  let itemID = value(named: "publishedfileid", in: entry)?.stringValue,
                  !itemID.isEmpty,
                  itemID.allSatisfy(\.isNumber) else {
                continue
            }
            subscribedItemIDs.insert(itemID)
            if let subscribedAt = unixDate(
                value(named: "time_subscribed", in: entry)?.stringValue
            ) {
                subscribedAtByItemID[itemID] = subscribedAt
            }
        }
        return SteamWorkshopSubscriptionState(
            subscribedItemIDs: subscribedItemIDs,
            subscribedAtByItemID: subscribedAtByItemID
        )
    }

    private func value(named name: String, in object: [String: VDFValue]) -> VDFValue? {
        object.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    private func unixDate(_ value: String?) -> Date? {
        guard let value, let seconds = TimeInterval(value), seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}

struct SteamWorkshopSubscriptionLookup: Sendable {
    private let locator: SteamLibraryLocator

    init(locator: SteamLibraryLocator = SteamLibraryLocator()) {
        self.locator = locator
    }

    func isSubscribed(to publishedFileID: String) -> Bool {
        subscribedItemIDs()?.contains(publishedFileID) ?? false
    }

    func subscribedItemIDs() -> Set<String>? {
        for subscriptionURL in locator.discoverWorkshopSubscriptionFileURLs() {
            guard let state = try? SteamWorkshopSubscriptionStateReader().read(
                subscriptionURL: subscriptionURL
            ) else { continue }
            // The locator orders the newest local account state first. Stop at
            // the first readable ledger so an older Steam account cannot make
            // the inspector show the wrong action for the current session.
            return state.subscribedItemIDs
        }
        return nil
    }
}
