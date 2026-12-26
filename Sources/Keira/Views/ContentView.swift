import AppKit
import SwiftUI

/// Titlebar geometry follows the native split divider at animation cadence,
/// while the hosted controls change only when one of their actual inputs does.
/// Keeping those two update streams separate prevents every divider frame from
/// rebuilding the search field and complete toolbar hierarchy.
private struct ModernTitlebarControlsRevision: Hashable {
  let showsFullToolbar: Bool
  let isCompactBrowserPresented: Bool
  let isPresentationTransitioning: Bool
  let selectedProjectPositionTitle: String
  let canSelectPreviousProject: Bool
  let canSelectNextProject: Bool
  let showsWorkshopDiscovery: Bool
  let searchPrompt: String
}

/// Native inspector measurements are layout feedback, not rendered state.
/// Keeping the live value outside Observation prevents every divider frame
/// from invalidating ContentView and rebuilding both titlebar accessories.
private final class ModernInspectorWidthCache {
  var measuredWidth: CGFloat?
  var settlementGeneration = 0
  var observedDividerDrag = false
}

enum ModernLibraryPresentationPhase: Equatable {
  case full
  case collapsing
  case compact
  case expanding

  var rendersCompactContent: Bool {
    self == .compact
  }

  var isTransitioning: Bool {
    self == .collapsing || self == .expanding
  }

  var showsCompactTitlebarControls: Bool {
    self != .full
  }

  static func stable(isCompact: Bool) -> Self {
    isCompact ? .compact : .full
  }
}

struct ContentView: View {
  @Bindable var store: WallpaperStore
  let menuNavigation: MenuNavigation
  @SceneStorage("library.sidebar.isPresented") private var isSidebarPresented = true
  @SceneStorage("library.inspector.isPresented") private var isInspectorPresented = true
  @SceneStorage("library.sidebar.width") private var storedSidebarWidth = 244.0
  @SceneStorage("library.inspector.width") private var storedInspectorWidth = 304.0
  @SceneStorage("library.playlistTray.isExpanded") private var isPlaylistTrayExpanded = false
  @SceneStorage("library.destination") private var libraryDestinationRawValue =
    LibraryDestination.library.rawValue
  @SceneStorage("library.expanded.contentWidth") private var storedExpandedContentWidth = Double(
    LibraryShellMetrics.defaultExpandedContentWidth
  )
  @AppStorage("library.compactBrowser.isPresented") private var isCompactBrowserPresented = false
  @Environment(\.openWindow) private var openWindow
  @State private var freezesExpandedContentWidth = false
  @State private var modernPresentationPhase: ModernLibraryPresentationPhase?
  @State private var fullScreenState = LibraryWindowModeReporter.FullScreenState()
  @State private var isWindowResizing = false
  @State private var isDividerDragging = false
  @State private var commandDialogs = WallpaperActionDialogs()
  @State private var creatingCollection = false
  @State private var isToolbarSearchExpanded = false
  private var searchGeometry: ToolbarSearchGeometry { modernTitlebarGeometryRelay.search }
  @State private var noticeCoversTitle = false
  @State private var toolbarTitleWidth: CGFloat = 0
  @State private var toolbarLayout = LibraryShellMetrics.nativeToolbarLayout(
    windowWidth: 0, sidebarWidth: 0, content: .library
  )
  @State private var modernInspectorWidthCache = ModernInspectorWidthCache()
  @State private var frozenModernInspectorWidth: CGFloat?
  @State private var compactTransitionInspectorWidth: CGFloat?
  @State private var modernTitlebarGeometryRelay = KeiraTitlebarGeometryRelay()
  @State private var sidebarVisibilityTransitionGeneration = 0
  @State private var inspectorVisibilityTransitionGeneration = 0
  @State private var isSidebarVisibilityTransitioning = false
  @State private var isInspectorVisibilityTransitioning = false
  @AppStorage("discover.recommendations") private var workshopRecommendations = true
  @State private var workshopDiscoveryStore = SteamWorkshopDiscoveryStore(fetchRecommendations: WorkshopRecommendations.fetch)
  @State private var sidebarFilterExpansionState = SidebarFilterExpansionState()
  @State private var inspectorPreviewContinuity = ProjectPreviewContinuity()

  var body: some View {
    libraryWindowChrome
      .sheet(item: Bindable(store.workshopAcquisition).transfer) { request in
        WorkshopDownloadSheet(transfer: request, library: store)
      }
      .onChange(of: store.settings.appliesWallpaperOnSelection) { _, instant in
        if !instant { store.workshopAcquisition.cancelInstantApply() }
      }
      .onChange(of: SteamWorkshopCredentials.shared.keyRevision, initial: true) { _, revision in
        workshopDiscoveryStore.updateCredentialRevision(revision, stayingPublic: !SteamWorkshopCredentials.shared.hasAPIKey)
      }
      .onChange(of: workshopDiscoveryStore.creatorRequest) { _, request in
        guard let request else { return }
        workshopDiscoveryStore.creatorRequest = nil
        browseCreator(request.id, request.name)
      }
      .background {
        if showsWorkshopDiscovery {
          WorkshopDiscoveryLoader(store: workshopDiscoveryStore, library: store)
        }
      }
      .onChange(of: store.titleIndex.configuration, initial: true) { _, configuration in
        workshopDiscoveryStore.configureTranslation(configuration)
      }
      .modifier(WallpaperActionPresenter(store: store, dialogs: commandDialogs))
      .sheet(isPresented: $creatingCollection) {
        PlaylistEditorView(store: store, playlistID: nil) { id in
          setCompactBrowserPresented(false)
          setLibraryDestination(.library)
          store.selectLibraryPlaylist(id)
        }
      }
      .focusedSceneValue(\.libraryCommands, libraryCommands)
      .onChange(of: menuNavigation.library, initial: true) { _, page in
        guard let page else { return }
        menuNavigation.library = nil
        setCompactBrowserPresented(page == .compact)
        setLibraryDestination(page == .discover ? .discover : .library)
        if page == .discover { workshopDiscoveryStore.showWallpaperBrowser() }
        if page == .playlists { isPlaylistTrayExpanded = true }
        if page == .favorites { store.libraryFilter = .favorites }
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in
        store.nativeWallpaperActivationMayHaveChanged()
      }
  }

  private func browseCreator(_ id: String, _ name: String) {
    guard store.settings.enablesWorkshopDiscovery else { return }
    setCompactBrowserPresented(false)
    workshopDiscoveryStore.openCreator(id: id, name: name)
    setLibraryDestination(.discover)
  }

  private var libraryCommands: LibraryCommands {
    LibraryCommands(
      discovery: showsWorkshopDiscovery ? workshopDiscoveryStore : nil,
      recommendations: workshopRecommendations,
      dialogs: commandDialogs,
      sidebar: Binding(get: { isSidebarPresented }, set: setSidebarPresented),
      inspector: Binding(get: { isInspectorPresented }, set: setInspectorPresented),
      compact: Binding(get: { isCompactBrowserPresented }, set: setCompactBrowserPresented),
      canToggleCompact: !resolvedModernPresentationPhase.isTransitioning
        && (isCompactBrowserPresented || canOpenCompactBrowser),
      collections: $isPlaylistTrayExpanded,
      navigate: { destination in
        setCompactBrowserPresented(false)
        if destination == .discover { workshopDiscoveryStore.showWallpaperBrowser() }
        setLibraryDestination(destination)
      },
      openWorkshopItem: openSelectedWorkshopItem,
      newCollection: { creatingCollection = true },
      browseCollections: {
        setCompactBrowserPresented(false)
        workshopDiscoveryStore.openCollections()
        setLibraryDestination(.discover)
      },
      moveWallpaper: moveWallpaper
    )
  }

