import SwiftUI

private enum SidebarPaneMetrics {
  static let minimumHeight: CGFloat = 120
  // Includes the toolbar and the gap below the Image row in Wallpaper Types.
  static let dividerFromTop: CGFloat = 370
}

struct SidebarSplitView<Navigation: View, Filters: View>: View {
  let navigation: Navigation
  let filters: Filters

  var body: some View {
    VSplitView {
      navigation.frame(maxWidth: .infinity, minHeight: SidebarPaneMetrics.minimumHeight, maxHeight: .infinity)
        .background(SidebarDividerInstaller())
      filters.frame(maxWidth: .infinity, minHeight: SidebarPaneMetrics.minimumHeight, maxHeight: .infinity)
    }
  }
}

/// VSplitView divides flexible panes equally, ignoring their ideal heights.
/// Seed its native divider after the first layout, then leave dragging to AppKit.
private struct SidebarDividerInstaller: NSViewRepresentable {
  func makeNSView(context: Context) -> Probe { Probe() }
  func updateNSView(_ view: Probe, context: Context) {}

  final class Probe: NSView {
    private weak var configuredSplit: NSSplitView?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil else { return }
      DispatchQueue.main.async { [weak self] in self?.positionDivider() }
    }

    private func positionDivider() {
      guard let content = window?.contentView else { return }
      var ancestor = superview
      while let view = ancestor {
        defer { ancestor = view.superview }
        guard let split = view as? NSSplitView, !split.isVertical else { continue }
        guard split !== configuredSplit, split.arrangedSubviews.count == 2 else { return }
        let frame = split.convert(split.bounds, to: content)
        let inset = content.isFlipped ? frame.minY : content.bounds.maxY - frame.maxY
        let minimum = SidebarPaneMetrics.minimumHeight
        let maximum = split.bounds.height - split.dividerThickness - minimum
        guard maximum >= minimum else { return }
        configuredSplit = split
        split.setPosition(min(maximum, max(minimum, SidebarPaneMetrics.dividerFromTop - inset)), ofDividerAt: 0)
        return
      }
    }
  }
}

struct SidebarView: View {
  @Bindable var store: WallpaperStore
  @Bindable var discoveryStore: SteamWorkshopDiscoveryStore
  @Bindable var filterExpansionState: SidebarFilterExpansionState
  @State private var editor: PlaylistEditorPresentation?
  @State private var pendingDeletion: WallpaperPlaylist?
  @SceneStorage("sidebar.library.expanded") private var libraryExpanded = true
  @SceneStorage("sidebar.discover.expanded") private var discoverExpanded = true
  @SceneStorage("sidebar.types.expanded") private var typesExpanded = true
  @SceneStorage("sidebar.collections.expanded") private var collectionsExpanded = true
  @Binding var destination: LibraryDestination

  var body: some View {
    modernSidebar
      .alert("Delete Collection?", isPresented: Binding(
        get: { pendingDeletion != nil },
        set: { if !$0 { pendingDeletion = nil } }
      ), presenting: pendingDeletion) { playlist in
        Button("Delete", role: .destructive) { store.deletePlaylist(playlist.id) }
        Button("Cancel", role: .cancel) {}
      } message: { playlist in
        Text("Deleting “\(playlist.name)” keeps its wallpapers in your library.")
      }
      .sheet(item: $editor) { request in
        PlaylistEditorView(store: store, playlistID: request.playlistID) { id in
          guard request.playlistID == nil else { return }
          destination = .library
          collectionsExpanded = true
          store.selectLibraryPlaylist(id)
        }
      }
  }

  /// A real source list lets macOS 27 provide the Liquid Glass sidebar,
  /// inactive-window treatment, row sizing, and selection appearance. Counts
  /// remain secondary metadata rather than becoming custom card chrome.
  private var modernSidebar: some View {
    SidebarSplitView(navigation: modernSourceList, filters: modernRefinePanel)
    .controlSize(.regular)
  }

