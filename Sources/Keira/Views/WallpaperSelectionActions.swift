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
      guard let client = SteamWorkshopCredentials.shared.subscriptions else { return }
      let ledger: Set<String>
      do {
        ledger = try await client.subscribedIDs(candidates)
      } catch {
        guard session === SteamWorkshopSubscriptionMenuState.shared else { return }
        store.presentNotice(UserNotice(message: error.localizedDescription, style: .warning))
        return
      }
      guard session === SteamWorkshopSubscriptionMenuState.shared else { return }
      let ids = session.unsubscribeTargets(candidates, subscribed: ledger)
      guard !ids.isEmpty else {
        let message = "No selected wallpapers are currently subscribed."
        store.presentNotice(UserNotice(message: message, style: .warning))
        return
      }
      unsubscribeRequest = UnsubscribeRequest(session: session, ids: ids, selectionCount: selectionCount)
    }
  }

  func unsubscribe(_ request: UnsubscribeRequest, store: WallpaperStore) {
    guard request.session === SteamWorkshopSubscriptionMenuState.shared,
          let client = SteamWorkshopCredentials.shared.subscriptions else {
      store.presentNotice(UserNotice(message: "Steam account changed. Select the wallpapers again.", style: .warning))
      return
    }
    Task {
      await request.session.unsubscribe(request.ids, library: store, isCurrentSession: {
        request.session === SteamWorkshopSubscriptionMenuState.shared
      }) { id in
        try await client.set(false, id: id)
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
        Text("Steam may remove the downloaded files it manages. Keira keeps independent local copies.\(extra)")
      }
  }
}

struct WallpaperSelectionActions: View {
  let store: WallpaperStore
  let projectIDs: [String]
  let dialogs: WallpaperActionDialogs
  var includesFiles = true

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
    if includesFiles {
      Divider()
      WallpaperSelectionFileActions(store: store, projects: projects)
    }
    if !candidates.isEmpty && SteamWorkshopCredentials.shared.canManageSubscriptions {
      Divider()
      Button(dialogs.checkingSubscriptions ? "Checking Subscriptions…" : "Unsubscribe from Workshop…",
             systemImage: "minus.circle", role: .destructive) {
        dialogs.prepareUnsubscribe(store: store, candidates: candidates, selectionCount: projectIDs.count, session: session)
      }
      .disabled(dialogs.checkingSubscriptions || !SteamWorkshopCredentials.shared.canManageSubscriptions)
    }
  }
}

struct WallpaperSelectionFileActions: View {
  let store: WallpaperStore
  let projects: [WallpaperProject]

  var body: some View {
    let projectIDs = projects.map(\.id)
    let links = projects.compactMap { $0.workshopID ?? $0.sourceWorkshopID }.filter { WorkshopLinks($0) != nil }
    WallpaperSharingActions(store: store, projects: projects)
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
      if !links.isEmpty {
        Divider()
        Button("Workshop Links (\(links.count))") {
          copyMenuText(links.compactMap { WorkshopLinks($0)?.page.absoluteString }.joined(separator: "\n"))
        }
        Button("Workshop IDs (\(links.count))") { copyMenuText(links.joined(separator: "\n")) }
      }
    }
  }
}

struct WallpaperSelectionInspector: View {
  let store: WallpaperStore
  let projects: [WallpaperProject]
  @State private var dialogs = WallpaperActionDialogs()

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("\(projects.count) Wallpapers Selected").font(.headline).monospacedDigit()
        Spacer(minLength: 4)
        Button("Deselect All", systemImage: "xmark.circle.fill") {
          store.changeLibrarySelection(.deselectAll)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Deselect All")
      }
      SelectionPreviewStrip(projects: projects, contentRevision: store.libraryContentGeneration)
      VStack(alignment: .leading, spacing: 3) {
        WallpaperSelectionActions(store: store, projectIDs: projects.map(\.id), dialogs: dialogs)
      }
      .buttonStyle(SelectionActionButtonStyle())
      .menuStyle(SelectionActionMenuStyle())
      .labelStyle(SelectionActionLabelStyle())
      .padding(6)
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

/// Keep the action list stationary as the selection grows. A large selection
/// only needs to load the thumbnails near the visible part of the strip.
struct SelectionPreviewStrip: View {
  static let side: CGFloat = 76

  let projects: [WallpaperProject]
  let contentRevision: UInt64

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    ScrollView(.horizontal) {
      LazyHStack(spacing: 8) {
        ForEach(projects) { project in
          ProjectPreview(project: project, contentRevision: contentRevision, playsAnimatedPreview: false)
            .frame(width: Self.side, height: Self.side)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 1) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(project.title)
            .help(project.title)
        }
      }
      .scrollTargetLayout()
    }
    .scrollTargetBehavior(.viewAligned)
    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    .frame(height: Self.side)
  }
}

private struct SelectionActionMenuStyle: MenuStyle {
  func makeBody(configuration: Configuration) -> some View {
    Menu(configuration)
      .menuStyle(.button)
      .menuIndicator(.hidden)
      .buttonStyle(SelectionActionButtonStyle(isMenu: true))
  }
}

private struct SelectionActionButtonStyle: ButtonStyle {
  var isMenu = false

  func makeBody(configuration: Configuration) -> some View {
    Row(configuration: configuration, isMenu: isMenu)
  }

  private struct Row: View {
    let configuration: ButtonStyle.Configuration
    let isMenu: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
      HStack(spacing: 4) {
        configuration.label
        if isMenu {
          Image(systemName: "chevron.down")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
        }
      }
      .foregroundStyle(configuration.role == .destructive ? Color.red : Color.primary)
      .padding(.horizontal, 9)
      .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
      .contentShape(Rectangle())
      .background(.primary.opacity(configuration.isPressed ? 0.14 : hovered && enabled ? 0.07 : 0),
                  in: RoundedRectangle(cornerRadius: 7))
      .opacity(enabled ? 1 : 0.45)
      .onHover { hovered = $0 }
    }
  }
}
