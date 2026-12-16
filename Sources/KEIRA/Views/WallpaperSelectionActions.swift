import AppKit
import SwiftUI

struct PlaylistCreationRequest: Identifiable {
  let id = UUID()
  let projectIDs: [String]
}

// Present sheets and confirmations on a stable parent, even after a menu closes.
@MainActor @Observable
final class WallpaperActionDialogs {
  struct UnsubscribeRequest {
    let session: SteamWorkshopSubscriptionMenuState
    let ids: [String]
    let selectionCount: Int

    var title: String {
      ids.count == 1 ? "Unsubscribe from 1 Wallpaper?" : "Unsubscribe from \(ids.count) Wallpapers?"
    }
  }

  var unsubscribeRequest: UnsubscribeRequest?
  var checkingSubscriptions = false
  var playlistCreationRequest: PlaylistCreationRequest?

  func prepareUnsubscribe(
    store: WallpaperStore, candidates: [String], selectionCount: Int, session: SteamWorkshopSubscriptionMenuState
  ) {
    guard !checkingSubscriptions else { return }
    checkingSubscriptions = true
    Task {
      defer { checkingSubscriptions = false }
      let ledger = await Task.detached(priority: .userInitiated) {
        SteamWorkshopSubscriptionLookup().subscribedItemIDs()
      }.value
      guard session === SteamWorkshopSubscriptionMenuState.shared else { return }
      let ids = session.unsubscribeTargets(candidates, subscribed: ledger ?? [])
      guard !ids.isEmpty else {
        let message = ledger == nil
          ? "Couldn’t read Steam subscriptions. Open Steam and try again."
          : "No selected wallpapers are currently subscribed."
        store.presentNotice(UserNotice(message: message, style: .warning))
        return
      }
      unsubscribeRequest = UnsubscribeRequest(session: session, ids: ids, selectionCount: selectionCount)
    }
  }

  func unsubscribe(_ request: UnsubscribeRequest, store: WallpaperStore) {
    guard request.session === SteamWorkshopSubscriptionMenuState.shared,
          let key = SteamWorkshopCredentials.shared.apiKey else {
      store.presentNotice(UserNotice(message: "Steam account changed. Select the wallpapers again.", style: .warning))
      return
    }
    Task {
      let client = SteamWorkshopAPIClient()
      await request.session.unsubscribe(request.ids, library: store, isCurrentSession: {
        request.session === SteamWorkshopSubscriptionMenuState.shared
      }) { id in
        try await client.setSubscription(to: false, forPublishedFileID: id, apiKey: key)
      }
    }
  }
}

struct WallpaperActionPresenter: ViewModifier {
  let store: WallpaperStore
  @Bindable var dialogs: WallpaperActionDialogs

  func body(content: Content) -> some View {
    content
      .sheet(item: $dialogs.playlistCreationRequest) { request in
        QuickPlaylistCreationView(store: store, projectIDs: request.projectIDs)
      }
      .alert(dialogs.unsubscribeRequest?.title ?? "Unsubscribe?", isPresented: Binding(
        get: { dialogs.unsubscribeRequest != nil },
        set: { if !$0 { dialogs.unsubscribeRequest = nil } }
      ), presenting: dialogs.unsubscribeRequest) { request in
        Button("Unsubscribe", role: .destructive) { dialogs.unsubscribe(request, store: store) }
        Button("Cancel", role: .cancel) {}
      } message: { request in
        let skipped = request.selectionCount - request.ids.count
        let extra = skipped > 0 ? " Only \(request.ids.count) of the \(request.selectionCount) selected wallpapers will be affected." : ""
        Text("This changes the Steam account linked to your API key. Steam may remove the downloaded files.\(extra)")
      }
  }
}

struct WallpaperSelectionActions: View {
  let store: WallpaperStore
  let projectIDs: [String]
  let dialogs: WallpaperActionDialogs