  private var libraryDestination: LibraryDestination {
    LibraryDestination(rawValue: libraryDestinationRawValue) ?? .library
  }

  private var libraryDestinationBinding: Binding<LibraryDestination> {
    Binding(
      get: { libraryDestination },
      set: { setLibraryDestination($0) }
    )
  }

  private var showsWorkshopDiscovery: Bool {
    store.settings.enablesWorkshopDiscovery && libraryDestination == .discover
  }

  private var activeTitleIndex: WallpaperTitleIndex {
    showsWorkshopDiscovery ? workshopDiscoveryStore.titleIndex : store.titleIndex
  }

  private var activeSearchText: Binding<String> {
    Binding(
      get: {
        showsWorkshopDiscovery ? workshopDiscoveryStore.searchText : store.searchText
      },
      set: { value in
        if showsWorkshopDiscovery {
          workshopDiscoveryStore.searchText = value
        } else {
          store.searchText = value
        }
      }
    )
  }

  private var searchPrompt: String {
    guard showsWorkshopDiscovery else { return "Search wallpapers" }
    if workshopDiscoveryStore.isViewingCollection || workshopDiscoveryStore.isViewingYear { return "Search this collection" }
    if workshopDiscoveryStore.isViewingCreator { return "Search this creator" }
    if workshopDiscoveryStore.showingFeaturedFallback { return "Search featured or paste a link" }
    return workshopDiscoveryStore.isBrowsingCollections ? "Search collections" : "Search or paste a link"
  }

  private func setLibraryDestination(_ destination: LibraryDestination) {
    libraryDestinationRawValue = destination.rawValue
  }

