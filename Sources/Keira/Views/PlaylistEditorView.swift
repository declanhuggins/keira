import SwiftUI

struct PlaylistIconChoices: View {
  @Binding var selection: PlaylistIcon

  var body: some View {
    Picker("Collection Icon", selection: $selection) {
      ForEach(PlaylistIcon.allCases, id: \.self) { icon in
        Label(String(describing: icon).capitalized, systemImage: icon.rawValue).tag(icon)
      }
    }
    .labelsHidden()
    .pickerStyle(.inline)
  }
}

struct PlaylistEditorView: View {
  @Bindable var store: WallpaperStore
  @Environment(\.dismiss) private var dismiss

  private let onSave: (UUID) -> Void
  @State private var showsSchedule = false
  @State private var showsLibrary = false
  @State private var confirmsDeletion = false
  @State private var saveFailed = false
  private let playlistID: UUID?
  private let originalPlaylist: WallpaperPlaylist?

  @State private var icon: PlaylistIcon
  @State private var name: String
  @State private var items: [WallpaperPlaylistItem]
  @State private var playbackOrder: PlaylistPlaybackOrder
  @State private var rotationInterval: TimeInterval
  @State private var scheduleWindows: [PlaylistScheduleWindow]

  init(store: WallpaperStore, playlistID: UUID?, onSave: @escaping (UUID) -> Void) {
    self.onSave = onSave
    self.store = store
    self.playlistID = playlistID
    let existing = playlistID.flatMap(store.playlist(withID:))
    originalPlaylist = existing

    let selectedItems = store.selectedProjects.map {
      WallpaperPlaylistItem(wallpaperID: $0.id)
    }
    _icon = State(initialValue: existing?.icon ?? .stack)
    _name = State(initialValue: existing?.name ?? "Collection \(store.playlists.count + 1)")
    _items = State(initialValue: existing?.items ?? selectedItems)
    _playbackOrder = State(initialValue: existing?.playbackOrder ?? .sequential)
    _rotationInterval = State(
      initialValue: existing?.rotationInterval ?? WallpaperPlaylist.defaultRotationInterval
    )
    _scheduleWindows = State(initialValue: existing?.scheduleWindows ?? [])
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(playlistID == nil ? "New Collection" : "Edit Collection")
          .font(.title2.weight(.semibold))
        Spacer()
        Text("\(items.count) wallpaper\(items.count == 1 ? "" : "s")")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      .padding(20)

      HStack(spacing: 8) {
        Menu {
          PlaylistIconChoices(selection: $icon)
        } label: {
          Image(systemName: icon.rawValue).frame(width: 20)
        }
        .fixedSize()
        .accessibilityLabel("Collection icon")
        .help("Choose a collection icon")
        TextField("Collection name", text: $name)
          .textFieldStyle(.roundedBorder)
      }
      .controlSize(.large)
      .padding(.horizontal, 20)

      Picker("Collection section", selection: $showsSchedule) {
        Text("Wallpapers").tag(false)
        Text("Playback & Schedule").tag(true)
      }
      .labelsHidden()
      .pickerStyle(.segmented)
      .fixedSize()
      .padding(.vertical, 14)

      Divider()
      if showsSchedule {
        playback
      } else {
        wallpapers
      }
      Divider()

      HStack {
        if let playlistID {
          Button("Delete Collection…", role: .destructive) { confirmsDeletion = true }
            .confirmationDialog("Delete this collection?", isPresented: $confirmsDeletion) {
              Button("Delete Collection", role: .destructive) {
                store.deletePlaylist(playlistID)
                if store.playlist(withID: playlistID) == nil { dismiss() }
                else { saveFailed = true }
              }
              Button("Cancel", role: .cancel) {}
            } message: {
              Text("Deleting this collection keeps all its wallpapers in your library.")
            }
        }
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button(playlistID == nil ? "Create" : "Save", action: save)
          .keyboardShortcut(.defaultAction)
          .disabled(PlaylistTiming.hasOverlap(scheduleWindows) || !store.playlistsAreEditable ||
                    name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      .controlSize(.large)
      .padding(18)
    }
    .frame(width: 580, height: 570)
    .alert("Couldn’t update the collection", isPresented: $saveFailed) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(store.playlistMessage ?? store.notice?.message ?? "Check the collection and try again.")
    }
  }

