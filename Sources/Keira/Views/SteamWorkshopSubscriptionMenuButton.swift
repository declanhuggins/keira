import AppKit
import SwiftUI

@MainActor
@Observable
final class SteamWorkshopSubscriptionMenuState {
  // A sign-in or mode change can switch Steam accounts. An in-flight completion must
  // only update the session that submitted the request.
  private static var session: (revision: Int, state: SteamWorkshopSubscriptionMenuState)?
  static var shared: SteamWorkshopSubscriptionMenuState {
    let revision = SteamWorkshopCredentials.shared.keyRevision
    if let session, session.revision == revision { return session.state }
    let state = SteamWorkshopSubscriptionMenuState()
    session = (revision, state)
    return state
  }

  private(set) var checked: [String: Bool] = [:]
  private(set) var overrides: [String: Bool] = [:]
  private(set) var changingItemIDs: Set<String> = []
  private(set) var errors: [String: String] = [:]

  func isSubscribed(to publishedFileID: String, default defaultValue: Bool) -> Bool {
    overrides[publishedFileID] ?? defaultValue
  }

  func check(_ id: String) async {
    guard self === Self.shared, !changingItemIDs.contains(id),
          let client = SteamWorkshopCredentials.shared.subscriptions else { return }
    let original = overrides[id]
    errors[id] = nil
    do {
      let subscribed = try await client.subscribedIDs([id]).contains(id)
      guard !Task.isCancelled, self === Self.shared, !changingItemIDs.contains(id),
            overrides[id] == original else { return }
      checked[id] = subscribed
      if case .steam = client.account { overrides[id] = nil }
    } catch {
      guard !Task.isCancelled, self === Self.shared, !changingItemIDs.contains(id),
            overrides[id] == original else { return }
      if case .apiKey = client.account {
        // API keys don't grant read access to the account's subscription list.
        checked[id] = false
      } else {
        checked[id] = nil
        errors[id] = error.localizedDescription
      }
    }
  }

  func unsubscribeTargets(_ ids: [String], subscribed: Set<String>? = nil) -> [String] {
    var seen = Set<String>()
    return ids.filter { id in
      seen.insert(id).inserted && WorkshopLinks(id) != nil && !changingItemIDs.contains(id)
        && isSubscribed(to: id, default: subscribed?.contains(id) ?? true)
    }
  }

  // Reserve the confirmed list before the first suspension. A sidebar click
  // or a second batch must never turn an unsubscribe into a subscribe.
  func unsubscribe(
    _ ids: [String], library: WallpaperStore,
    isCurrentSession: () -> Bool,
    send: (String) async throws -> Void
  ) async {
    let targets = unsubscribeTargets(ids)
    guard !targets.isEmpty, isCurrentSession() else { return }
    changingItemIDs.formUnion(targets)
    defer { changingItemIDs.subtract(targets) }
    var completed = 0
    var failure: String?
    var nextProgressUpdate = ContinuousClock.now
    for (index, id) in targets.enumerated() {
      guard isCurrentSession(), !Task.isCancelled else {
        failure = "The operation stopped. Check your Steam account before retrying."
        break
      }
      if let project = library.selectedProject, project.workshopID == id {
        library.retainWorkshopSelection(project)
      }
      errors[id] = nil
      // Each toast is also a VoiceOver announcement.
      if ContinuousClock.now >= nextProgressUpdate {
        library.presentNotice(UserNotice(message: "Unsubscribing from \(index + 1) of \(targets.count)…", style: .info))
        nextProgressUpdate = .now.advanced(by: .seconds(2))
      }
      do {
        library.workshopAcquisition.invalidate(itemID: id)
        try await send(id)
        guard isCurrentSession() else {
          library.releaseWorkshopSelection(id)
          failure = "The Steam account changed. Check your subscriptions before retrying."
          break
        }
        overrides[id] = false
        completed += 1
      } catch {
        library.releaseWorkshopSelection(id)
        errors[id] = error.localizedDescription
        failure = error.localizedDescription
        if error is SteamSubscriptions.SubscriptionError || error is WorkshopDownloadError { break }
        if let apiError = error as? SteamWorkshopAPIError,
           [.accessDenied, .invalidAPIKey, .rateLimited].contains(apiError) { break }
      }
    }
    if let failure {
      library.presentNotice(UserNotice(
        message: "Unsubscribed from \(completed) of \(targets.count). \(failure)", style: .warning))
    } else {
      let noun = completed == 1 ? "wallpaper" : "wallpapers"
      library.presentNotice(UserNotice(message: "Unsubscribed from \(completed) Workshop \(noun).", style: .success))
    }
  }