  /// The toolbar belongs to the window root, not to whichever full, compact,
  /// or transition layout happens to be mounted below it. Keeping this
  /// modifier outside the presentation switch gives every phase the same
  /// safe-area proposal from its first frame through its last.
  @ViewBuilder
  private var libraryWindowChrome: some View {
    if #available(macOS 26.0, *) {
      // Never swap titlebar configurations while AppKit is resizing the
      // window. Doing so changes the root safe-area proposal for one frame,
      // which is what made the compact controls clip above the window and the
      // full inspector jump downward on expansion.
      // Keep the old reservation until the outgoing sidebar has actually left.
      let sidebar = isSidebarPresented || isSidebarVisibilityTransitioning ? sidebarWidth : 0
      let expandedWidth = showsFullModernToolbar ? nil : frozenExpandedContentWidth
      let content: LibraryShellMetrics.ModernTitlebarContent = showsWorkshopDiscovery ? .discover : .library
      libraryWindowContent
        .onGeometryChange(for: LibraryShellMetrics.NativeToolbarLayout.self) { geometry in
          LibraryShellMetrics.nativeToolbarLayout(
            windowWidth: expandedWidth ?? geometry.size.width, sidebarWidth: sidebar, content: content
          )
        } action: { toolbarLayout = $0 }
        .toolbar(removing: .title)
        .toolbar(removing: .sidebarToggle)
        .toolbar { liquidGlassToolbar }
        .focusedSceneValue(\.toolbarSearchIsPresented, $isToolbarSearchExpanded)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    } else if rendersCompactModernContent {
      libraryWindowContent
        .toolbar { modernFallbackToolbar }
    } else {
      libraryWindowContent
        .toolbar { modernFallbackToolbar }
        .searchable(
          text: activeSearchText,
          isPresented: $isToolbarSearchExpanded,
          placement: .toolbar,
          prompt: Text(searchPrompt)
        )
        .focusedSceneValue(\.toolbarSearchIsPresented, $isToolbarSearchExpanded)
    }
  }

  private var libraryWindowContent: some View {
    styledLibraryPresentation
      // AppKit publishes the pane-aware expanded floor. SwiftUI keeps only
      // the stable presentation floor here so it cannot choose a competing
      // window anchor during a pane or compact/full transition.
      .frame(
        minWidth: presentationMinimumContentWidth,
        minHeight: minimumContentHeight
      )
      .background {
        ZStack {
          LibraryWindowModeReporter(
            fullScreenState: fullScreenState,
            onCompactAfterExit: { setCompactBrowserPresented(true) },
            isCompact: isCompactBrowserPresented,
            isSidebarPresented: isSidebarPresented,
            isInspectorPresented: isInspectorPresented,
            minimumContentWidth: minimumContentWidth,
            minimumContentHeight: appKitMinimumContentHeight,
            maximumContentWidth: maximumContentWidth,
            compactContentWidth: compactPresentationWidth,
            expandedContentWidth: max(
              CGFloat(storedExpandedContentWidth),
              expandedMinimumContentWidth
            ),
            onCompactContentWidthChange: { width in
              let resolvedWidth = LibraryShellMetrics.resolvedModernInspectorWidth(
                storedWidth: Double(width),
                measuredWidth: nil,
                frozenWidth: nil
              )
              storedInspectorWidth = Double(resolvedWidth)
              modernInspectorWidthCache.measuredWidth = resolvedWidth
            },
            onModeTransitionCompleted: { isCompact in
              completeWindowModeTransition(isCompact: isCompact)
            },
            onLiveResizeChange: { isWindowResizing = $0 }
          )
          LibraryWindowChromeReporter()
          if #available(macOS 26.0, *) {
            KeiraTitlebarControlsInstaller(
              showsSidebarButton: showsFullModernToolbar,
              searchExpanded: showsFullModernToolbar ? $isToolbarSearchExpanded : nil,
              leadingControls: AnyView(modernSidebarTitlebarButton),
              // AppKit starts the next group 6 pt after the accessory.
              // Bridge the 8 pt sidebar inset and leave 8 pt before Back.
              navigationClearance: toolbarLayout.showsHistory ? 10 : 0,
              toolbarLayout: toolbarLayout,
              contentLeadingEdge: modernTitlebarContentLeadingEdge,
              trailingWidth: modernTitlebarTrailingControlsWidth,
              controlsRevision: modernTitlebarControlsRevision,
              geometryRelay: showsFullModernToolbar ? modernTitlebarGeometryRelay : nil,
              trailingControls: modernTitlebarTrailingControls,
              onToggleSidebar: {
                setSidebarPresented(!isSidebarPresented)
              }
            )
          }
        }
        .frame(width: 0, height: 0)
      }
      .onChange(of: isCompactBrowserPresented) {
        if isCompactBrowserPresented && !showsWorkshopDiscovery {
          store.ensureVisibleProjectIsSelected()
        }
      }
      .task(id: store.visibleProjectsGeneration) {
        if isCompactBrowserPresented && !showsWorkshopDiscovery {
          store.ensureVisibleProjectIsSelected()
        }
      }
      .onAppear {
        workshopDiscoveryStore.setShowsMatureContent(
          store.settings.showsMatureContent
        )
        if libraryDestination == .discover,
          !store.settings.enablesWorkshopDiscovery || (isCompactBrowserPresented && workshopDiscoveryStore.selectedItem == nil)
        {
          setLibraryDestination(.library)
        }
        synchronizePanelRevealWithoutAnimation()
      }
      .onChange(of: store.settings.enablesWorkshopDiscovery) { _, isEnabled in
        if !isEnabled {
          setLibraryDestination(.library)
          workshopDiscoveryStore.clear()
        }
      }
      .onChange(of: store.settings.showsMatureContent) { _, showsMatureContent in
        workshopDiscoveryStore.setShowsMatureContent(showsMatureContent)
      }
  }

  private var styledLibraryPresentation: some View {
    modernLibraryPresentation
  }

  /// The modern window keeps one presentation root for full, compact, and
  /// intermediate width-animation frames. GeometryReader isolates both stable
  /// child layouts from the window's intrinsic size, so the hidden expanded
  /// hierarchy cannot prevent AppKit from shrinking to compact width.
  private var modernLibraryPresentation: some View {
    GeometryReader { geometry in
      // Keep one native inspector alive across window modes. Only the
      // viewport changes, so scrolling, previews and action state survive.
      let compactWidth = rendersCompactModernContent
        ? min(LibraryShellMetrics.maximumInspectorWidth,
              max(LibraryShellMetrics.minimumModernInspectorWidth, geometry.size.width))
        : compactTransitionInspectorWidth
      modernExpandedPresentationLayer(compactWidth: compactWidth)
        .frame(
          width: geometry.size.width,
          height: geometry.size.height,
          alignment: .trailing
        )
        .clipped()
        .overlay(alignment: .top) {
          let room = noticeToolbarRoom(windowWidth: geometry.size.width, titleWidth: toolbarTitleWidth)
          NoticeOverlay(
            notice: store.notice,
            dismiss: store.dismissNotice,
            toolbarRoom: room,
            roomWithoutTitle: noticeToolbarRoom(windowWidth: geometry.size.width, titleWidth: 0)
          )
          .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.height <= LibraryShellMetrics.unifiedToolbarHeight && proxy.size.width > room
          } action: { noticeCoversTitle = $0 }
          .padding(.horizontal, 12)
        }
        .onAppear {
          recordViewportWidth(geometry.size.width)
        }
        .onChange(of: isWindowResizing ? nil : geometry.size.width) { _, width in
          if let width { recordViewportWidth(width) }
        }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // Keep the native pane material continuous through the titlebar.
    .ignoresSafeArea(.container, edges: .top)
  }

  private func noticeToolbarRoom(windowWidth: CGFloat, titleWidth: CGFloat) -> CGFloat {
    guard #available(macOS 26, *), store.notice?.automaticDismissalDelay != nil,
      showsFullModernToolbar, !isLibraryLayoutTransitioning, !isToolbarSearchExpanded,
      toolbarTitleWidth > 0
    else { return 0 }

    let metrics = LibraryShellMetrics.self
    let leading = max(modernTitlebarContentLeadingEdge ?? 0,
                      metrics.sidebarButtonLeadingEdge + metrics.unifiedToolbarControlDiameter)
    let history = showsWorkshopDiscovery ? 2 * (metrics.unifiedToolbarControlDiameter + metrics.unifiedToolbarControlSpacing) : 0
    return metrics.centeredNoticeWidth(
      windowWidth: windowWidth, titleEnd: leading + history + titleWidth,
      showsActions: toolbarLayout.showsActions
    )
  }

  private func modernExpandedPresentationLayer(compactWidth: CGFloat?) -> some View {
    let sidebar = isSidebarPresented ? sidebarWidth : 0
    let width = compactWidth.map {
      max(frozenExpandedContentWidth, sidebar + LibraryShellMetrics.minimumLibraryContentWidth + $0)
    }
    return modernNavigationSplitView(compactWidth: compactWidth)
      .frame(width: width)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
      .clipped()
      .background {
        WallpaperGridKeyboardMonitor(
          isActive: LibraryNavigationShortcutPolicy.handlesPlainArrow(isCompact: rendersCompactModernContent),
          scope: .compact,
          move: { direction in
            switch direction {
            case .left: moveWallpaper(-1)
            case .right: moveWallpaper(1)
            case .up, .down: break
            }
          },
          apply: nil
        )
        .frame(width: 0, height: 0)
      }
  }

  private var rendersCompactModernContent: Bool {
    resolvedModernPresentationPhase.rendersCompactContent
  }

  private var resolvedModernPresentationPhase: ModernLibraryPresentationPhase {
    modernPresentationPhase ?? .stable(isCompact: isCompactBrowserPresented)
  }

  private func modernNavigationSplitView(compactWidth: CGFloat?) -> some View {
    KeiraNativeSplitView(
      isSidebarPresented: $isSidebarPresented,
      isInspectorPresented: compactWidth == nil ? $isInspectorPresented : .constant(true),
      sidebarWidth: sidebarWidth,
      minimumSidebarWidth: LibraryShellMetrics.minimumSidebarWidth,
      maximumSidebarWidth: LibraryShellMetrics.maximumSidebarWidth,
      minimumContentWidth: LibraryShellMetrics.minimumLibraryContentWidth,
      inspectorWidth: compactWidth ?? resolvedModernInspectorWidth,
      minimumInspectorWidth: compactWidth ?? modernInspectorMinimumColumnWidth,
      maximumInspectorWidth: compactWidth ?? modernInspectorMaximumColumnWidth,
      sidebarTopSafeAreaInset: LibraryShellMetrics.unifiedToolbarHeight,
      sidebar: AnyView(modernSidebar),
      content: AnyView(modernLibraryColumn.environment(activeTitleIndex)),
      inspector: AnyView(modernInspectorColumn
        .environment(activeTitleIndex)
        .environment(workshopDiscoveryStore)),
      toolbarBackdrop: rendersCompactModernContent ? .material : nativeToolbarBackdrop,
      showsOnlyInspector: rendersCompactModernContent,
      pinsInspector: compactWidth != nil,
      onDividerDragChange: { isDividerDragging = $0 },
      onContentLeadingEdgeChange: { leadingEdge in
        modernTitlebarGeometryRelay.updateContentLeadingEdge(leadingEdge)
        // The split view intentionally saves divider widths only at mouse-up.
        // During a drag, publish just the changes that add or remove native slots.
        if isDividerDragging, let window = fullScreenState.window {
          let layout = LibraryShellMetrics.nativeToolbarLayout(
            windowWidth: window.frame.width, sidebarWidth: leadingEdge,
            content: showsWorkshopDiscovery ? .discover : .library
          )
          if layout.showsActions != toolbarLayout.showsActions
            || layout.showsHistory != toolbarLayout.showsHistory
            || layout.showsSort != toolbarLayout.showsSort
            || (layout.titleClearance > 0) != (toolbarLayout.titleClearance > 0) {
            DispatchQueue.main.async {
              if isDividerDragging { toolbarLayout = layout }
            }
          }
        }
      },
      onSidebarWidthChange: { width in
        guard compactWidth == nil, !isSidebarVisibilityTransitioning else { return }
        storedSidebarWidth = Double(LibraryShellMetrics.sidebarWidth(Double(width)))
      },
      onInspectorWidthChange: { width in
        guard compactWidth == nil, frozenModernInspectorWidth == nil else { return }
        recordModernInspectorWidth(width)
      },
      onSidebarTransitionCompleted: {
        completeSidebarVisibilityTransition()
      },
      onInspectorTransitionCompleted: {
        completeInspectorVisibilityTransition()
      }
    )
  }

  @Environment(\.accessibilityReduceTransparency) private var reduceToolbarTransparency
  @Environment(\.colorSchemeContrast) private var toolbarContrast

  private var nativeToolbarBackdrop: KeiraNativeSplitView.ToolbarBackdrop? {
    if #available(macOS 26.0, *) {
      return reduceToolbarTransparency || toolbarContrast == .increased ? .material : .diffuse
    }
    return nil
  }

  private var modernLibraryColumn: some View {
    libraryColumn
      .frame(
        minWidth: LibraryShellMetrics.minimumLibraryContentWidth,
        maxWidth: .infinity,
        maxHeight: .infinity
      )
      .layoutPriority(2)
  }

  private var modernInspectorColumn: some View {
    Group {
      if showsWorkshopDiscovery, let item = workshopDiscoveryStore.selectedItem, item.isCollection {
        WorkshopCollectionInspector(item: item, settings: store.settings) { workshopDiscoveryStore.openCollection(item) }
          .id(item.id)
      } else if showsWorkshopDiscovery && workshopDiscoveryStore.isBrowsingCollections {
        InspectorPrompt.collection
      } else if showsWorkshopDiscovery {
        SteamWorkshopItemInspectorView(
          item: workshopDiscoveryStore.selectedItem,
          library: store,
          scrollerTopInset: LibraryShellMetrics.modernInspectorScrollerTopInset
        )
      } else {
        InspectorView(
          store: store,
          modernScrollerTopInset: LibraryShellMetrics.modernInspectorScrollerTopInset,
          usesSoftTopScrollEdge: rendersCompactModernContent,
          previewLoadingPolicy: .inspector(
            isLayoutTransitioning: isLibraryLayoutTransitioning
          ),
          previewContinuity: inspectorPreviewContinuity
        )
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if rendersCompactModernContent && !showsWorkshopDiscovery {
        LibraryStatusBar(store: store, matchesCompactToolbar: true)
      }
    }
    .background {
      ZStack {
        if rendersCompactModernContent {
          KeiraSidebarMaterial().ignoresSafeArea(.container, edges: .top)
        } else {
          modernPaneTint
        }

        KeiraInspectorDividerOffsetInstaller(
          topInset: LibraryShellMetrics.unifiedToolbarHeight,
          blockedResizeWidth: LibraryShellMetrics.resizeHandleWidth,
          hidesDivider: true
        )
        .frame(width: 0, height: 0)
      }
    }
  }

  @ViewBuilder
  private var modernSidebar: some View {
    SidebarView(
      store: store,
      discoveryStore: workshopDiscoveryStore,
      filterExpansionState: sidebarFilterExpansionState,
      destination: libraryDestinationBinding
    )
    .environment(\.sidebarHasDetachedToolbar, fullScreenState.isFullScreen)
    .background {
      ZStack {
        // The hosting controller reserves the unified-toolbar safe area for
        // the source-list rows. Extend only the material through that inset so
        // AppKit's titlebar backing cannot split the sidebar into two surfaces.
        KeiraSidebarMaterial()
          .ignoresSafeArea(.container, edges: .top)

        KeiraInspectorDividerOffsetInstaller(
          topInset: 0,
          blockedResizeWidth: 0,
          hidesDivider: true
        )
        .frame(width: 0, height: 0)
      }
    }
  }

  /// Xcode-style pane contrast that remains subordinate to the system-owned
  /// Liquid Glass material. Primary is adaptive: it gently brightens dark
  /// appearances and shades light appearances without imposing a fixed color.
  /// Extending through the top safe area keeps the unified titlebar and pane
  /// content on one continuous glass surface.
  private var modernPaneTint: some View {
    Color.primary.opacity(0.035)
      .ignoresSafeArea(.container, edges: .top)
  }

  @available(macOS 26.0, *)
  @ToolbarContentBuilder
  private var liquidGlassToolbar: some ToolbarContent {
    // Keep native glass groups intact. View Actions replaces the whole group
    // before AppKit can peel off individual buttons into a second menu.
    if showsFullModernToolbar {
      if toolbarLayout.showsHistory { workshopHistoryControls }
      if toolbarLayout.titleClearance > 0 {
        ToolbarItem(placement: .navigation) {
          FadingToolbarTitle(
            title: libraryTitle, subtitle: librarySubtitle, leading: showsWorkshopDiscovery ? 8 : 18,
            layout: toolbarLayout, search: searchGeometry
          )
          // Keep the slot occupied so the buttons stay put while a notice uses it.
          .opacity(noticeCoversTitle ? 0 : 1)
          .animation(.easeOut(duration: 0.12), value: noticeCoversTitle)
          .allowsHitTesting(!noticeCoversTitle)
          .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { toolbarTitleWidth = $0 }
        }
        .sharedBackgroundVisibility(.hidden)
      }
      ToolbarSpacer(.flexible, placement: .primaryAction)

      if toolbarLayout.showsSort {
        ToolbarItem(placement: .primaryAction) {
          sortMenu
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
      }
      if toolbarLayout.showsActions {
        ToolbarItemGroup(placement: .primaryAction) {
          modernPrimaryAction
          modernCompactBrowserButton
          modernInspectorButton
        }
      } else {
        ToolbarItem(placement: .primaryAction) {
          viewActionsMenu
        }
      }
    } else {
      ToolbarItem(placement: .principal) {
        Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
      }
      .sharedBackgroundVisibility(.hidden)
    }
  }

  /// Use the compact toolbar through both width-animation phases. The native
  /// toolbar remains 52 points tall, but a 420-point full action rail can never
  /// fit in the first/last frames of a 304-point compact window. Switching the
  /// full controls only at the stable full boundary prevents overflow without
  /// changing content geometry.
  private var showsFullModernToolbar: Bool {
    !resolvedModernPresentationPhase.showsCompactTitlebarControls
  }

  @available(macOS 26.0, *)
  @ViewBuilder
  private var modernTitlebarTrailingControls: some View {
    if showsFullModernToolbar {
      KeiraToolbarSearch(
        text: activeSearchText, expanded: $isToolbarSearchExpanded, prompt: searchPrompt,
        geometry: searchGeometry, onTransition: modernTitlebarGeometryRelay.setSearchExpanded
      )
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { searchGeometry.width = $0 }
        .onDisappear { searchGeometry.width = LibraryShellMetrics.unifiedToolbarControlDiameter }
        .padding(.leading, ToolbarSearchMotion.pressInset)
        .padding(.trailing, LibraryShellMetrics.unifiedToolbarTrailingInset)
    } else {
      GeometryReader { geometry in
        ZStack(alignment: .topLeading) {
          modernCompactNavigationControls
            .environment(\.sharesToolbarGlass, true)
            .glassEffect(.regular, in: Capsule())
            .frame(maxWidth: max(0, geometry.size.width - LibraryShellMetrics.trafficLightReservedWidth))
            .opacity(geometry.size.width >= LibraryShellMetrics.minimumCompactAccessoryWidth ? 1 : 0)
            .position(
              x: LibraryShellMetrics.compactTitlebarNavigationCenterX(
                accessoryWidth: geometry.size.width
              ),
              y: LibraryShellMetrics.unifiedToolbarHeight / 2
            )

          modernCompactBrowserButton
            .keiraCircularToolbarButtonStyle(fallbackStyle: .automatic)
            .position(
              x: LibraryShellMetrics.compactTitlebarTrailingControlCenterX(
                accessoryWidth: geometry.size.width
              ),
              y: LibraryShellMetrics.unifiedToolbarHeight / 2
            )
        }
        .frame(
          width: geometry.size.width,
          height: geometry.size.height,
          alignment: .topLeading
        )
      }
      .frame(
        height: LibraryShellMetrics.unifiedToolbarHeight,
        alignment: .topLeading
      )
    }
  }

  private var modernTitlebarTrailingControlsWidth: CGFloat {
    guard showsFullModernToolbar else {
      // Anchor to the inspector throughout the window animation, excluding
      // the traffic-light reservation even while the window is still wide.
      return LibraryShellMetrics.compactAccessoryWidth(for: compactPresentationWidth)
    }
    // The accessory owns the live width. Its host stays mounted while Search changes.
    return ToolbarSearchMotion.accessoryWidth(for: LibraryShellMetrics.unifiedToolbarControlDiameter)
  }

  private var modernTitlebarContentLeadingEdge: CGFloat? {
    guard showsFullModernToolbar else { return nil }
    return modernTitlebarGeometryRelay.contentLeadingEdge
      ?? (isSidebarPresented ? sidebarWidth : 0)
  }

  private var modernTitlebarControlsRevision: ModernTitlebarControlsRevision {
    ModernTitlebarControlsRevision(
      showsFullToolbar: showsFullModernToolbar,
      isCompactBrowserPresented: isCompactBrowserPresented,
      isPresentationTransitioning: resolvedModernPresentationPhase.isTransitioning,
      selectedProjectPositionTitle: showsFullModernToolbar ? "" : compactPosition,
      canSelectPreviousProject: !showsFullModernToolbar && canMovePrevious,
      canSelectNextProject: !showsFullModernToolbar && canMoveNext,
      showsWorkshopDiscovery: showsWorkshopDiscovery,
      searchPrompt: searchPrompt
    )
  }

  @ViewBuilder private var modernPrimaryAction: some View {
    if showsWorkshopDiscovery {
      modernDiscoverOpenButton
    } else {
      modernApplyOnSelectionButton
    }
  }

  @ToolbarContentBuilder
  private var workshopHistoryControls: some ToolbarContent {
    if showsWorkshopDiscovery {
      ToolbarItemGroup(placement: .navigation) {
        Button(action: workshopDiscoveryStore.goBack) {
          Label("Back", systemImage: "chevron.backward")
            .labelStyle(.iconOnly)
            // A standalone toolbar divider consumes a third button slot.
            .overlay {
              Rectangle()
                .fill(.separator)
                .frame(width: 1, height: 18)
                .offset(x: 18)
                .allowsHitTesting(false)
            }
        }
        .disabled(!workshopDiscoveryStore.canGoBack)
        .help("Back")
        Button("Forward", systemImage: "chevron.forward") { workshopDiscoveryStore.goForward() }
          .disabled(!workshopDiscoveryStore.canGoForward)
          .help("Forward")
      }
    }
  }

  private var viewActionsMenu: some View {
    Menu("View Actions", systemImage: "square.grid.3x2") {
      if showsWorkshopDiscovery && !toolbarLayout.showsHistory {
        Button("Back", action: workshopDiscoveryStore.goBack)
          .disabled(!workshopDiscoveryStore.canGoBack)
        Button("Forward", action: workshopDiscoveryStore.goForward)
          .disabled(!workshopDiscoveryStore.canGoForward)
        Divider()
      }
      if !toolbarLayout.showsSort {
        sortMenu
        Divider()
      }
      Button(isInspectorPresented ? "Hide Inspector" : "Show Inspector") {
        setInspectorPresented(!isInspectorPresented)
      }
      Button("Show Compact Browser") { setCompactBrowserPresented(true) }
        .disabled(!canOpenCompactBrowser || resolvedModernPresentationPhase.isTransitioning)
      Divider()
      if showsWorkshopDiscovery {
        Button("Open Workshop Page", action: openSelectedWorkshopItem)
          .disabled(workshopDiscoveryStore.selectedItem == nil)
      } else {
        Toggle("Apply on Single Click", isOn: Binding(
          get: { store.settings.appliesWallpaperOnSelection },
          set: { store.settings.appliesWallpaperOnSelection = $0 }
        ))
      }
    }
    .help("View Actions")
  }

  private var sortMenu: some View {
    Menu("Sort By", systemImage: "arrow.up.arrow.down") {
      if showsWorkshopDiscovery {
        WorkshopSortMenuItems(store: workshopDiscoveryStore, recommendations: workshopRecommendations)
      } else {
        LibrarySortMenuItems(store: store)
      }
    }
    .help(sortDescription)
    .accessibilityValue(sortDescription)
  }

  private var sortDescription: String {
    if !showsWorkshopDiscovery {
      let order = store.libraryQuery.sortDirection == .ascending ? "Ascending" : "Descending"
      return "Sort by \(store.libraryQuery.sortField.filterTitle), \(order)"
    }
    return workshopDiscoveryStore.orderDescription(recommendations: workshopRecommendations)
  }

  @ToolbarContentBuilder
  private var modernFallbackToolbar: some ToolbarContent {
    if rendersCompactModernContent {
      ToolbarItem(placement: .principal) {
        modernCompactNavigationControls
      }

      ToolbarItem(placement: .primaryAction) {
        modernCompactBrowserButton
      }
    } else {
      ToolbarItem(placement: .navigation) {
        Button(isSidebarPresented ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.leading") {
          setSidebarPresented(!isSidebarPresented)
        }
        .help(isSidebarPresented ? "Hide sidebar" : "Show sidebar")
      }
      workshopHistoryControls
      ToolbarItemGroup(placement: .primaryAction) {
        sortMenu
        modernPrimaryAction
        modernCompactBrowserButton
        modernInspectorButton
      }
    }
  }

  @available(macOS 26.0, *)
  private var modernSidebarTitlebarButton: some View {
    Button {
      setSidebarPresented(!isSidebarPresented)
    } label: {
      Label(
        showsWorkshopDiscovery ? "Toggle Discover Filters" : "Toggle Library Sidebar",
        systemImage: "sidebar.leading"
      )
      .labelStyle(.iconOnly)
      .modifier(TitlebarSymbolActivity())
      .font(.system(size: 17))
      .frame(width: LibraryShellMetrics.unifiedToolbarControlDiameter,
             height: LibraryShellMetrics.unifiedToolbarControlDiameter)
      .contentShape(Circle())
    }
    .buttonStyle(TitlebarAccessoryButtonStyle())
    .help(
      showsWorkshopDiscovery
        ? "Show or hide Discover filters"
        : "Show or hide the library sidebar"
    )
  }

  private var modernApplyOnSelectionButton: some View {
    Button {
      store.settings.appliesWallpaperOnSelection.toggle()
    } label: {
      Label(
        "Apply on Single Click",
        systemImage: store.settings.appliesWallpaperOnSelection ? "bolt.fill" : "bolt"
      )
      .labelStyle(.iconOnly)
      .modifier(GroupedToolbarHighlight())
    }
    .help(
      store.settings.appliesWallpaperOnSelection
        ? "Single-click applies wallpapers. Turn this off to select first; double-click still applies."
        : "Single-click selects only. Double-click a wallpaper to apply it."
    )
    .accessibilityLabel("Apply wallpaper with one click")
    .accessibilityValue(store.settings.appliesWallpaperOnSelection ? "On" : "Off")
  }

  private var modernDiscoverOpenButton: some View {
    Button(action: openSelectedWorkshopItem) {
      Label("Open Workshop Page", systemImage: "arrow.up.forward.app")
        .labelStyle(.iconOnly)
        .modifier(GroupedToolbarHighlight())
    }
    .disabled(workshopDiscoveryStore.selectedItem == nil)
    .help("Open the selected Workshop page")
  }

  private var modernInspectorButton: some View {
    Button {
      setInspectorPresented(!isInspectorPresented)
    } label: {
      Label(isInspectorPresented ? "Hide Inspector" : "Show Inspector", systemImage: "sidebar.trailing")
        .labelStyle(.iconOnly)
        .modifier(GroupedToolbarHighlight())
    }
    .help(isInspectorPresented ? "Hide inspector" : "Show inspector")
  }

  private var canOpenCompactBrowser: Bool {
    guard showsWorkshopDiscovery else { return true }
    if workshopDiscoveryStore.isBrowsingCollections || workshopDiscoveryStore.selectedItem?.isCollection == true { return false }
    // Avoid flattening every shelf on each live window resize.
    if workshopDiscoveryStore.remoteItems.contains(where: { !$0.isCollection }) { return true }
    return !workshopDiscoveryStore.inspectableItems.isEmpty
  }

  private var modernCompactBrowserButton: some View {
    let isRenderedCompact = !showsFullModernToolbar

    return Button {
      setCompactBrowserPresented(!isCompactBrowserPresented)
    } label: {
      Label(
        isRenderedCompact ? (showsWorkshopDiscovery ? "Show Discover Grid" : "Show Full Library") : "Show Compact Browser",
        systemImage: isRenderedCompact ? "chevron.left.2" : "chevron.right.2"
      )
      .labelStyle(.iconOnly)
      .modifier(GroupedToolbarHighlight(active: !isRenderedCompact))
    }
    .disabled(resolvedModernPresentationPhase.isTransitioning || (!isRenderedCompact && !canOpenCompactBrowser))
    .help(
      isRenderedCompact
        ? (showsWorkshopDiscovery ? "Return to Discover" : "Expand to the full wallpaper library")
        : "Collapse to the compact wallpaper sidebar"
    )
  }

  private var compactPosition: String {
    guard showsWorkshopDiscovery else { return store.selectedProjectPositionTitle }
    return "\((workshopDiscoveryStore.selectedIndex ?? -1) + 1) of \(workshopDiscoveryStore.inspectableItems.count)"
  }

  private var canMovePrevious: Bool {
    showsWorkshopDiscovery ? workshopDiscoveryStore.neighbor(-1) != nil : store.canSelectPreviousVisibleProject
  }

  private var canMoveNext: Bool {
    showsWorkshopDiscovery ? workshopDiscoveryStore.neighbor(1) != nil : store.canSelectNextVisibleProject
  }

  private func moveWallpaper(_ offset: Int) {
    if showsWorkshopDiscovery {
      if let item = workshopDiscoveryStore.neighbor(offset) {
        if isCompactBrowserPresented {
          workshopDiscoveryStore.selectedItem = item
        } else {
          selectDiscoveredItem(item)
        }
      }
    } else if offset < 0 {
      store.selectPreviousVisibleProject()
    } else {
      store.selectNextVisibleProject()
    }
  }

  private var modernPreviousWallpaperButton: some View {
    Button {
      moveWallpaper(-1)
    } label: {
      Label("Previous Wallpaper", systemImage: "chevron.left")
        .labelStyle(.iconOnly)
    }
    .keiraCircularToolbarButtonStyle(fallbackStyle: .automatic)
    .accessibilityIdentifier(KeiraTitlebarDoubleClickGate.previousWallpaper)
    .disabled(!canMovePrevious)
    .help("Previous wallpaper (Left Arrow)")
  }

  private var modernNextWallpaperButton: some View {
    Button {
      moveWallpaper(1)
    } label: {
      Label("Next Wallpaper", systemImage: "chevron.right")
        .labelStyle(.iconOnly)
    }
    .keiraCircularToolbarButtonStyle(fallbackStyle: .automatic)
    .accessibilityIdentifier(KeiraTitlebarDoubleClickGate.nextWallpaper)
    .disabled(!canMoveNext)
    .help("Next wallpaper (Right Arrow)")
  }

  private var modernCompactNavigationControls: some View {
    HStack(spacing: 2) {
      modernPreviousWallpaperButton

      // Keep both click targets stationary at 9 → 10, 99 → 100, etc.
      let count = showsWorkshopDiscovery ? workshopDiscoveryStore.inspectableItems.count : store.visibleProjects.count
      ZStack {
        Text("\(count) of \(count)").hidden().accessibilityHidden(true)
        Text(compactPosition)
          .contentTransition(.numericText())
          .accessibilityLabel("Wallpaper \(compactPosition)")
      }
      .font(.subheadline.weight(.semibold).monospacedDigit())
      .lineLimit(1)
      .minimumScaleFactor(0.75)

      modernNextWallpaperButton
    }
  }

  private var libraryTitle: String {
    if showsWorkshopDiscovery {
      return workshopDiscoveryStore.destinationTitle ?? "Wallpapers"
    }
    if let playlistID = store.selectedLibraryPlaylistID,
      let playlist = store.playlist(withID: playlistID)
    {
      return playlist.name
    }
    return store.libraryFilter.title
  }

  private var librarySubtitle: String {
    if showsWorkshopDiscovery {
      if !workshopDiscoveryStore.translatedMatches.isEmpty {
        return "\(workshopDiscoveryStore.total.formatted()) on Steam + \(workshopDiscoveryStore.translatedMatches.count) translated"
      }
      if workshopDiscoveryStore.total > 0 {
        let total = workshopDiscoveryStore.total
        let noun = workshopDiscoveryStore.isBrowsingCollections ? "collection" : "wallpaper"
        return "\(total.formatted()) \(noun)\(total == 1 ? "" : "s")"
      }
      return "Wallpaper Engine Workshop"
    }
    let visible = store.visibleProjects.count
    let total = store.selectedLibrarySourceProjectCount
    if visible == total {
      return "\(total) wallpaper\(total == 1 ? "" : "s")"
    }
    return "\(visible) of \(total) wallpapers"
  }

  // Calculate the endpoint once and skip intermediate column counts.
  private var paneTransitionWidth: CGFloat? {
    guard isSidebarVisibilityTransitioning || isInspectorVisibilityTransitioning,
      let window = fullScreenState.window else { return nil }
    let sidebar = isSidebarPresented ? sidebarWidth : 0
    let inspector = isInspectorPresented ? resolvedModernInspectorWidth : 0
    return max(LibraryShellMetrics.minimumLibraryContentWidth,
               max(window.frame.width, expandedMinimumContentWidth) - sidebar - inspector)
  }

  @ViewBuilder
  private var libraryColumn: some View {
    VStack(spacing: 0) {
      if showsWorkshopDiscovery {
        SteamWorkshopDiscoverView(
          store: workshopDiscoveryStore,
          library: store,
          openSteamSettings: {
            menuNavigation.settings = .steam
            presentSettings()
          },
          onSelect: selectDiscoveredItem
        )
        .environment(\.workshopLayoutTransitioning, isLibraryLayoutTransitioning || rendersCompactModernContent)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        LibraryGridViewport(
          store: store,
          isLiveResizing: isWindowResizing || isDividerDragging,
          isLayoutTransitioning: rendersCompactModernContent || isLibraryLayoutTransitioning,
          paneTransitionWidth: paneTransitionWidth
        )
        // The scroll view needs the full titlebar area for color diffusion.
        // Its hosting view applies the window's inset to the scroll content.
        .ignoresSafeArea(.container, edges: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }

      Divider()
      VStack(spacing: 0) {
        if !showsWorkshopDiscovery {
          PlaylistTrayView(store: store, isExpanded: $isPlaylistTrayExpanded)
        }
        GeometryReader { viewport in
          LibraryStatusBar(store: store, gridWidth: viewport.size.width)
        }
        .frame(height: LibraryShellMetrics.libraryStatusBarHeight)
      }
      .background(.bar)
    }
  }

  private var minimumContentWidth: CGFloat {
    if isCompactBrowserPresented {
      return LibraryShellMetrics.minimumModernCompactContentWidth
    }
    return LibraryShellMetrics.minimumModernExpandedContentWidth(
      isSidebarPresented: isSidebarPresented,
      isInspectorPresented: isInspectorPresented
    )
  }

  private var expandedMinimumContentWidth: CGFloat {
    LibraryShellMetrics.minimumModernExpandedContentWidth(
      isSidebarPresented: isSidebarPresented,
      isInspectorPresented: isInspectorPresented
    )
  }

  private var presentationMinimumContentWidth: CGFloat {
    // AppKit owns modern expanded-mode and pane constraints. Full mode needs
    // only the library's intrinsic floor here; compact mode needs its toolbar-
    // safe floor. Keeping each transition on its source-side floor prevents
    // SwiftUI from selecting a competing window-growth anchor mid-animation.
    switch resolvedModernPresentationPhase {
    case .full, .collapsing:
      return LibraryShellMetrics.minimumLibraryContentWidth
    case .compact, .expanding:
      return LibraryShellMetrics.minimumModernCompactContentWidth
    }
  }

  private var minimumContentHeight: CGFloat {
    if isCompactBrowserPresented {
      // The AppKit bridge enforces the width-dependent compact height on every
      // live-resize event. Publishing the persisted width's height through
      // SwiftUI here made a newly narrowed window retain the previous wider
      // minimum until mouse-up, producing the resize snap the user saw.
      return LibraryShellMetrics.minimumModernCompactContentHeight(
        for: LibraryShellMetrics.minimumModernCompactContentWidth
      )
    }

    return LibraryShellMetrics.minimumExpandedContentHeight
  }

  private var appKitMinimumContentHeight: CGFloat {
    if isCompactBrowserPresented {
      return LibraryShellMetrics.minimumModernCompactWindowHeight(
        for: compactPresentationWidth
      )
    }
    return LibraryShellMetrics.minimumModernExpandedWindowHeight
  }

  private var maximumContentWidth: CGFloat? {
    LibraryShellMetrics.maximumContentWidth(isCompact: isCompactBrowserPresented)
  }

  private var frozenExpandedContentWidth: CGFloat {
    max(CGFloat(storedExpandedContentWidth), expandedMinimumContentWidth)
  }

  private func recordViewportWidth(_ viewportWidth: CGFloat) {
    guard viewportWidth.isFinite,
      viewportWidth > 0,
      !freezesExpandedContentWidth
    else { return }

    guard !isCompactBrowserPresented, !fullScreenState.isFullScreen else { return }

    storedExpandedContentWidth = Double(max(viewportWidth, expandedMinimumContentWidth))
  }

  private func setCompactBrowserPresented(_ isPresented: Bool) {
    guard isCompactBrowserPresented != isPresented,
      !resolvedModernPresentationPhase.isTransitioning,
      !freezesExpandedContentWidth
    else { return }

    if isPresented {
      guard !fullScreenState.exitBeforeCompacting() else { return }
      // During a native fullscreen exit the last geometry callback may
      // precede didExitFullScreen. Pin the actual restored window, not a
      // stale fullscreen proposal from scene storage.
      if let window = fullScreenState.window {
        storedExpandedContentWidth = Double(window.contentRect(forFrameRect: window.frame).width)
      }
      if showsWorkshopDiscovery {
        guard canOpenCompactBrowser, let item = workshopDiscoveryStore.selectedItem ?? workshopDiscoveryStore.inspectableItems.first else { return }
        workshopDiscoveryStore.selectedItem = item
      } else {
        store.ensureVisibleProjectIsSelected()
      }
    }
    let transitionInspectorWidth = compactPresentationWidth
    freezesExpandedContentWidth = true

    var modeTransaction = Transaction(animation: nil)
    modeTransaction.disablesAnimations = true
    withTransaction(modeTransaction) {
      if isPresented { isToolbarSearchExpanded = false }
      compactTransitionInspectorWidth = transitionInspectorWidth
      modernPresentationPhase = isPresented ? .collapsing : .expanding
      isCompactBrowserPresented = isPresented
    }
  }

  private func completeWindowModeTransition(isCompact: Bool) {
    guard isCompactBrowserPresented == isCompact else { return }

    var transaction = Transaction(animation: nil)
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      if let compactTransitionInspectorWidth {
        let resolvedWidth = LibraryShellMetrics.resolvedModernInspectorWidth(
          storedWidth: Double(compactTransitionInspectorWidth),
          measuredWidth: nil,
          frozenWidth: nil
        )
        storedInspectorWidth = Double(resolvedWidth)
        modernInspectorWidthCache.measuredWidth = resolvedWidth
      }
      modernPresentationPhase = .stable(isCompact: isCompact)
    }

    // Release the width pin after the final native window layout.
    DispatchQueue.main.async {
      guard isCompactBrowserPresented == isCompact,
        resolvedModernPresentationPhase == .stable(isCompact: isCompact)
      else { return }

      var releaseTransaction = Transaction(animation: nil)
      releaseTransaction.disablesAnimations = true
      withTransaction(releaseTransaction) {
        compactTransitionInspectorWidth = nil
        freezesExpandedContentWidth = false
      }
    }
  }

  private var sidebarWidth: CGFloat {
    LibraryShellMetrics.sidebarWidth(storedSidebarWidth)
  }

  private var modernInspectorMinimumColumnWidth: CGFloat {
    frozenModernInspectorWidth ?? LibraryShellMetrics.minimumModernInspectorWidth
  }

  private var modernInspectorMaximumColumnWidth: CGFloat {
    frozenModernInspectorWidth ?? LibraryShellMetrics.maximumInspectorWidth
  }

  private var compactPresentationWidth: CGFloat {
    if let compactTransitionInspectorWidth {
      return compactTransitionInspectorWidth
    }
    if isCompactBrowserPresented {
      return LibraryShellMetrics.resolvedModernInspectorWidth(
        storedWidth: storedInspectorWidth,
        measuredWidth: nil,
        frozenWidth: nil
      )
    }
    return resolvedModernInspectorWidth
  }

  private var resolvedModernInspectorWidth: CGFloat {
    LibraryShellMetrics.resolvedModernInspectorWidth(
      storedWidth: storedInspectorWidth,
      measuredWidth: modernInspectorWidthCache.measuredWidth,
      frozenWidth: frozenModernInspectorWidth
    )
  }

  private func recordModernInspectorWidth(_ width: CGFloat) {
    let cache = modernInspectorWidthCache
    guard cache.measuredWidth.map({ abs($0 - width) > 0.5 }) ?? true else { return }
    cache.measuredWidth = width

    // Window resizing and native split-view redistribution must not replace
    // the user's preferred inspector width. Only a real divider drag commits
    // a new ideal, after the pointer has been released and layout has settled.
    guard NSEvent.pressedMouseButtons != 0,
      NSApp.currentEvent?.type == .leftMouseDragged,
      !(NSApp.keyWindow?.inLiveResize ?? false)
    else { return }

    cache.observedDividerDrag = true
    cache.settlementGeneration += 1
    settleModernInspectorWidth(
      generation: cache.settlementGeneration,
      after: 0.12
    )
  }

  private func settleModernInspectorWidth(
    generation: Int,
    after delay: TimeInterval
  ) {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
      let cache = modernInspectorWidthCache
      guard cache.settlementGeneration == generation,
        cache.observedDividerDrag
      else { return }

      guard NSEvent.pressedMouseButtons == 0 else {
        settleModernInspectorWidth(generation: generation, after: 0.05)
        return
      }

      cache.observedDividerDrag = false
      guard let measuredWidth = cache.measuredWidth else { return }
      let settledWidth = LibraryShellMetrics.resolvedModernInspectorWidth(
        storedWidth: Double(measuredWidth),
        measuredWidth: nil,
        frozenWidth: nil
      )
      guard abs(CGFloat(storedInspectorWidth) - settledWidth) > 0.5 else { return }

      var transaction = Transaction(animation: nil)
      transaction.disablesAnimations = true
      withTransaction(transaction) {
        storedInspectorWidth = Double(settledWidth)
      }
    }
  }

  private func setSidebarPresented(_ isPresented: Bool) {
    guard isSidebarPresented != isPresented else { return }

    guard !isSidebarVisibilityTransitioning else { return }
    let transitionGeneration = sidebarVisibilityTransitionGeneration + 1

    // AppKit owns the animated divider transaction. Pin the inspector's
    // current thickness until that native transaction completes so adaptive
    // inspector content never receives a transient width proposal.
    var preparation = Transaction(animation: nil)
    preparation.disablesAnimations = true
    withTransaction(preparation) {
      sidebarVisibilityTransitionGeneration = transitionGeneration
      isSidebarVisibilityTransitioning = true
      frozenModernInspectorWidth =
        isInspectorPresented
        ? resolvedModernInspectorWidth
        : nil
      isSidebarPresented = isPresented
    }
  }

  private func setInspectorPresented(_ isPresented: Bool) {
    guard isInspectorPresented != isPresented else { return }

    guard !isInspectorVisibilityTransitioning else { return }
    let transitionGeneration = inspectorVisibilityTransitionGeneration + 1
    var preparation = Transaction(animation: nil)
    preparation.disablesAnimations = true
    withTransaction(preparation) {
      inspectorVisibilityTransitionGeneration = transitionGeneration
      isInspectorVisibilityTransitioning = true
      isInspectorPresented = isPresented
    }
  }

  private func completeSidebarVisibilityTransition() {
    var transaction = Transaction(animation: nil)
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      frozenModernInspectorWidth = nil
      isSidebarVisibilityTransitioning = false
    }
  }

  private func completeInspectorVisibilityTransition() {
    var transaction = Transaction(animation: nil)
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      isInspectorVisibilityTransitioning = false
    }
  }

  private func synchronizePanelRevealWithoutAnimation() {
    var transaction = Transaction(animation: nil)
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      modernPresentationPhase = .stable(isCompact: isCompactBrowserPresented)
      isSidebarVisibilityTransitioning = false
      isInspectorVisibilityTransitioning = false
    }
  }

  private var isLibraryLayoutTransitioning: Bool {
    return isWindowResizing || isDividerDragging
      || resolvedModernPresentationPhase.isTransitioning
      || isSidebarVisibilityTransitioning
      || isInspectorVisibilityTransitioning
  }

  private func presentSettings() {
    if !ApplicationPresentationController.shared.activateExistingWorkspace(.settings) {
      ApplicationPresentationController.shared.prepareToPresentWorkspace()
      openWindow(id: "settings")
    }
  }

  private func selectDiscoveredItem(_ item: SteamWorkshopItem) {
    workshopDiscoveryStore.selectedItem = item
    if !isInspectorPresented {
      setInspectorPresented(true)
    }
  }

  private func openSelectedWorkshopItem() {
    guard let item = workshopDiscoveryStore.selectedItem else { return }
    SteamWorkshopItemOpener.open(item)
  }

}

