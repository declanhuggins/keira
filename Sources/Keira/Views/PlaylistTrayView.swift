import AppKit
import SwiftUI

struct PlaylistTrayView: View {
  @Bindable var store: WallpaperStore
  @Binding var isExpanded: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @SceneStorage("library.playlistTray.selection") private var selectedPlaylistID = ""
  @State private var editor: PlaylistEditorPresentation?
  @State private var showsManager = false

  private var displayedPlaylist: WallpaperPlaylist? {
    UUID(uuidString: selectedPlaylistID).flatMap(store.playlist(withID:))
      ?? store.activePlaylist ?? store.playlists.first
  }

  var body: some View {
    VStack(spacing: 0) {
      GeometryReader { geometry in
        header(width: geometry.size.width)
      }
      .frame(height: isExpanded ? 54 : 40)

      if isExpanded, let playlist = displayedPlaylist {
        PlaylistFilmstrip(store: store, playlist: playlist)
          .id(playlist.id)
          .frame(height: 104)
          .transition(.opacity)
      }
    }
    .sheet(item: $editor) { presentation in
      PlaylistEditorView(store: store, playlistID: presentation.playlistID) { savedID in
        selectedPlaylistID = savedID.uuidString
      }
    }
    .onChange(of: store.selectedLibraryPlaylistID, initial: true) { _, id in
      if let id { selectedPlaylistID = id.uuidString }
    }
    .onChange(of: store.playlists.map(\.id)) { _, ids in
      if ids.isEmpty { isExpanded = false }
      if let id = UUID(uuidString: selectedPlaylistID), !ids.contains(id) {
        selectedPlaylistID = ""
      }
    }
  }