  // A SwiftUI menu disappears as soon as its button is chosen. Attach the
  // confirmation to the window so menu and inspector actions share one sheet.
  static func unsubscribeAlert(title: String) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = "Unsubscribe from “\(title)”?"
    alert.informativeText = "Steam may remove the downloaded files it manages. Keira keeps independent local copies."
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    let unsubscribe = alert.addButton(withTitle: "Unsubscribe")
    unsubscribe.hasDestructiveAction = true
    unsubscribe.keyEquivalent = ""
    return alert
  }

  func requestSubscription(_ subscribe: Bool, publishedFileID: String, library: WallpaperStore,
                           project: WallpaperProject? = nil, item: SteamWorkshopItem? = nil) {
    guard self === Self.shared, !changingItemIDs.contains(publishedFileID) else { return }
    if subscribe {
      setSubscription(true, publishedFileID: publishedFileID, library: library, project: project, item: item)
      return
    }
    guard let window = NSApp.keyWindow ?? NSApp.mainWindow, window.attachedSheet == nil else { return }
    let alert = Self.unsubscribeAlert(title: project?.title ?? item?.title ?? publishedFileID)
    alert.beginSheetModal(for: window) { response in
      guard response == .alertSecondButtonReturn else { return }
      self.setSubscription(false, publishedFileID: publishedFileID, library: library, project: project, item: item)
    }
  }

  private func setSubscription(_ shouldSubscribe: Bool, publishedFileID: String, library: WallpaperStore,
                               project: WallpaperProject?, item: SteamWorkshopItem?) {
    // A stale confirmation must never switch accounts or reverse the requested action.
    guard self === Self.shared, !changingItemIDs.contains(publishedFileID),
          overrides[publishedFileID] != shouldSubscribe else { return }
    guard let client = SteamWorkshopCredentials.shared.subscriptions else { return }

    let revision = SteamWorkshopCredentials.shared.keyRevision
    let request = shouldSubscribe ? item.map {
      library.workshopAcquisition.begin($0, instant: library.settings.appliesWallpaperOnSelection, subscribed: true)
    } : nil
    if !shouldSubscribe {
      library.workshopAcquisition.invalidate(itemID: publishedFileID)
      if let project { library.retainWorkshopSelection(project) }
    }
    changingItemIDs.insert(publishedFileID)
    errors[publishedFileID] = nil

    Task {
      defer { changingItemIDs.remove(publishedFileID) }
      do {
        guard self === Self.shared else { throw CancellationError() }
        try await client.set(shouldSubscribe, id: publishedFileID, item: item)
        guard revision == SteamWorkshopCredentials.shared.keyRevision else { throw CancellationError() }
        overrides[publishedFileID] = shouldSubscribe
        if let request {
          library.workshopAcquisition.subscribed(request, library: library, revision: revision)
        }
      } catch {
        if !shouldSubscribe { library.releaseWorkshopSelection(publishedFileID) }
        guard self === Self.shared else { return }
        errors[publishedFileID] = error.localizedDescription
      }
    }
  }
}

struct SteamWorkshopSubscriptionMenuButton: View {
  let library: WallpaperStore
  let project: WallpaperProject
  let publishedFileID: String
  let isLocallySubscribed: Bool
  private var state: SteamWorkshopSubscriptionMenuState { .shared }