  /// Navigation belongs to the selectable source list. Keeping the filter
  /// controls out of this hierarchy prevents the list's row gesture from
  /// intercepting disclosure and checkbox interactions.
  private var modernSourceList: some View {
    List(selection: modernSelection) {
      Section(isExpanded: $libraryExpanded) {
        modernFilterRow(.all)
        modernFilterRow(.favorites)
        modernFilterRow(.hidden)
      } header: {
        Text("Library").sidebarRowEdgeEffect()
      }

      if store.settings.enablesWorkshopDiscovery {
        Section(isExpanded: $discoverExpanded) {
          Label("Wallpapers", systemImage: "safari")
            .sidebarRowEdgeEffect()
            .tag(ModernSidebarSelection.discover)
            .sidebarSelection(modernSelection.wrappedValue == .discover)
            .contentShape(Rectangle())
            .help("Browse public Wallpaper Engine Workshop wallpapers")
          Label("Collections", systemImage: "square.stack.3d.up")
            .sidebarRowEdgeEffect()
            .tag(ModernSidebarSelection.workshopCollections)
            .sidebarSelection(modernSelection.wrappedValue == .workshopCollections)
            .contentShape(Rectangle())
            .help("Explore collections published on Steam")
        } header: {
          Text("Discover").sidebarRowEdgeEffect()
        }
      }

      Section(isExpanded: $typesExpanded) {
        modernFilterRow(.scene)
        modernFilterRow(.video)
        modernFilterRow(.web)
        modernFilterRow(.image)
      } header: {
        Text("Wallpaper Types").sidebarRowEdgeEffect()
      }

      Section(isExpanded: $collectionsExpanded) {
        ForEach(store.playlists) { playlist in
          modernPlaylistRow(playlist)
            .moveDisabled(!store.playlistsAreEditable)
        }
        .onMove { offsets, destination in
          store.movePlaylists(fromOffsets: offsets, toOffset: destination)
        }
        Button { editor = PlaylistEditorPresentation(playlistID: nil) } label: {
          Label {
            HStack(spacing: 8) {
              Text("New Collection")
                .lineLimit(1)
              Spacer(minLength: 4)
              Image(systemName: "plus")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
            }
          } icon: {
            Image(systemName: "rectangle.stack")
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .selectionDisabled()
        .disabled(!store.playlistsAreEditable)
        .sidebarRowEdgeEffect()
      } header: {
        Text("My Collections").sidebarRowEdgeEffect()
      }

    }
    .listStyle(.sidebar)
    .environment(\.defaultMinListRowHeight, 26)
    .keiraTopScrollEdgeEffect(isEnabled: true)
    // The source list contributes rows and selection only. Hiding its
    // opaque scroll background exposes NavigationSplitView's system
    // Liquid Glass sidebar layer, including inactive-window and
    // accessibility adaptations.
    .scrollContentBackground(.hidden)
    .background(Color.clear)
    // Trim the first section's extra space inside the source-list frame
    // without moving the toolbar or the divider above Filters.
    .padding(.top, -5)
  }

  /// Refine is an interactive control surface, not a navigation
  /// destination. It scrolls independently while sharing the surrounding
  /// NavigationSplitView sidebar material.
  private var modernRefinePanel: some View {
    ScrollView {
      Group {
        if destination == .discover {
          SteamWorkshopDiscoverSidebarView(
            store: discoveryStore,
            expansionState: filterExpansionState
          )
        } else {
          LibrarySidebarFiltersView(
            store: store,
            expansionState: filterExpansionState
          )
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .scrollIndicators(.automatic)
  }

  private var modernSelection: Binding<ModernSidebarSelection?> {
    Binding(
      get: {
        if destination == .discover {
          return discoveryStore.isBrowsingCollections || discoveryStore.isViewingCollection || discoveryStore.isViewingYear
            ? .workshopCollections : .discover
        }
        if let playlistID = store.selectedLibraryPlaylistID {
          return .playlist(playlistID)
        }
        return .filter(store.libraryFilter.rawValue)
      },
      set: { selection in
        guard let selection else { return }
        switch selection {
        case .discover:
          if discoveryStore.isBrowsingCollections || discoveryStore.isViewingCollection || discoveryStore.isViewingYear {
            discoveryStore.openCategory(nil)
          }
          destination = .discover
        case .workshopCollections:
          discoveryStore.openCollections()
          destination = .discover
        case .filter(let rawValue):
          guard let filter = LibraryFilter(rawValue: rawValue) else { return }
          destination = .library
          store.libraryFilter = filter
        case .playlist(let playlistID):
          destination = .library
          store.selectLibraryPlaylist(playlistID)
        }
      }
    )
  }

  private func modernFilterRow(_ filter: LibraryFilter) -> some View {
    Label {
      HStack(spacing: 8) {
        Text(filter.title)
          .lineLimit(1)
        Spacer(minLength: 4)
        Text("\(count(for: filter))")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
    } icon: {
      Image(systemName: filter.systemImage)
    }
    .sidebarRowEdgeEffect()
    .tag(ModernSidebarSelection.filter(filter.rawValue))
    .sidebarSelection(modernSelection.wrappedValue == .filter(filter.rawValue))
    .contentShape(Rectangle())
    .help("Show \(filter.title.lowercased())")
  }

  private func modernPlaylistRow(_ playlist: WallpaperPlaylist) -> some View {
    Label {
      HStack(spacing: 8) {
        Text(playlist.name)
          .lineLimit(1)
        Spacer(minLength: 4)
        Text("\(playlist.items.count)")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
    } icon: {
      Image(systemName: playlist.icon.rawValue)
        .symbolVariant(store.activePlaylistID == playlist.id ? .fill : .none)
    }
    .sidebarRowEdgeEffect()
    .tag(ModernSidebarSelection.playlist(playlist.id))
    .sidebarSelection(modernSelection.wrappedValue == .playlist(playlist.id))
    .contentShape(Rectangle())
    .modifier(CollectionDropTarget(store: store, playlistID: playlist.id))
    .contextMenu {
      if store.activePlaylistID == playlist.id {
        Button("Stop Rotation", systemImage: "stop.fill") { store.stopPlaylist() }
      } else {
        Button("Play Collection", systemImage: "play.fill") { store.startPlaylist(playlist.id) }
          .disabled(playlist.items.isEmpty)
      }
      Divider()
      Button("Edit Collection…", systemImage: "pencil") {
        editor = PlaylistEditorPresentation(playlistID: playlist.id)
      }
      .disabled(!store.playlistsAreEditable)
      Menu("Change Icon", systemImage: "square.grid.2x2") {
        PlaylistIconChoices(selection: Binding(
          get: { playlist.icon },
          set: { icon in
            guard var current = store.playlist(withID: playlist.id) else { return }
            current.icon = icon
            store.savePlaylist(current)
          }
        ))
      }
      .disabled(!store.playlistsAreEditable)
      Divider()
      Button("Delete Collection…", systemImage: "trash", role: .destructive) {
        pendingDeletion = playlist
      }
      .disabled(!store.playlistsAreEditable)
    }
    .help("Show \(playlist.name)")
  }

  private func count(for filter: LibraryFilter) -> Int {
    store.projectCount(for: filter)
  }
}

private enum ModernSidebarSelection: Hashable {
  case discover
  case workshopCollections
  case filter(String)
  case playlist(UUID)
}