  var body: some View {
    let projects = projectIDs.compactMap(store.project(withID:))
    let favorites = projectIDs.filter(store.favoriteProjectIDs.contains)
    let hidden = projectIDs.filter(store.hiddenProjectIDs.contains)
    let workshop = projects.compactMap { project -> String? in
      guard store.metadata(for: project).source == .workshop,
            let id = project.workshopID, WorkshopLinks(id) != nil else { return nil }
      return id
    }
    let session = SteamWorkshopSubscriptionMenuState.shared
    let candidates = session.unsubscribeTargets(workshop)

    if favorites.count < projectIDs.count {
      Button("Add to Favorites", systemImage: "heart") {
        store.setFavorite(true, for: projectIDs)
      }
    }
    if !favorites.isEmpty {
      Button("Remove from Favorites", systemImage: "heart.slash") {
        store.setFavorite(false, for: favorites)
      }
    }
    if hidden.count < projectIDs.count {
      Button("Hide from Library", systemImage: "eye.slash") {
        store.setHidden(true, for: projectIDs.filter { !store.hiddenProjectIDs.contains($0) })
      }
    }
    if !hidden.isEmpty {
      Button("Unhide Wallpapers", systemImage: "eye") {
        store.setHidden(false, for: hidden)
      }
    }
    Divider()
    AddWallpapersToPlaylistMenu(store: store, projectIDs: projectIDs, showsCount: false) {
      dialogs.playlistCreationRequest = PlaylistCreationRequest(projectIDs: projectIDs)
    }
    if let id = store.selectedLibraryPlaylistID {
      Button("Remove from Collection", systemImage: "minus.circle") {
        store.removeProjectIDs(projectIDs, from: id)
      }
      .disabled(!store.playlistsAreEditable)
    }
    Divider()
    Button("Show in Finder", systemImage: "folder") {
      NSWorkspace.shared.activateFileViewerSelecting(projects.map(\.directoryURL))
    }
    Menu("Copy", systemImage: "doc.on.doc") {
      Button("Titles") { copyMenuText(projects.map(\.title).joined(separator: "\n")) }
      Button("Wallpaper Identifiers") { copyMenuText(LibrarySelectionCopyFormatter.identifiers(for: projectIDs)) }
      Button("File Paths") {
        copyMenuText(LibrarySelectionCopyFormatter.filePaths(for: projectIDs, projects: projects))
      }
      if !workshop.isEmpty {
        Divider()
        Button("Workshop Links (\(workshop.count))") {
          copyMenuText(workshop.compactMap { WorkshopLinks($0)?.page.absoluteString }.joined(separator: "\n"))
        }
        Button("Workshop IDs (\(workshop.count))") { copyMenuText(workshop.joined(separator: "\n")) }
      }
    }
    if !candidates.isEmpty && SteamWorkshopCredentials.shared.hasAPIKey {
      Divider()
      Button(dialogs.checkingSubscriptions ? "Checking Subscriptions…" : "Unsubscribe from Workshop…",
             systemImage: "minus.circle", role: .destructive) {
        dialogs.prepareUnsubscribe(store: store, candidates: candidates, selectionCount: projectIDs.count, session: session)
      }
      .disabled(dialogs.checkingSubscriptions || !SteamWorkshopCredentials.shared.hasAPIKey)
    }
  }
}

struct WallpaperSelectionInspector: View {
  let store: WallpaperStore
  let projects: [WallpaperProject]
  @State private var dialogs = WallpaperActionDialogs()

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 5) {
        ForEach(projects.prefix(4)) { project in
          SquareWallpaperGridCell {
            ProjectPreview(project: project, contentRevision: store.libraryContentGeneration,
                           playsAnimatedPreview: false)
          }
          .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
          .accessibilityHidden(true)
        }
      }
      HStack {
        Text("\(projects.count) Wallpapers Selected").font(.headline)
        Spacer(minLength: 4)
        Button("Deselect All", systemImage: "xmark.circle.fill") {
          store.changeLibrarySelection(.deselectAll)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Deselect All")
      }
      VStack(alignment: .leading, spacing: 14) {
        WallpaperSelectionActions(store: store, projectIDs: projects.map(\.id), dialogs: dialogs)
      }
      .buttonStyle(.borderless)
      .menuStyle(.borderlessButton)
      .labelStyle(SelectionActionLabelStyle())
      .padding(14)
      .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
    .modifier(WallpaperActionPresenter(store: store, dialogs: dialogs))
  }
}

private struct SelectionActionLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 8) {
      configuration.icon.frame(width: 18)
      configuration.title
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
  }
}