private struct FadingToolbarTitle: View {
  let title: String
  let subtitle: String
  let leading: CGFloat
  let layout: LibraryShellMetrics.NativeToolbarLayout
  let search: ToolbarSearchGeometry

  var body: some View {
    let opacity = layout.titleOpacity(searchWidth: search.width)
    LibraryToolbarTitle(title: title, subtitle: subtitle)
      .shadow(color: Color(nsColor: .textBackgroundColor).opacity(0.85), radius: 2)
      .padding(.leading, leading)
      .opacity(opacity)
      // Release the native toolbar slot only after the last visible frame.
      .frame(width: opacity == 0 ? 1 : nil, alignment: .leading)
      .allowsHitTesting(opacity > 0)
      .accessibilityHidden(opacity == 0)
  }
}

/// Let AppKit ask for the intrinsic width of both lines before the flexible
/// toolbar spacer absorbs surplus space. Long collection names can still shrink.
struct LibraryToolbarTitle: View {
  let title: String
  let subtitle: String

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(title).font(.title3.bold())
      Text(subtitle).font(.caption).foregroundStyle(.secondary)
    }
    .lineLimit(1)
    .frame(maxWidth: 320, alignment: .leading)
    .help("\(title)\n\(subtitle)")
    .accessibilityElement(children: .combine)
  }
}