  private var playback: some View {
    Form {
      Section("Playback") {
        Picker("Order", selection: $playbackOrder) {
          Text("In order").tag(PlaylistPlaybackOrder.sequential)
          Text("Shuffle").tag(PlaylistPlaybackOrder.shuffled)
        }
        PrecisePlaylistIntervalEditor(title: "Default rotation", interval: $rotationInterval)
      }
      PlaylistScheduleSettingsSection(
        windows: $scheduleWindows, items: items, defaultInterval: rotationInterval,
        projectTitle: { item in
          store.project(withID: item.wallpaperID)?.displayTitle(translations: store.titleIndex.translations)
        }
      )
    }
    .formStyle(.grouped)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var wallpapers: some View {
    VStack(spacing: 0) {
      HStack {
        if items.count > 1 {
          Text("Drag wallpapers to reorder.")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        Spacer()
        if !store.selectedProjects.isEmpty && !selectedProjectsAreAlreadyIncluded {
          Button("Add Selection", action: addSelectedProjects)
        }
        Button { showsLibrary.toggle() } label: {
          Label("Add Wallpapers…", systemImage: "plus")
        }
        .popover(isPresented: $showsLibrary) {
          PlaylistLibraryPicker(store: store, items: $items)
        }
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 12)

      if items.isEmpty {
        ContentUnavailableView("No Wallpapers", systemImage: "rectangle.stack")
          .frame(maxHeight: .infinity)
      } else {
        List {
          ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            playlistItemRow(item, at: index)
          }
          .onMove { source, destination in
            items.move(fromOffsets: source, toOffset: destination)
          }
        }
        .listStyle(.inset)
        .padding(.horizontal, 8)
      }
    }
    .frame(maxHeight: .infinity)
  }

  @ViewBuilder
  private func playlistItemRow(_ item: WallpaperPlaylistItem, at index: Int) -> some View {
    let project = store.project(withID: item.wallpaperID)
    HStack(spacing: 10) {
      if items.count > 1 {
        Image(systemName: "line.3.horizontal")
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
      }
      if let project {
        PlaylistRowThumbnail(project: project, revision: store.libraryContentGeneration)
      } else {
        Image(systemName: "questionmark.folder").frame(width: 52, height: 34)
      }

      VStack(alignment: .leading, spacing: 2) {
        if let project {
          WallpaperText(project.title, allowsTranslation: project.translatesTitle).lineLimit(1)
        } else {
          Text("Unavailable wallpaper").lineLimit(1)
        }
        if project == nil {
          Text(item.wallpaperID)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }

      Spacer()

      if items.count > 1 {
        HStack(spacing: 8) {
          Button { moveItem(from: index, offset: -1) } label: {
            Label("Move Earlier", systemImage: "chevron.up")
          }
          .disabled(index == items.startIndex)
          .help("Move earlier")

          Button { moveItem(from: index, offset: 1) } label: {
            Label("Move Later", systemImage: "chevron.down")
          }
          .disabled(index == items.index(before: items.endIndex))
          .help("Move later")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
      }

      Button { removeItem(at: index) } label: {
        Label("Remove from Collection", systemImage: "minus.circle")
          .labelStyle(.iconOnly)
      }
      .buttonStyle(.borderless)
      .help("Remove from collection")
    }
    .padding(.vertical, 6)
    .contentShape(Rectangle())
  }

  private var selectedProjectsAreAlreadyIncluded: Bool {
    let existingIDs = Set(items.map(\.wallpaperID))
    return !store.selectedProjectIDs.isEmpty
      && store.selectedProjectIDs.isSubset(of: existingIDs)
  }

  private func addSelectedProjects() {
    let existingIDs = Set(items.map(\.wallpaperID))
    items.append(
      contentsOf: store.selectedProjects
        .filter { !existingIDs.contains($0.id) }
        .map { WallpaperPlaylistItem(wallpaperID: $0.id) }
    )
  }

  private func moveItem(from index: Int, offset: Int) {
    let destination = index + offset
    guard items.indices.contains(index), items.indices.contains(destination) else { return }
    items.swapAt(index, destination)
  }

  private func removeItem(at index: Int) {
    guard items.indices.contains(index) else { return }
    let removedID = items.remove(at: index).id
    scheduleWindows.removeReferences(to: removedID)
  }

  private func save() {
    var playlist: WallpaperPlaylist
    if var existing = originalPlaylist {
      existing.name = name
      existing.items = items
      existing.playbackOrder = playbackOrder
      existing.rotationInterval = rotationInterval
      existing.scheduleWindows = scheduleWindows
      playlist = existing
    } else {
      playlist = WallpaperPlaylist(
        name: name,
        items: items,
        playbackOrder: playbackOrder,
        rotationInterval: rotationInterval,
        scheduleWindows: scheduleWindows
      )
    }
    playlist.icon = icon
    if store.savePlaylist(playlist) {
      onSave(playlist.id)
      dismiss()
    } else {
      saveFailed = true
    }
  }

}

private struct PlaylistRowThumbnail: View {
  let project: WallpaperProject
  let revision: UInt64

  var body: some View {
    ProjectPreview(project: project, contentRevision: revision, playsAnimatedPreview: false)
      .frame(width: 52, height: 34)
      .clipShape(RoundedRectangle(cornerRadius: 5))
      .accessibilityHidden(true)
  }
}

private struct PlaylistLibraryPicker: View {
  @Bindable var store: WallpaperStore
  @Binding var items: [WallpaperPlaylistItem]
  @State private var query = ""
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let included = Set(items.map(\.wallpaperID))
    let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let matches = store.projects.filter {
      store.isContentVisible($0) && !store.isHidden($0)
        && store.titleIndex.matches($0, query: search)
    }
    VStack(spacing: 10) {
      TextField("Search wallpapers", text: $query)
        .textFieldStyle(.roundedBorder)
      List(matches) { project in
        PlaylistPickerRow(project: project, revision: store.libraryContentGeneration,
                          included: included.contains(project.id)) {
          guard !items.contains(where: { $0.wallpaperID == project.id }) else { return }
          items.append(WallpaperPlaylistItem(wallpaperID: project.id))
        }
      }
      .listStyle(.inset)
      .overlay {
        if matches.isEmpty {
          if !search.isEmpty && store.titleIndex.isIndexing {
            ProgressView("Checking translated titles…")
          } else if search.isEmpty {
            ContentUnavailableView("No Available Wallpapers", systemImage: "photo",
                                   description: Text("Import a wallpaper or unhide one in the Library."))
          } else {
            ContentUnavailableView.search(text: search)
          }
        }
      }
      HStack {
        Text("\(items.count) in collection").foregroundStyle(.secondary)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(14)
    .frame(width: 365, height: 360)
  }
}

/// Only the add picker has one action per row. The editor and tray keep their
/// separate selection, reordering and playback controls.
struct PlaylistPickerRow: View {
  let project: WallpaperProject
  let revision: UInt64
  let included: Bool
  let add: () -> Void

  var body: some View {
    if included {
      label
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(project.title), in collection")
        .help("In collection")
    } else {
      Button(action: add) { label }
        .buttonStyle(.plain)
        .help("Add to collection")
        .accessibilityLabel("Add \(project.title) to collection")
    }
  }

  private var label: some View {
    HStack {
      PlaylistRowThumbnail(project: project, revision: revision)
      WallpaperText(project.title, allowsTranslation: project.translatesTitle).lineLimit(2)
      Spacer()
      Image(systemName: included ? "checkmark" : "plus.circle")
        .foregroundStyle(included ? Color.secondary : Color.accentColor)
        .frame(width: 18)
        .accessibilityHidden(true)
    }
    .contentShape(Rectangle())
  }
}
