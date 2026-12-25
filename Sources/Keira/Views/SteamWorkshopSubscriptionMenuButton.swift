import AppKit
import SwiftUI

@MainActor
@Observable
final class SteamWorkshopSubscriptionMenuState {
  // A key change can switch Steam accounts. An in-flight completion must
  // only update the session that submitted the request.
  private static var session: (revision: Int, state: SteamWorkshopSubscriptionMenuState)?
  static var shared: SteamWorkshopSubscriptionMenuState {
    let revision = SteamWorkshopCredentials.shared.keyRevision
    if let session, session.revision == revision { return session.state }
    let state = SteamWorkshopSubscriptionMenuState()
    session = (revision, state)
    return state
  }

  private(set) var overrides: [String: Bool] = [:]
  private(set) var changingItemIDs: Set<String> = []
  private(set) var errors: [String: String] = [:]

  func isSubscribed(to publishedFileID: String, default defaultValue: Bool) -> Bool {
    overrides[publishedFileID] ?? defaultValue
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
        overrides[id] = false
        completed += 1
      } catch {
        library.releaseWorkshopSelection(id)
        errors[id] = error.localizedDescription
        failure = error.localizedDescription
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
    alert.informativeText = "This changes the Steam account linked to your API key. Steam may remove the downloaded files."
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
    guard let apiKey = SteamWorkshopCredentials.shared.apiKey else {
      errors[publishedFileID] = "Add a Steam Web API key in Settings → Steam Workshop first."
      return
    }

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
        let client = SteamWorkshopAPIClient()
        if let item {
          try await client.setSubscription(to: shouldSubscribe, for: item, apiKey: apiKey)
        } else {
          try await client.setSubscription(to: shouldSubscribe, forPublishedFileID: publishedFileID, apiKey: apiKey)
        }
        guard revision == SteamWorkshopCredentials.shared.keyRevision else { return }
        overrides[publishedFileID] = shouldSubscribe
        if let request {
          library.workshopAcquisition.subscribed(request, library: library, revision: revision)
        }
      } catch {
        if !shouldSubscribe { library.releaseWorkshopSelection(publishedFileID) }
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
    let isSubscribed = state.isSubscribed(
      to: publishedFileID,
      default: isLocallySubscribed
    )
    let isChanging = state.changingItemIDs.contains(publishedFileID)

    let session = state
    Button(isChanging ? "Updating Subscription…" : isSubscribed ? "Unsubscribe…" : "Subscribe",
           role: isSubscribed ? .destructive : nil) {
      session.requestSubscription(!isSubscribed, publishedFileID: publishedFileID, library: library, project: project)
    }
    .disabled(isChanging || SteamWorkshopCredentials.shared.apiKey == nil)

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
  @State private var localStatus: Bool?
  @State private var showsLogin = false

  var body: some View {
    Group {
      if SteamWorkshopCredentials.shared.hasAPIKey {
        subscriptionButton
      } else if SteamWorkshopCredentials.shared.usesCommunity, let links = WorkshopLinks(publishedFileID) {
        SteamCommunitySubscription(links: links, library: library, item: item, project: project)
          .id(publishedFileID)
      } else {
        Button { showsLogin = true } label: {
          Text("Sign In to Steam…")
            .lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
        }
        .keiraGlassButtonStyle()
        .controlSize(.large)
        .help("Sign in to manage this subscription here")
      }
    }
    .sheet(isPresented: $showsLogin) {
      SteamCommunitySheet(signInTitle: item?.title ?? project?.title)
    }
  }

  private var subscriptionButton: some View {
    let subscribed = state.isSubscribed(to: publishedFileID, default: localStatus ?? false)
    let busy = state.changingItemIDs.contains(publishedFileID)
    let checking = localStatus == nil && state.overrides[publishedFileID] == nil
    let title = busy ? "Updating…" : checking ? "Checking…" : subscribed ? "Unsubscribe…" : "Subscribe"
    let session = state
    let button = Button {
      session.requestSubscription(!subscribed, publishedFileID: publishedFileID,
                                  library: library, project: project, item: item)
    } label: {
      Text(title).lineLimit(1).minimumScaleFactor(0.82).frame(maxWidth: .infinity)
    }
    .disabled(checking || busy)
    .help("\(title) with the Steam account linked to your API key")
    return Group {
      if secondary || project != nil || subscribed {
        button.keiraGlassButtonStyle()
      } else {
        button.keiraProminentGlassButtonStyle()
      }
    }
    .controlSize(.large)
    .task(id: SteamWorkshopCredentials.shared.keyRevision) {
      localStatus = nil
      guard SteamWorkshopCredentials.shared.hasAPIKey else { return }
      let id = publishedFileID
      try? await Task.sleep(for: .milliseconds(120))
      guard !Task.isCancelled else { return }
      let status = await Task.detached(priority: .utility) {
        SteamWorkshopSubscriptionLookup().isSubscribed(to: id)
      }.value
      if !Task.isCancelled { localStatus = status }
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