  var body: some View {
    let session = state
    let known = session.overrides[publishedFileID] ?? session.checked[publishedFileID]
    let isChanging = session.changingItemIDs.contains(publishedFileID)
    if let subscribed = known ?? (SteamWorkshopCredentials.shared.hasAPIKey ? isLocallySubscribed : nil) {
      Button(isChanging ? "Updating Subscription…" : subscribed ? "Unsubscribe…" : "Subscribe",
             role: subscribed ? .destructive : nil) {
        session.requestSubscription(!subscribed, publishedFileID: publishedFileID, library: library, project: project)
      }
      .disabled(isChanging)
    } else {
      Button("Manage Subscription…") {
        Task {
          await session.check(publishedFileID)
          guard session === SteamWorkshopSubscriptionMenuState.shared else { return }
          guard let subscribed = session.checked[publishedFileID] else {
            if let error = session.errors[publishedFileID] {
              library.presentNotice(UserNotice(message: error, style: .warning))
            }
            return
          }
          if subscribed {
            session.requestSubscription(false, publishedFileID: publishedFileID, library: library, project: project)
          } else if let window = NSApp.keyWindow ?? NSApp.mainWindow, window.attachedSheet == nil {
            let alert = NSAlert()
            alert.messageText = "Subscribe to “\(project.title)”?"
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Subscribe")
            alert.beginSheetModal(for: window) { result in
              if result == .alertSecondButtonReturn {
                session.requestSubscription(true, publishedFileID: publishedFileID, library: library, project: project)
              }
            }
          }
        }
      }
      .disabled(isChanging)
    }

    if let error = state.errors[publishedFileID] {
      Button(error) {}
        .disabled(true)
    }
  }
}

struct WorkshopSubscriptionButton: View {
  let library: WallpaperStore
  let publishedFileID: String
  var project: WallpaperProject?
  var item: SteamWorkshopItem?
  var secondary = false
  private var state: SteamWorkshopSubscriptionMenuState { .shared }
  @State private var retry = 0
  @State private var showsLogin = false

  var body: some View {
    Group {
      if SteamWorkshopCredentials.shared.canManageSubscriptions {
        subscriptionButton
      } else {
        Button { showsLogin = true } label: {
          Text(SteamWorkshopCredentials.shared.needsSteamSignIn ? "Sign In to Steam…" : "Use Steam…")
            .lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
        }
        .keiraGlassButtonStyle()
        .controlSize(.large)
        .disabled(SteamWorkshopCredentials.shared.downloadBusy)
        .help("Use Steam to manage subscriptions and downloads")
      }
    }
    .sheet(isPresented: $showsLogin) {
      WorkshopDownloadSheet(forSubscriptions: true)
    }
  }

  private var subscriptionButton: some View {
    let status = state.overrides[publishedFileID] ?? state.checked[publishedFileID]
    let subscribed = status == true
    let busy = state.changingItemIDs.contains(publishedFileID)
    let checking = status == nil && state.errors[publishedFileID] == nil
    let title = if busy { "Updating…" }
      else if checking { "Checking…" }
      else if status == nil { "Retry" }
      else { subscribed ? "Unsubscribe…" : "Subscribe" }
    let session = state
    let button = Button {
      guard status != nil else { retry += 1; return }
      session.requestSubscription(!subscribed, publishedFileID: publishedFileID,
                                  library: library, project: project, item: item)
    } label: {
      Text(title).lineLimit(1).minimumScaleFactor(0.82).frame(maxWidth: .infinity)
    }
    .disabled(checking || busy)
    .help("Manage this Workshop subscription on Steam")
    return Group {
      if secondary || project != nil || subscribed {
        button.keiraGlassButtonStyle()
      } else {
        button.keiraProminentGlassButtonStyle()
      }
    }
    .controlSize(.large)
    .task(id: "\(publishedFileID)-\(SteamWorkshopCredentials.shared.keyRevision)-\(retry)") {
      do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      await session.check(publishedFileID)
    }
  }
}

struct WorkshopSubscriptionError: View {
  let publishedFileID: String
  var body: some View {
    if let error = SteamWorkshopSubscriptionMenuState.shared.errors[publishedFileID] {
      Label(error, systemImage: "exclamationmark.triangle")
        .font(.caption).foregroundStyle(.orange)
    }
  }
}