private struct LibraryGridZoom: View {
  @AppStorage(LibraryGridMetrics.zoomKey) private var width = Double(LibraryGridMetrics.idealCellWidth)

  let stops: LibraryGridMetrics.ZoomStops

  var body: some View {
    let index = stops.index(for: width)
    let count = stops.most - index
    let summary = count == 1 ? "1 column" : "\(count) columns"
    HStack(spacing: 4) {
      endpoint("Smallest thumbnails", size: 9, index: 0)
      Slider(
        value: Binding(
          get: { Double(stops.index(for: width)) },
          set: { select(Int($0.rounded())) }
        ),
        in: 0...Double(stops.lastIndex),
        step: 1
      ) {
        Text("Thumbnail size")
      }
      .labelsHidden()
      .controlSize(.small)
      .tint(.secondary)
      .frame(width: 96)
      .accessibilityValue(summary)
      .help("Thumbnail size · \(summary)")
      endpoint("Largest thumbnails", size: 14, index: stops.lastIndex)
    }
    .foregroundStyle(.secondary)
  }

  private func select(_ index: Int) {
    guard index != stops.index(for: width) else { return }
    width = stops.preferredWidth(at: index)
  }

  private func endpoint(_ title: String, size: CGFloat, index: Int) -> some View {
    Button {
      select(index)
    } label: {
      Image(systemName: "square.grid.2x2")
        .font(.system(size: size, weight: .medium))
        .frame(width: 22, height: 24)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(title)
    .help(title)
  }
}

struct LibraryStatusBar: View {
  @Bindable var store: WallpaperStore
  var matchesCompactToolbar = false
  var gridWidth: CGFloat = 0