  private func header(width: CGFloat) -> some View {
    let layout = PlaylistTrayLayout(width: width)
    return HStack(spacing: 8) {
      if let playlist = displayedPlaylist {
        let playing = store.activePlaylistID == playlist.id
        Button {
          withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            isExpanded.toggle()
          }
        } label: {
          Label(isExpanded ? "Collapse Collections" : "Expand Collections",
                systemImage: isExpanded ? "chevron.down" : "chevron.up")
            .labelStyle(.iconOnly)
            .frame(width: 22, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .controlHoverHighlight(in: .rect(cornerRadius: 6))
        .help(isExpanded ? "Collapse collections" : "Expand collections")

        let summaryLayout = isExpanded
          ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
          : AnyLayout(HStackLayout(spacing: 8))
        summaryLayout {
          Menu {
            ForEach(store.playlists) { candidate in
              Button {
                selectedPlaylistID = candidate.id.uuidString
              } label: {
                if candidate.id == playlist.id {
                  Label(candidate.name, systemImage: "checkmark")
                } else {
                  Label(candidate.name, systemImage: candidate.icon.rawValue)
                }
              }
            }
            Divider()
            newPlaylist
          } label: {
            HStack(spacing: 5) {
              if layout.showsEdit {
                Image(systemName: playing ? "play.circle.fill" : playlist.icon.rawValue)
                  .foregroundStyle(playing ? Color.accentColor : .secondary)
              }
              Text(playlist.name).fontWeight(.semibold).lineLimit(1)
            }
          }
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .fixedSize(horizontal: false, vertical: true)
          .controlHoverHighlight(in: .rect(cornerRadius: 6).inset(by: -3))
          .help("Choose a collection • \(playlist.name)")

          if isExpanded || layout.showsAdd {
            Text(summary(playlist, compact: !isExpanded || !layout.showsEdit))
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if layout.showsAdd {
          if isExpanded {
            addButton(playlist).labelStyle(.titleAndIcon)
          } else {
            addButton(playlist).labelStyle(.iconOnly)
          }
        }
        if isExpanded && layout.showsEdit {
          editButton(playlist)
        }
        if layout.showsEdit {
          nextButton.labelStyle(.iconOnly).disabled(!playing)
        }
        Button {
          if playing { store.stopPlaylist() } else { store.startPlaylist(playlist.id) }
        } label: {
          Label(playing ? "Stop" : "Play", systemImage: playing ? "stop.fill" : "play.fill")
            .frame(width: layout.showsEdit ? 56 : 16)
        }
        .modifier(PlaylistPlaybackLabel(showsTitle: layout.showsEdit))
        .disabled(!playing && playlist.items.isEmpty)
        .help(playing ? "Stop \(playlist.name)" : "Play \(playlist.name)")

        Menu {
          if !layout.showsAdd { addButton(playlist) }
          if !isExpanded || !layout.showsEdit { editButton(playlist) }
          if playing && !layout.showsEdit { nextButton }
          Button("Show in Library") { store.selectLibraryPlaylist(playlist.id) }
          if let active = store.activeRotationName, !playing {
            Button("Stop \(active)") { store.stopPlaylist() }
          }
          Divider()
          newPlaylist
          Button("Manage Collections…") { showsManager = true }
        } label: {
          Label("Collection Actions", systemImage: "ellipsis")
            .labelStyle(.iconOnly)
            .frame(width: 22, height: 24)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .controlHoverHighlight(in: .rect(cornerRadius: 6))
        .help("Collection actions")
        .popover(isPresented: $showsManager, arrowEdge: .bottom) {
          PlaylistManagerPopover(
            store: store,
            selectedPlaylistID: Binding(
              get: { displayedPlaylist?.id },
              set: { selectedPlaylistID = $0?.uuidString ?? "" }
            ),
            edit: { id in
              showsManager = false
              editor = PlaylistEditorPresentation(playlistID: id)
            }
          )
        }
      } else {
        Text(store.playlistMessage ?? "Collections").lineLimit(1)
        Spacer(minLength: 0)
        newPlaylist
      }
    }
    .keiraGlassButtonStyle()
    .buttonBorderShape(.capsule)
    .padding(.horizontal, layout.showsEdit ? 14 : 8)
    .frame(height: isExpanded ? 54 : 40)
  }

  private var newPlaylist: some View {
    Button {
      editor = PlaylistEditorPresentation(playlistID: nil)
    } label: {
      Label("New Collection…", systemImage: "plus")
    }
    .disabled(!store.playlistsAreEditable)
  }

  private func editButton(_ playlist: WallpaperPlaylist) -> some View {
    Button("Edit…") { editor = PlaylistEditorPresentation(playlistID: playlist.id) }
      .disabled(!store.playlistsAreEditable)
      .help("Edit wallpapers, order, and schedule")
  }

  private var nextButton: some View {
    Button { store.advanceActivePlaylist() } label: {
      Label("Next Wallpaper", systemImage: "forward.end.fill")
    }
    .help("Next wallpaper")
  }

  private func addButton(_ playlist: WallpaperPlaylist) -> some View {
    let additions = store.selectedProjectIDs.subtracting(playlist.items.map(\.wallpaperID))
    return Button {
      let ids = store.selectedProjects.map(\.id)
      store.addProjectIDs(ids.isEmpty ? Array(additions) : ids, to: playlist.id)
    } label: {
      Label(additions.count > 1 ? "Add \(additions.count)" : "Add Selection", systemImage: "plus")
    }
    .disabled(additions.isEmpty || !store.playlistsAreEditable)
    .help(additions.isEmpty && !store.selectedProjectIDs.isEmpty
          ? "Already in \(playlist.name)" : "Add selected wallpapers to \(playlist.name)")
  }

  private func summary(_ playlist: WallpaperPlaylist, compact: Bool) -> String {
    let count = playlist.items.count
    let title = "\(count) wallpaper\(count == 1 ? "" : "s")"
    if compact || count == 0 { return title }
    let order = playlist.playbackOrder == .shuffled ? "Shuffle" : "In order"
    let interval = PlaylistDuration(playlist.rotationInterval).summary
    return "\(title) · \(order) · \(playlist.scheduleWindows.isEmpty ? interval : "Scheduled")"
  }
}

struct PlaylistTrayLayout {
  let width: CGFloat
  var showsEdit: Bool { width >= 390 }
  var showsAdd: Bool { width >= 540 }
  static let arrowWidth: CGFloat = 32
  static let spacing: CGFloat = 10
  private var viewport: CGFloat { max(1, width - 2 * Self.arrowWidth) }
  static let previewSide: CGFloat = 64
  var page: Int { max(1, Int((viewport + Self.spacing) / (Self.previewSide + Self.spacing))) }
  var tileWidth: CGFloat {
    (viewport + Self.spacing) / CGFloat(page) - Self.spacing
  }

  func pageTarget(from index: Int, count: Int, forward: Bool) -> Int? {
    let last = max(0, count - page)
    guard forward ? index < last : index > 0 else { return nil }
    return forward ? min(last, index + page) : max(0, index - page)
  }
}

private struct PlaylistPlaybackLabel: ViewModifier {
  let showsTitle: Bool
  func body(content: Content) -> some View {
    if showsTitle { content.labelStyle(.titleAndIcon) }
    else { content.labelStyle(.iconOnly) }
  }
}

private struct PlaylistFilmstrip: View {
  @Bindable var store: WallpaperStore
  let playlist: WallpaperPlaylist
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var leadingID: UUID?

  var body: some View {
    if playlist.items.isEmpty {
      Text("Use Edit to choose wallpapers or add a selection from the library.")
        .font(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal)
    } else {
      GeometryReader { geometry in
        let layout = PlaylistTrayLayout(width: geometry.size.width)
        let index = playlist.items.firstIndex { $0.id == leadingID } ?? 0
        HStack(spacing: 0) {
          pageButton(layout, index: index, forward: false)
          ScrollView(.horizontal) {
            LazyHStack(spacing: PlaylistTrayLayout.spacing) {
              ForEach(playlist.items) { item in
                tile(for: item)
                  .frame(width: layout.tileWidth, height: 90)
                  .contentShape(Rectangle())
                  .wallpaperContextMenu {
                    if let project = store.project(withID: item.wallpaperID) {
                      projectContextMenu(for: project)
                    }
                    Divider()
                    if playlist.items.count > 1 {
                      Menu("Move in Collection", systemImage: "arrow.up.arrow.down") {
                        Button("Move to Beginning", systemImage: "arrow.up.to.line") {
                          move(item, to: .first)
                        }
                        .disabled(item.id == playlist.items.first?.id)
                        Button("Move to End", systemImage: "arrow.down.to.line") {
                          move(item, to: .last)
                        }
                        .disabled(item.id == playlist.items.last?.id)
                      }
                      .disabled(!store.playlistsAreEditable)
                    }
                    Button("Remove from Collection", role: .destructive) {
                      guard var updated = store.playlist(withID: playlist.id),
                            updated.items.contains(where: { $0.id == item.id }) else { return }
                      updated.removeEntry(item.id)
                      store.savePlaylist(updated)
                    }
                    .disabled(!store.playlistsAreEditable)
                  }
              }
            }
            .scrollTargetLayout()
          }
          .scrollTargetBehavior(.viewAligned)
          .scrollPosition(id: $leadingID, anchor: .leading)
          .scrollIndicators(.automatic)
          pageButton(layout, index: index, forward: true)
        }
      }
    }
  }

  private func pageButton(_ layout: PlaylistTrayLayout, index: Int, forward: Bool) -> some View {
    let target = layout.pageTarget(from: index, count: playlist.items.count, forward: forward)
    return Button {
      guard let target else { return }
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
        leadingID = playlist.items[target].id
      }
    } label: {
      Label(forward ? "Next Page" : "Previous Page",
            systemImage: forward ? "chevron.right" : "chevron.left")
        .labelStyle(.iconOnly)
        .frame(width: PlaylistTrayLayout.arrowWidth, height: 64)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .controlHoverHighlight(in: .rect(cornerRadius: 6))
    .disabled(target == nil)
  }

  @ViewBuilder
  private func tile(for item: WallpaperPlaylistItem) -> some View {
    if let project = store.project(withID: item.wallpaperID) {
      let selected = store.isSelected(project)
      WallpaperSelectionButton(
        select: { store.selectFromPlaylist(project: project) },
        apply: { store.applyFromPlaylistDoubleClick(project) }
      ) {
        VStack(spacing: 5) {
          ProjectPreview(project: project, contentRevision: store.libraryContentGeneration,
                         playsAnimatedPreview: false)
            .allowsHitTesting(false)
            .frame(width: PlaylistTrayLayout.previewSide, height: PlaylistTrayLayout.previewSide)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
              RoundedRectangle(cornerRadius: 8)
                .strokeBorder(selected ? Color.accentColor : .primary.opacity(0.15),
                              lineWidth: selected ? 3 : 1)
            }
            .overlay(alignment: .bottomTrailing) {
              if store.appliedProjectID == project.id {
                Image(systemName: "checkmark.circle.fill")
                  .symbolRenderingMode(.palette)
                  .foregroundStyle(.white, Color.accentColor)
                  .padding(4)
              }
            }
          WallpaperText(project.title, allowsTranslation: project.translatesTitle).font(.caption).lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help(project.title)
      .accessibilityLabel(project.title)
      .accessibilityAction(named: "Apply Wallpaper") { store.applyFromPlaylistDoubleClick(project) }
    } else {
      Label("Unavailable", systemImage: "questionmark.folder")
        .font(.caption)
        .foregroundStyle(.secondary)
        .help("Unavailable wallpaper: \(item.wallpaperID)")
    }
  }

  @ViewBuilder
  private func projectContextMenu(for project: WallpaperProject) -> some View {
    let lifecycleIsActive =
      store.applyLifecycle.projectID == project.id
      && store.applyLifecycle.isActive

    Button(
      lifecycleIsActive ? "Restart Wallpaper" : "Apply as Wallpaper",
      systemImage: lifecycleIsActive ? "arrow.clockwise" : "desktopcomputer"
    ) {
      store.applyManually(project: project, remember: true)
    }
    .disabled(!project.canApply)

    Button(
      store.isFavorite(project) ? "Remove from Favorites" : "Add to Favorites",
      systemImage: store.isFavorite(project) ? "heart.slash" : "heart"
    ) {
      store.toggleFavorite(project)
    }

    AddWallpapersToPlaylistMenu(store: store, projectIDs: [project.id])
    Divider()
    WallpaperFileActions(store: store, project: project)
  }

  private func move(_ item: WallpaperPlaylistItem, to position: WallpaperPlaylist.EntryPosition) {
    guard store.movePlaylistEntry(item.id, in: playlist.id, to: position) else { return }
    leadingID = item.id
  }

}
private struct PlaylistManagerPopover: View {
  @Bindable var store: WallpaperStore
  @Binding var selectedPlaylistID: UUID?
  let edit: (UUID?) -> Void
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Collections")
            .font(.title3.weight(.semibold))
          Text("Choose, play, or edit a wallpaper sequence.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        Spacer(minLength: 16)

        Button {
          edit(nil)
        } label: {
          Label("New Collection", systemImage: "plus")
        }
        .keiraGlassButtonStyle()
        .controlSize(.regular)
        .disabled(!store.playlistsAreEditable)
      }
      .padding(16)

      Divider()

      List(selection: $selectedPlaylistID) {
        ForEach(store.playlists) { playlist in
          HStack(spacing: 10) {
            Image(systemName: playlist.icon.rawValue)
              .symbolVariant(store.activePlaylistID == playlist.id ? .fill : .none)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(
              store.activePlaylistID == playlist.id ? Color.accentColor : Color.secondary
            )
            .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
              Text(playlist.name)
                .lineLimit(1)
              Text(playlistDetail(playlist))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            Menu {
              Button {
                if store.activePlaylistID == playlist.id {
                  store.stopPlaylist()
                } else {
                  selectedPlaylistID = playlist.id
                  store.startPlaylist(playlist.id)
                }
              } label: {
                Label(
                  store.activePlaylistID == playlist.id ? "Stop Collection" : "Start Collection",
                  systemImage: store.activePlaylistID == playlist.id ? "stop.fill" : "play.fill"
                )
              }
              .disabled(playlist.items.isEmpty)

              Divider()

              Button {
                edit(playlist.id)
              } label: {
                Label("Edit Collection", systemImage: "slider.horizontal.3")
              }
            } label: {
              Label("Collection Actions", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .controlSize(.regular)
            .help("Actions for \(playlist.name)")
          }
          .padding(.vertical, 4)
          .tag(playlist.id)
          .contextMenu {
            Button(store.activePlaylistID == playlist.id ? "Stop Collection" : "Start Collection") {
              if store.activePlaylistID == playlist.id {
                store.stopPlaylist()
              } else {
                selectedPlaylistID = playlist.id
                store.startPlaylist(playlist.id)
              }
            }
            .disabled(playlist.items.isEmpty)
            Button("Edit Collection") {
              edit(playlist.id)
            }
          }
        }
      }
      .listStyle(.inset)

      if let playlistMessage = store.playlistMessage {
        Divider()
        Label(playlistMessage, systemImage: "exclamationmark.triangle")
          .font(.caption)
          .foregroundStyle(.secondary)
          .padding(12)
      }
    }
    .frame(width: 370, height: min(420, CGFloat(132 + (store.playlists.count * 54))))
  }

  private func playlistDetail(_ playlist: WallpaperPlaylist) -> String {
    let count = playlist.items.count
    let countTitle = "\(count) wallpaper\(count == 1 ? "" : "s")"
    return store.activePlaylistID == playlist.id ? "Playing · \(countTitle)" : countTitle
  }
}

struct PlaylistEditorPresentation: Identifiable {
  let id = UUID()
  let playlistID: UUID?
}