  var body: some View {
    HStack(spacing: 8) {
      HStack(spacing: 6) {
        Image(systemName: store.statusSystemImage)
          .font(.system(size: 12))
          .accessibilityHidden(true)
        Text(store.statusTitle)
          .lineLimit(1)
      }
      .foregroundStyle(.secondary)
      .help(store.statusTitle)
      Spacer()
      if !store.searchText.isEmpty && store.titleIndex.isIndexing {
        ProgressView().controlSize(.small).help("Checking translated titles…")
      }
      if matchesCompactToolbar {
        Text(resultSummary).foregroundStyle(.secondary)
      } else {
        let stops = LibraryGridMetrics.ZoomStops(for: gridWidth)
        if stops.lastIndex > 0 {
          ViewThatFits(in: .horizontal) {
            LibraryGridZoom(stops: stops).fixedSize()
            Color.clear.frame(width: 0, height: 0)
          }
        }
      }
    }
    .font(.caption)
    .padding(.horizontal, matchesCompactToolbar ? 12 : LibraryGridMetrics.horizontalInset)
    .frame(height: LibraryShellMetrics.libraryStatusBarHeight)
    .background {
      if matchesCompactToolbar {
        KeiraModernBarBackdrop(separatorAlignment: .top)
      }
    }
  }

  private var resultSummary: String {
    let visible = store.visibleProjects.count
    let total = store.selectedLibrarySourceProjectCount
    if visible == total {
      return "\(total) wallpaper\(total == 1 ? "" : "s")"
    }
    return "\(visible) of \(total) wallpapers"
  }
}

/// A shared adaptive backdrop keeps the compact titlebar and status bar on the
/// same material while placing their separators against the document content.
private struct KeiraModernBarBackdrop: View {
  let separatorAlignment: Alignment

  var body: some View {
    Rectangle()
      .fill(.regularMaterial)
      .overlay(alignment: separatorAlignment) {
        Rectangle()
          .fill(.separator.opacity(0.55))
          .frame(height: 1)
      }
  }
}
