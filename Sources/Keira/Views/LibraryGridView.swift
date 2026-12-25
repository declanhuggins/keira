import AppKit
import SwiftUI

enum LibraryGridMetrics {
  static let horizontalInset: CGFloat = 16
  static let spacing: CGFloat = 12
  static let idealCellWidth: CGFloat = 248
  static let zoomRange = 144.0...352.0
  static let zoomKey = "library.grid.preferredWidth"
  static let minimumCellWidth: CGFloat = 180
  static let minimumContainerWidth = minimumCellWidth + (2 * horizontalInset)

  /// The thumb moves toward larger thumbnails as the number of columns falls.
  /// Keep the stored preference in points so resizing still reflows the grid.
  struct ZoomStops {
    let containerWidth: CGFloat
    let fewest: Int
    let most: Int

    init(for width: CGFloat) {
      containerWidth = width
      fewest = columnCount(for: width, preferredWidth: zoomRange.upperBound)
      most = columnCount(for: width, preferredWidth: zoomRange.lowerBound)
    }

    var lastIndex: Int { most - fewest }

    func index(for preferredWidth: Double) -> Int {
      most - columnCount(for: containerWidth, preferredWidth: preferredWidth)
    }

    func preferredWidth(at index: Int) -> Double {
      if index <= 0 { return zoomRange.lowerBound }
      if index >= lastIndex { return zoomRange.upperBound }
      let count = CGFloat(most - index)
      let span = containerWidth - 2 * horizontalInset + spacing
      let target = span / count - spacing
      // Below the regular minimum the grid floors the fit ratio. Aim
      // inside that interval so a fractional point can't drop a column.
      return target < minimumCellWidth ? span / (count + 0.5) - spacing : target
    }
  }

  static func columnCount(for containerWidth: CGFloat, preferredWidth: CGFloat = idealCellWidth) -> Int {
    let target = min(max(preferredWidth, zoomRange.lowerBound), zoomRange.upperBound)
    let usableWidth = max(0, containerWidth - (2 * horizontalInset))
    let countNearIdeal = max(
      1,
      Int(((usableWidth + spacing) / (target + spacing)).rounded())
    )
    let countSupportedAtMinimum = max(
      1,
      Int(((usableWidth + spacing) / (min(target, minimumCellWidth) + spacing)).rounded(.down))
    )
    return min(countNearIdeal, countSupportedAtMinimum)
  }

  /// Keep the wider column count for the slide. Give its flexible tracks
  /// enough horizontal room to match the real tile width at both ends,
  /// clipping the extra columns at the moving divider.
  struct Reflow: Equatable {
    let narrow: CGFloat
    let wide: CGFloat
    let destination: CGFloat
    private let narrowLayoutWidth: CGFloat

    init?(from: CGFloat, to: CGFloat, preferredWidth: CGFloat) {
      guard from.isFinite, to.isFinite, min(from, to) > 0, abs(from - to) > 1 else { return nil }
      destination = to
      narrow = min(from, to)
      wide = max(from, to)
      let extraColumns = LibraryGridMetrics.columnCount(for: wide, preferredWidth: preferredWidth)
        - LibraryGridMetrics.columnCount(for: narrow, preferredWidth: preferredWidth)
      let pitch = LibraryGridMetrics.cellWidth(for: narrow, preferredWidth: preferredWidth)
        + LibraryGridMetrics.spacing
      narrowLayoutWidth = narrow + CGFloat(extraColumns) * pitch
    }

    func layoutFrame(in viewport: CGRect) -> CGRect {
      let progress = min(1, max(0, (viewport.width - narrow) / (wide - narrow)))
      var frame = viewport
      // Resize the grid, never its rendered pixels. The scroll view must
      // always reach the footer and card overlays keep their point sizes.
      frame.size.width = narrowLayoutWidth + (wide - narrowLayoutWidth) * progress
      return frame
    }
  }

  // A grid can first appear while layout measurements are frozen.
  // Use the first layout proposal immediately. Once measured, avoid reading
  // geometry on each drag tick so only column boundaries rebuild the grid.
  static func layoutWidth(settled: CGFloat, proposed: @autoclosure () -> CGFloat) -> CGFloat {
    if settled > 0 { return settled }
    let width = proposed()
    return width.isFinite ? max(0, width) : 0
  }

  // Flexible tracks resize with the proposal. Only a column boundary needs
  // to invalidate the grid hierarchy while the mouse is down.
  enum Measurement: Equatable {
    case live(columns: Int)
    case settled(CGSize)
    case frozen

    static func resolve(_ size: CGSize, preferredWidth: CGFloat,
                        live: Bool, transitioning: Bool) -> Self {
      if live {
        return .live(columns: LibraryGridMetrics.columnCount(
          for: size.width, preferredWidth: preferredWidth))
      }
      return transitioning ? .frozen : .settled(size)
    }
  }

  static func columns(
    for containerWidth: CGFloat,
    preferredWidth: CGFloat = idealCellWidth,
    freezesCellWidth: Bool = false
  ) -> [GridItem] {
    let size: GridItem.Size =
      freezesCellWidth
      ? .fixed(cellWidth(for: containerWidth, preferredWidth: preferredWidth))
      : .flexible(minimum: 0, maximum: .infinity)
    return Array(
      repeating: GridItem(
        size,
        spacing: spacing,
        alignment: .top
      ),
      count: columnCount(for: containerWidth, preferredWidth: preferredWidth)
    )
  }

  static func cellWidth(for containerWidth: CGFloat, preferredWidth: CGFloat = idealCellWidth) -> CGFloat {
    let count = columnCount(for: containerWidth, preferredWidth: preferredWidth)
    let usableWidth = max(
      0,
      containerWidth
        - (2 * horizontalInset)
        - (CGFloat(count - 1) * spacing)
    )
    return usableWidth / CGFloat(count)
  }

  static func liveColumns(_ count: Int) -> [GridItem] {
    Array(repeating: GridItem(.flexible(minimum: 0), spacing: spacing, alignment: .top),
          count: count)
  }
}

/// A single scroll-level signal keeps per-cell preview work out of AppKit's
/// scrolling path. `isScrolling` is deliberately narrower than
/// `permitsPreviewUpgrades`: GIF playback resumes when scrolling stops, while
/// high-resolution decoding and new GIF mounts wait for a short idle grace.
struct LibraryGridScrollActivity: Equatable {
  var isScrolling: Bool
  var permitsPreviewUpgrades: Bool
  var idleGeneration: UInt64

  static let idle = LibraryGridScrollActivity(
    isScrolling: false,
    permitsPreviewUpgrades: true,
    idleGeneration: 0
  )
}

private struct LibraryGridLayoutSettleRequest: Hashable {
  let viewportSize: CGSize
  let isExternallyTransitioning: Bool
}

enum LibraryGridScrollTiming {
  /// Bounds notifications cover wheel, trackpad, momentum, and programmatic
  /// scrolling. This debounce supplies an end event when AppKit does not emit
  /// `didEndLiveScrollNotification` for a particular input path.
  static let movementEndDebounce: TimeInterval = 0.09
  static let previewUpgradeGrace: TimeInterval = 0.18
}

/// Value-semantic preview policy. The inspector uses `immediate`; library cards
/// use `library(...)` so root updates can be equatable-gated without hiding a
/// meaningful scroll or layout transition.
struct ProjectPreviewLoadingPolicy: Equatable, Hashable, Sendable {
  let permitsHighResolution: Bool
  let permitsAnimatedMount: Bool
  let pausesAnimatedPlayback: Bool
  let mountsAnimatedPreviewSynchronously: Bool
  let animatedMountDelayMilliseconds: Int

  static let immediate = ProjectPreviewLoadingPolicy(
    permitsHighResolution: true,
    permitsAnimatedMount: true,
    pausesAnimatedPlayback: false,
    mountsAnimatedPreviewSynchronously: false,
    animatedMountDelayMilliseconds: 0
  )

  static func inspector(isLayoutTransitioning: Bool) -> Self {
    ProjectPreviewLoadingPolicy(
      permitsHighResolution: !isLayoutTransitioning,
      permitsAnimatedMount: !isLayoutTransitioning,
      pausesAnimatedPlayback: isLayoutTransitioning,
      mountsAnimatedPreviewSynchronously: false,
      animatedMountDelayMilliseconds: 0
    )
  }

  static func library(
    activity: LibraryGridScrollActivity,
    projectID: String,
    isLayoutTransitioning: Bool,
    layoutPreviewUpgradesAreSettled: Bool
  ) -> Self {
    let permitsUpgrades =
      activity.permitsPreviewUpgrades
      && !isLayoutTransitioning
      && layoutPreviewUpgradesAreSettled
    return ProjectPreviewLoadingPolicy(
      permitsHighResolution: permitsUpgrades,
      permitsAnimatedMount: permitsUpgrades,
      pausesAnimatedPlayback: activity.isScrolling || isLayoutTransitioning,
      mountsAnimatedPreviewSynchronously: false,
      animatedMountDelayMilliseconds: animatedMountDelay(for: projectID)
    )
  }

  /// Stable buckets avoid a thundering herd of main-thread AppKit GIF mounts
  /// when a scroll settles. Swift's randomized `hashValue` is intentionally not
  /// used so the scheduling order stays deterministic across launches.
  static func animatedMountDelay(for projectID: String) -> Int {
    var hash: UInt64 = 14_695_981_039_346_656_037
    for byte in projectID.utf8 {
      hash ^= UInt64(byte)
      hash &*= 1_099_511_628_211
    }
    let bucket = Int(hash % 7)
    return bucket * 18
  }
}

enum LibraryGridNavigationDirection: Equatable {
  case left
  case right
  case up
  case down
}

enum LibraryGridNavigation {
  static func destinationIndex(
    from currentIndex: Int?,
    direction: LibraryGridNavigationDirection,
    itemCount: Int,
    columnCount: Int
  ) -> Int? {
    guard itemCount > 0 else { return nil }
    guard let currentIndex, (0..<itemCount).contains(currentIndex) else {
      return 0
    }

    let columnCount = max(1, columnCount)
    switch direction {
    case .left:
      return currentIndex > 0 ? currentIndex - 1 : nil
    case .right:
      return currentIndex < itemCount - 1 ? currentIndex + 1 : nil
    case .up:
      return currentIndex >= columnCount ? currentIndex - columnCount : nil
    case .down:
      let lastRow = (itemCount - 1) / columnCount
      guard currentIndex / columnCount < lastRow else { return nil }
      return min(currentIndex + columnCount, itemCount - 1)
    }
  }
}

enum LibraryEmptyStateLayout {
  static let horizontalInset: CGFloat = 16
  static let verticalInset: CGFloat = 16
  static let maximumContentWidth: CGFloat = 520

  static func contentWidth(for containerWidth: CGFloat) -> CGFloat {
    min(
      maximumContentWidth,
      max(0, containerWidth - (2 * horizontalInset))
    )
  }
}

struct LibraryEmptyStateAction {
  let title: String
  let systemImage: String
  let perform: () -> Void
}

struct LibraryEmptyState: View {
  let title: String
  let systemImage: String
  let description: String
  let actions: [LibraryEmptyStateAction]
  let refresh: @Sendable () async -> Void

  var body: some View {
    GeometryReader { geometry in
      let contentWidth = LibraryEmptyStateLayout.contentWidth(
        for: geometry.size.width
      )
      let minimumContentHeight = max(
        0,
        geometry.size.height - (2 * LibraryEmptyStateLayout.verticalInset)
      )

      ScrollView(.vertical) {
        VStack(spacing: 0) {
          Image(systemName: systemImage)
            .font(.system(size: 29, weight: .medium))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(Color.accentColor)
            .frame(width: 64, height: 64)
            .background(Color.accentColor.opacity(0.12), in: Circle())
            .accessibilityHidden(true)

          Text(title)
            .font(.title.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 16)

          Text(description)
            .font(.body)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 8)

          if !actions.isEmpty {
            LibraryEmptyStateButtons(actions: actions)
              .padding(.top, 20)
          }
        }
        .frame(width: contentWidth)
        .frame(minHeight: minimumContentHeight)
        .frame(maxWidth: .infinity)
        .padding(.vertical, LibraryEmptyStateLayout.verticalInset)
      }
      .scrollIndicators(.hidden)
      .refreshable(action: refresh)
    }
  }
}

struct LibraryEmptyStateButtons: View {
  let actions: [LibraryEmptyStateAction]

  var body: some View {
    KeiraGlassEffectGroup(spacing: 8) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 10) {
          buttons(stacked: false)
        }
        .fixedSize(horizontal: true, vertical: false)

        VStack(spacing: 10) {
          buttons(stacked: true)
        }
        .frame(maxWidth: 240)
      }
      .controlSize(.large)
      .buttonBorderShape(.capsule)
    }
  }

  private func buttons(stacked: Bool) -> some View {
    ForEach(actions.indices, id: \.self) { index in
      let action = actions[index]
      let button = Button(action: action.perform) {
        Label(action.title, systemImage: action.systemImage)
          .labelStyle(.titleAndIcon)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: stacked ? .infinity : nil)
      }
      if index == 0 {
        button.keiraProminentGlassButtonStyle()
      } else {
        button.keiraGlassButtonStyle()
      }
    }
  }
}

/// The grid has its own hosting root so moving a divider, titlebar item or
/// footer doesn't make SwiftUI revisit every visible card's focus hierarchy.
/// AppKit clips a single laid-out grid to the live viewport during a slide.
struct LibraryGridViewport: NSViewRepresentable {
  let store: WallpaperStore
  let isLiveResizing: Bool
  let isLayoutTransitioning: Bool
  let paneTransitionWidth: CGFloat?
  @AppStorage(LibraryGridMetrics.zoomKey) private var zoom = Double(LibraryGridMetrics.idealCellWidth)

  func makeNSView(context: Context) -> Viewport {
    Viewport(frame: .zero)
  }

  func updateNSView(_ view: Viewport, context: Context) {
    view.update(self)
  }

  final class Viewport: NSView {
    private var host: NSHostingView<AnyView>?
    private var requestedWidth: CGFloat?
    private var reflow: LibraryGridMetrics.Reflow?
    override var isFlipped: Bool { true }
    private weak var store: WallpaperStore?
    private var live = false
    private var transitioning = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(_ grid: LibraryGridViewport) {
      let width = grid.store.visibleProjects.isEmpty ? nil : grid.paneTransitionWidth
      guard grid.store !== store || grid.isLiveResizing != live
        || grid.isLayoutTransitioning != transitioning || width != requestedWidth else { return }
      if width != requestedWidth {
        requestedWidth = width
        reflow = width.flatMap {
          LibraryGridMetrics.Reflow(from: bounds.width, to: $0, preferredWidth: grid.zoom)
        }
      }
      needsLayout = true
      store = grid.store
      live = grid.isLiveResizing
      transitioning = grid.isLayoutTransitioning
      let root = AnyView(LibraryGridView(
        store: grid.store, isLiveResizing: live, isLayoutTransitioning: transitioning,
        reflow: reflow
      ).environment(grid.store.titleIndex))
      if let host {
        host.rootView = root
      } else {
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        self.host = host
        addSubview(host)
        needsLayout = true
      }
    }

    override func layout() {
      super.layout()
      let frame = reflow?.layoutFrame(in: bounds) ?? bounds
      if host?.frame != frame { host?.frame = frame }
    }
  }
}

struct LibraryGridView: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage(LibraryGridMetrics.zoomKey) private var preferredWidth = Double(LibraryGridMetrics.idealCellWidth)
  @Bindable var store: WallpaperStore
  let isLayoutTransitioning: Bool
  let isLiveResizing: Bool
  let reflow: LibraryGridMetrics.Reflow?
  @State private var liveColumnCount: Int?
  @State private var dialogs = WallpaperActionDialogs()
  @State private var scrollActivity = LibraryGridScrollActivity.idle
  @State private var layoutPreviewUpgradesAreSettled: Bool
  @State private var gridViewportSize = CGSize.zero
  @State private var isViewportLayoutTransitioning = false
  @FocusState private var hasKeyboardNavigationFocus: Bool

  init(
    store: WallpaperStore,
    isLiveResizing: Bool = false,
    isLayoutTransitioning: Bool = false,
    reflow: LibraryGridMetrics.Reflow? = nil
  ) {
    self.reflow = reflow
    self.store = store
    self.isLiveResizing = isLiveResizing
    self.isLayoutTransitioning = isLayoutTransitioning || isLiveResizing
    _layoutPreviewUpgradesAreSettled = State(initialValue: false)
  }

  var body: some View {
    ZStack {
      // The split view owns the detail surface. An opaque fill here becomes a
      // boxed panel beneath the unified toolbar and covers the native
      // background at the sidebar/library boundary.
      Color.clear

      if store.projects.isEmpty && store.isRefreshing {
        LibraryProgressNotice(label: "Scanning…")
      } else if store.visibleProjects.isEmpty && !store.searchText.isEmpty && store.titleIndex.isIndexing {
        LibraryProgressNotice(label: "Checking translated titles…")
      } else if store.visibleProjects.isEmpty {
        LibraryEmptyState(
          title: emptyTitle,
          systemImage: emptySystemImage,
          description: emptyDescription,
          actions: emptyActions,
          refresh: refreshLibrary
        )
      } else {
        let zoom = preferredWidth
        let live = isLiveResizing
        let transitioning = isLayoutTransitioning
        GeometryReader { viewport in
          let width = LibraryGridMetrics.layoutWidth(
            settled: reflow?.wide ?? gridViewportSize.width, proposed: viewport.size.width
          )
          wallpaperGrid(layoutWidth: width)
        }
        .onGeometryChange(for: LibraryGridMetrics.Measurement.self) { proxy in
          .resolve(proxy.size, preferredWidth: zoom, live: live, transitioning: transitioning)
        } action: { measurement in
          switch measurement {
          case .live(let count): liveColumnCount = count
          case .settled(let size):
            liveColumnCount = nil
            recordGridViewportSize(size)
          case .frozen: break
          }
        }
        // Supply the destination immediately when the pin is released,
        // before the next settled geometry callback can reach the grid.
        .onChange(of: reflow?.destination) { _, width in
          if let width { gridViewportSize.width = width }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .modifier(WallpaperActionPresenter(store: store, dialogs: dialogs))
    .task(id: layoutSettleRequest) {
      layoutPreviewUpgradesAreSettled = false
      isViewportLayoutTransitioning = !isLayoutTransitioning
      guard !isLayoutTransitioning else { return }
      do {
        try await Task.sleep(
          for: .seconds(LibraryGridScrollTiming.previewUpgradeGrace)
        )
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      isViewportLayoutTransitioning = false
      layoutPreviewUpgradesAreSettled = true
    }
  }

  private func wallpaperGrid(layoutWidth: CGFloat) -> some View {
    let freezesGridLayout = reflow == nil && isLayoutTransitioning && !isLiveResizing && layoutWidth > 0
    let columns = if isLiveResizing, let liveColumnCount {
      LibraryGridMetrics.liveColumns(liveColumnCount)
    } else {
      LibraryGridMetrics.columns(for: layoutWidth, preferredWidth: preferredWidth,
                                 freezesCellWidth: freezesGridLayout)
    }
    let columnCount = columns.count
    return ScrollViewReader { scrollProxy in
      ScrollView {
        LazyVGrid(
          columns: columns,
          alignment: .leading,
          spacing: LibraryGridMetrics.spacing
        ) {
          ForEach(store.visibleProjects) { project in
            SquareWallpaperGridCell(
              contentInset: WallpaperCardLayout.modernCellInset
            ) {
              let card = WallpaperCard(
                project: project,
                previewRevision: store.libraryContentGeneration,
                normalPreviewMotion: store.settings.libraryPreviewMotion,
                hoverPreviewMotion: store.settings.libraryPreviewHoverMotion,
                respectsSystemReduceMotion: store.settings.respectsSystemReduceMotion,
                previewLoadingPolicy: previewLoadingPolicy(for: project.id),
                actionOwnerID: ObjectIdentifier(store),
                isSelected: store.isSelected(project),
                status: WallpaperPreviewStatus.resolve(
                  projectID: project.id,
                  lifecycle: store.applyLifecycle
                ),
                isFavorite: store.isFavorite(project),
                toggleFavorite: { store.toggleFavorite(project) },
                apply: { store.applyFromLibraryDoubleClick(project) }
              ) {
                hasKeyboardNavigationFocus = true
                store.select(
                  project: project,
                  modifiers: LibrarySelectionModifiers(event: NSApp.currentEvent)
                )
              }
              LibraryTileHost(titleIndex: store.titleIndex, card: card)
            }
            .onDrag {
              store.beginWallpaperDrag(project)
            } preview: {
              LibraryDragPreview(project: project,
                                 count: store.isSelected(project) ? store.selectedProjectIDs.count : 1,
                                 revision: store.libraryContentGeneration)
            }
            .wallpaperContextMenu {
              if !isLayoutTransitioning {
                projectContextMenu(for: project)
              }
            }
          }
        }
        .background(alignment: .topLeading) {
          LibraryGridScrollActivityReporter(activity: $scrollActivity)
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onDisappear {
              // A filtered/empty-library branch can dismantle the
              // reporter between a movement event and its idle timer.
              // Never let that stale state suppress future previews.
              scrollActivity = .idle
            }
        }
        .padding(.horizontal, LibraryGridMetrics.horizontalInset)
        .padding(.vertical, LibraryGridMetrics.horizontalInset)
        .frame(
          minWidth: freezesGridLayout ? layoutWidth : nil,
          idealWidth: freezesGridLayout ? layoutWidth : nil,
          maxWidth: freezesGridLayout ? layoutWidth : .infinity,
          alignment: .topLeading
        )
      }
      .keiraTopScrollEdgeEffect(isEnabled: true)
      .focusable()
      .focused($hasKeyboardNavigationFocus)
      .focusEffectDisabled()
      .background {
        WallpaperGridKeyboardMonitor(
          isActive: hasKeyboardNavigationFocus,
          move: { direction in
            moveSelection(
              direction,
              columnCount: columnCount,
              scrollProxy: scrollProxy
            )
          },
          apply: store.selectedProjectIDs.count <= 1 && store.selectedProject?.canApply == true
            ? { store.applySelectedWallpaper() } : nil,
          changeSelection: { command in
            hasKeyboardNavigationFocus = true
            store.changeLibrarySelection(command)
          }
        )
        .frame(width: 0, height: 0)
      }
      .onAppear {
        // The library is the primary selection surface. It
        // starts ready for arrow navigation, while clicking
        // search or another control naturally moves focus.
        hasKeyboardNavigationFocus = true
      }
      .onChange(of: store.selectedProjectID) { _, selectedProjectID in
        guard hasKeyboardNavigationFocus,
          let selectedProjectID
        else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
          scrollProxy.scrollTo(selectedProjectID, anchor: .center)
        }
      }
      .refreshable {
        await refreshLibrary()
      }
    }
  }

  private var layoutSettleRequest: LibraryGridLayoutSettleRequest {
    LibraryGridLayoutSettleRequest(
      viewportSize: gridViewportSize,
      isExternallyTransitioning: isLayoutTransitioning
    )
  }

  private func refreshLibrary() async {
    await store.refreshAndWait(showNotice: true)
  }

  private func recordGridViewportSize(_ size: CGSize) {
    guard size.width.isFinite, size.width > 0, size.height.isFinite else { return }
    // Half-point quantization ignores harmless floating-point layout noise but
    // still cancels expensive preview work on every meaningful resize frame.
    let resolvedSize = CGSize(
      width: (max(0, size.width) * 2).rounded() / 2,
      height: (max(0, size.height) * 2).rounded() / 2
    )
    guard gridViewportSize != resolvedSize else { return }
    gridViewportSize = resolvedSize
  }

  private func previewLoadingPolicy(for projectID: String) -> ProjectPreviewLoadingPolicy {
    ProjectPreviewLoadingPolicy.library(
      activity: scrollActivity,
      projectID: projectID,
      isLayoutTransitioning: isLayoutTransitioning || isViewportLayoutTransitioning,
      layoutPreviewUpgradesAreSettled: layoutPreviewUpgradesAreSettled
    )
  }

  private func moveSelection(
    _ direction: LibraryGridNavigationDirection,
    columnCount: Int,
    scrollProxy: ScrollViewProxy
  ) {
    guard
      let destinationIndex = LibraryGridNavigation.destinationIndex(
        from: store.selectedVisibleProjectIndex,
        direction: direction,
        itemCount: store.visibleProjects.count,
        columnCount: columnCount
      )
    else { return }

    let destination = store.visibleProjects[destinationIndex]
    store.select(project: destination)
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
      scrollProxy.scrollTo(destination.id, anchor: .center)
    }
  }

  @ViewBuilder
  private func projectContextMenu(for project: WallpaperProject) -> some View {
    let projectIDs = store.selectedProjectIDs(including: project)
    let selectedCount = projectIDs.count
    let lifecycleIsActive =
      store.applyLifecycle.projectID == project.id
      && store.applyLifecycle.isActive

    if selectedCount > 1 {
      Button("\(selectedCount) Wallpapers Selected") {}
        .disabled(true)
      Divider()
    }

    Button(
      selectedCount > 1
        ? (lifecycleIsActive ? "Restart This Wallpaper" : "Apply This Wallpaper")
        : (lifecycleIsActive ? "Restart Wallpaper" : "Apply as Wallpaper"),
      systemImage: lifecycleIsActive ? "arrow.clockwise" : "desktopcomputer"
    ) {
      store.applyManually(project: project, remember: true)
    }
    .disabled(!project.canApply)
    if selectedCount == 1 && project.canApply {
      Button("Preview in New Window", systemImage: "macwindow.on.rectangle") {
        WallpaperPreview.show(project, store: store)
      }
      WallpaperAutomationMenu(store: store, project: project)
      SceneExportMenu(store: store, project: project)
    }

    Divider()
    if selectedCount > 1 {
      WallpaperSelectionActions(store: store, projectIDs: projectIDs, dialogs: dialogs)
    } else {
      WallpaperOrganizationActions(store: store, project: project, dialogs: dialogs)
      Divider()
      WallpaperFileActions(store: store, project: project)
    }
  }

  private var emptyTitle: String {
    if store.projects.isEmpty { return "No Wallpapers Yet" }
    if store.selectedLibraryPlaylistID != nil { return "Empty Collection" }
    if store.libraryFilter == .favorites { return "No Favorite Wallpapers" }
    if store.libraryFilter == .hidden { return "No Hidden Wallpapers" }
    if !store.searchText.isEmpty { return "No Search Results" }
    return store.libraryQuery.hasActiveFacets ? "No Matching Wallpapers" : "No Wallpapers Found"
  }

  private var emptySystemImage: String {
    if store.projects.isEmpty { return "sparkles.rectangle.stack" }
    if store.libraryFilter == .favorites { return "heart" }
    if store.libraryFilter == .hidden { return "eye.slash" }
    if !store.searchText.isEmpty { return "magnifyingglass" }
    return "line.3.horizontal.decrease"
  }

  private var emptyDescription: String {
    if store.projects.isEmpty {
      "Import downloaded Wallpaper Engine project folders, or add a complete Workshop 431960 library."
    } else if let playlistID = store.selectedLibraryPlaylistID,
      let playlist = store.playlist(withID: playlistID)
    {
      "\(playlist.name) is empty, unavailable, or hidden by the current filters."
    } else if store.libraryFilter == .favorites {
      "Favorite wallpapers with the heart button or a card's shortcut menu."
    } else if store.libraryFilter == .hidden,
      !store.searchText.isEmpty,
      store.libraryQuery.hasActiveFacets
    {
      "No hidden wallpapers match this search and the selected filters."
    } else if store.libraryFilter == .hidden, !store.searchText.isEmpty {
      "No hidden wallpaper titles, descriptions, or Workshop IDs match this search."
    } else if store.libraryFilter == .hidden, store.libraryQuery.hasActiveFacets {
      "Try fewer filters to see more hidden wallpapers."
    } else if store.libraryFilter == .hidden {
      "Wallpapers hidden from a card's shortcut menu appear here so you can restore them."
    } else if !store.searchText.isEmpty, store.libraryQuery.hasActiveFacets {
      "No wallpapers match this search and the selected filters."
    } else if !store.searchText.isEmpty {
      "No wallpaper titles, descriptions, or Workshop IDs match this search."
    } else if store.unhiddenProjectCount == 0, store.hiddenProjectCount > 0 {
      "All wallpapers are hidden. Select Hidden in the sidebar to restore them."
    } else if store.libraryQuery.hasActiveFacets {
      "Try fewer filters or clear them to see more wallpapers."
    } else if store.libraryFilter != .all {
      "There are no wallpapers in this library category."
    } else {
      "Try adjusting the current library view."
    }
  }

  private var emptyActions: [LibraryEmptyStateAction] {
    var actions: [LibraryEmptyStateAction] = []

    if store.projects.isEmpty {
      actions.append(
        LibraryEmptyStateAction(title: "Import Wallpapers…", systemImage: "square.and.arrow.down") {
          store.importWallpaperProjects()
        }
      )
      actions.append(
        LibraryEmptyStateAction(title: "Open Steam Workshop", systemImage: "arrow.up.right") {
          store.openWorkshop()
        }
      )
    }

    if store.libraryQuery.hasActiveFacets {
      actions.append(
        LibraryEmptyStateAction(title: "Clear Filters", systemImage: "xmark") {
          store.clearLibraryFacets()
        }
      )
    }
    if !store.searchText.isEmpty {
      actions.append(
        LibraryEmptyStateAction(title: "Clear Search", systemImage: "xmark") {
          store.searchText = ""
        }
      )
    }
    if store.selectedLibraryPlaylistID != nil || store.libraryFilter != .all {
      actions.append(
        LibraryEmptyStateAction(title: "Show All", systemImage: "square.grid.2x2") {
          store.libraryFilter = .all
        }
      )
    }
    if store.libraryFilter != .hidden, store.hiddenProjectCount > 0 {
      actions.append(
        LibraryEmptyStateAction(title: "Show Hidden", systemImage: "eye.slash") {
          store.libraryFilter = .hidden
        }
      )
    }
    return actions
  }
}

/// AppKit's live-scroll notifications are available on every deployment target
/// supported by Keira. Observing the one enclosing NSScrollView avoids placing
/// geometry or visibility observers on every wallpaper card.
struct LibraryGridScrollActivityReporter: NSViewRepresentable {
  @Binding var activity: LibraryGridScrollActivity

  func makeNSView(context: Context) -> ReportingView {
    ReportingView(initialActivity: activity) { updatedActivity in
      activity = updatedActivity
    }
  }

  func updateNSView(_ nsView: ReportingView, context: Context) {
    nsView.updateHandler { updatedActivity in
      activity = updatedActivity
    }
    nsView.installImmediatelyOrSchedule()
  }

  static func dismantleNSView(_ nsView: ReportingView, coordinator: Void) {
    nsView.tearDown()
  }

  final class ReportingView: NSView {
    private weak var scrollView: NSScrollView?
    private var observers: [NSObjectProtocol] = []
    private var movementEndWorkItem: DispatchWorkItem?
    private var previewUpgradeWorkItem: DispatchWorkItem?
    private var installationGeneration = UUID()
    private var reportedActivity: LibraryGridScrollActivity
    private var lastObservedOrigin: CGPoint?
    private var originalPostsBoundsChangedNotifications = false
    private var onActivityChange: (LibraryGridScrollActivity) -> Void

    init(
      initialActivity: LibraryGridScrollActivity,
      onActivityChange: @escaping (LibraryGridScrollActivity) -> Void
    ) {
      reportedActivity = initialActivity
      self.onActivityChange = onActivityChange
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil {
        tearDown()
      } else {
        installImmediatelyOrSchedule()
      }
    }

    override func viewDidMoveToSuperview() {
      super.viewDidMoveToSuperview()
      installImmediatelyOrSchedule()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      nil
    }

    func updateHandler(
      _ onActivityChange: @escaping (LibraryGridScrollActivity) -> Void
    ) {
      self.onActivityChange = onActivityChange
    }

    func installImmediatelyOrSchedule() {
      if installIfAvailable() { return }
      scheduleInstallation()
    }

    func tearDown() {
      installationGeneration = UUID()
      movementEndWorkItem?.cancel()
      movementEndWorkItem = nil
      previewUpgradeWorkItem?.cancel()
      previewUpgradeWorkItem = nil
      detachFromScrollView()
    }

    private func scheduleInstallation(remainingAttempts: Int = 12) {
      installationGeneration = UUID()
      let generation = installationGeneration
      DispatchQueue.main.async { [weak self] in
        self?.installIfAvailable(
          generation: generation,
          remainingAttempts: remainingAttempts
        )
      }
    }

    private func installIfAvailable(
      generation: UUID,
      remainingAttempts: Int
    ) {
      guard installationGeneration == generation else { return }
      guard installIfAvailable() else {
        guard remainingAttempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
          self?.installIfAvailable(
            generation: generation,
            remainingAttempts: remainingAttempts - 1
          )
        }
        return
      }
    }

    @discardableResult
    private func installIfAvailable() -> Bool {
      guard let enclosingScrollView else { return false }
      guard scrollView !== enclosingScrollView else { return true }

      detachFromScrollView()
      scrollView = enclosingScrollView
      let clipView = enclosingScrollView.contentView
      originalPostsBoundsChangedNotifications = clipView.postsBoundsChangedNotifications
      clipView.postsBoundsChangedNotifications = true
      lastObservedOrigin = clipView.bounds.origin

      let center = NotificationCenter.default
      observers = [
        center.addObserver(
          forName: NSScrollView.willStartLiveScrollNotification,
          object: enclosingScrollView,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.recordMovement() }
        },
        center.addObserver(
          forName: NSScrollView.didLiveScrollNotification,
          object: enclosingScrollView,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.recordMovement() }
        },
        center.addObserver(
          forName: NSScrollView.didEndLiveScrollNotification,
          object: enclosingScrollView,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.beginIdleGrace() }
        },
        center.addObserver(
          forName: NSView.boundsDidChangeNotification,
          object: clipView,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.recordBoundsMovementIfNeeded() }
        },
      ]
      return true
    }

    private func detachFromScrollView() {
      let center = NotificationCenter.default
      observers.forEach(center.removeObserver)
      observers.removeAll()
      if let scrollView {
        scrollView.contentView.postsBoundsChangedNotifications =
          originalPostsBoundsChangedNotifications
      }
      scrollView = nil
      lastObservedOrigin = nil
    }

    private func recordBoundsMovementIfNeeded() {
      guard let origin = scrollView?.contentView.bounds.origin else { return }
      defer { lastObservedOrigin = origin }
      guard lastObservedOrigin != origin else { return }
      recordMovement()
    }

    private func recordMovement() {
      previewUpgradeWorkItem?.cancel()
      previewUpgradeWorkItem = nil
      publish(
        LibraryGridScrollActivity(
          isScrolling: true,
          permitsPreviewUpgrades: false,
          idleGeneration: reportedActivity.idleGeneration
        )
      )

      movementEndWorkItem?.cancel()
      let workItem = DispatchWorkItem { [weak self] in
        self?.beginIdleGrace()
      }
      movementEndWorkItem = workItem
      DispatchQueue.main.asyncAfter(
        deadline: .now() + LibraryGridScrollTiming.movementEndDebounce,
        execute: workItem
      )
    }

    private func beginIdleGrace() {
      movementEndWorkItem?.cancel()
      movementEndWorkItem = nil
      publish(
        LibraryGridScrollActivity(
          isScrolling: false,
          permitsPreviewUpgrades: false,
          idleGeneration: reportedActivity.idleGeneration
        )
      )

      previewUpgradeWorkItem?.cancel()
      let workItem = DispatchWorkItem { [weak self] in
        self?.finishIdleGrace()
      }
      previewUpgradeWorkItem = workItem
      DispatchQueue.main.asyncAfter(
        deadline: .now() + LibraryGridScrollTiming.previewUpgradeGrace,
        execute: workItem
      )
    }

    private func finishIdleGrace() {
      previewUpgradeWorkItem = nil
      publish(
        LibraryGridScrollActivity(
          isScrolling: false,
          permitsPreviewUpgrades: true,
          idleGeneration: reportedActivity.idleGeneration &+ 1
        )
      )
    }

    private func publish(_ activity: LibraryGridScrollActivity) {
      guard reportedActivity != activity else { return }
      reportedActivity = activity
      onActivityChange(activity)
    }
  }
}

/// LazyVGrid proposes a column width, but a card with a long title can still
/// return a larger intrinsic width. A square base proposes its size to the overlay
/// without observing every change to the tile width. Production card content owns its rounded clipping, so this wrapper
/// deliberately avoids a second rectangular clip that would cut antialiasing
/// and shadows off at the tile boundary.
struct SquareWallpaperGridCell<Content: View>: View {
  private let contentInset: CGFloat
  private let content: Content

  init(
    contentInset: CGFloat = 0,
    @ViewBuilder content: () -> Content
  ) {
    self.contentInset = max(0, contentInset)
    self.content = content()
  }

  var body: some View {
    Color.clear
      .aspectRatio(1, contentMode: .fit)
      .overlay { content.padding(contentInset) }
      .contentShape(Rectangle())
  }
}

enum WallpaperCardLayout {
  /// Artwork fills the complete tile. Selection and hover are drawn as
  /// overlays so they never reserve space or shrink the wallpaper image.
  static let modernCornerRadius: CGFloat = 18
  static let modernHoverExpansion: CGFloat = 2
  static let modernCellInset = modernHoverExpansion / 2
  static let modernOutlineWidth: CGFloat = 1
  static let modernFavoriteButtonDiameter: CGFloat = 26

  static let textLeadingInset: CGFloat = 12
  static let textTrailingInset: CGFloat = 12
  static let textBottomInset: CGFloat = 12

  static func textContentWidth(for cardWidth: CGFloat) -> CGFloat {
    max(0, cardWidth - textLeadingInset - textTrailingInset)
  }

  static func displayScale(
    for length: CGFloat,
    isSelected: Bool,
    isHovered: Bool,
    reduceMotion: Bool
  ) -> CGFloat {
    guard isHovered, !reduceMotion, length > 0 else { return 1 }
    return (length + modernHoverExpansion) / length
  }

  static func displayLength(
    for length: CGFloat,
    isSelected: Bool,
    isHovered: Bool,
    reduceMotion: Bool
  ) -> CGFloat {
    length
      * displayScale(
        for: length,
        isSelected: isSelected,
        isHovered: isHovered,
        reduceMotion: reduceMotion
      )
  }

  static func modernOutlineOpacity(isSelected: Bool, isHovered: Bool) -> Double {
    if isSelected { return 0.82 }
    if isHovered { return 0.32 }
    return 0.16
  }

  static func artworkDisplayScale(
    for length: CGFloat,
    isHovered: Bool,
    reduceMotion: Bool
  ) -> CGFloat {
    1
  }
}

enum WallpaperCardInteractionVisuals {
  /// Card presses should read as a single physical surface. A custom button
  /// style also prevents macOS from drawing its generic localized press wash
  /// over the artwork.
  static let pressedScale: CGFloat = 0.985
  static let pressedBrightness = -0.035

  static func scale(isPressed: Bool, reduceMotion: Bool) -> CGFloat {
    guard isPressed, !reduceMotion else { return 1 }
    return pressedScale
  }

  static func brightness(isPressed: Bool) -> Double {
    isPressed ? pressedBrightness : 0
  }
}

/// The title stack receives an explicit width derived from the card itself.
/// This is deliberately not a flexible frame: a long title must wrap inside
/// the square instead of giving the Button label a larger intrinsic width.
struct WallpaperCardTextOverlay: View {
  let title: String
  var allowsTranslation = true
  let contentWidth: CGFloat

  var body: some View {
    WallpaperText(title, allowsTranslation: allowsTranslation)
      .font(.subheadline.weight(.semibold))
      .foregroundStyle(.white)
      .lineLimit(2)
      .truncationMode(.tail)
      .multilineTextAlignment(.leading)
      .frame(maxWidth: .infinity, alignment: .leading)
      .frame(width: contentWidth, alignment: .leading)
  }
}

/// Isolate the focus tree for each visible tile. Otherwise updating the
/// accessibility node of each button can walk all the other cards in the
/// scroll view for every display frame during a split-view animation.
private struct LibraryTileHost: NSViewRepresentable {
  let titleIndex: WallpaperTitleIndex
  let card: WallpaperCard

  struct Tile: View {
    let titleIndex: WallpaperTitleIndex
    let card: WallpaperCard

    var body: some View {
      card.environment(titleIndex)
    }
  }

  func makeNSView(context: Context) -> NSHostingView<Tile> {
    let host = NSHostingView(rootView: Tile(titleIndex: titleIndex, card: card))
    host.safeAreaRegions = []
    host.sizingOptions = []
    return host
  }

  func updateNSView(_ host: NSHostingView<Tile>, context: Context) {
    guard host.rootView.card != card || host.rootView.titleIndex !== titleIndex else { return }
    host.rootView = Tile(titleIndex: titleIndex, card: card)
  }
}

private struct WallpaperCard: View, Equatable {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  let project: WallpaperProject
  let previewRevision: UInt64
  let normalPreviewMotion: WallpaperMotionMode
  let hoverPreviewMotion: WallpaperHoverMotionMode
  let respectsSystemReduceMotion: Bool
  let previewLoadingPolicy: ProjectPreviewLoadingPolicy
  /// Action closures are stable for a store/card pair but closures themselves
  /// are not equatable. Including their owner makes it safe to ignore closure
  /// identity while still replacing actions if a different store is installed.
  let actionOwnerID: ObjectIdentifier
  let isSelected: Bool
  let status: WallpaperPreviewStatus?
  let isFavorite: Bool
  let toggleFavorite: () -> Void
  let apply: () -> Void
  let select: () -> Void

  @State private var isHovered = false

  nonisolated static func == (lhs: WallpaperCard, rhs: WallpaperCard) -> Bool {
    lhs.project == rhs.project
      && lhs.previewRevision == rhs.previewRevision
      && lhs.normalPreviewMotion == rhs.normalPreviewMotion
      && lhs.hoverPreviewMotion == rhs.hoverPreviewMotion
      && lhs.respectsSystemReduceMotion == rhs.respectsSystemReduceMotion
      && lhs.previewLoadingPolicy == rhs.previewLoadingPolicy
      && lhs.actionOwnerID == rhs.actionOwnerID
      && lhs.isSelected == rhs.isSelected
      && lhs.status == rhs.status
      && lhs.isFavorite == rhs.isFavorite
  }

  var body: some View {
    // Construct the preview (including its cache lookup) once per card
    // update. Live geometry changes only resize the existing preview.
    let preview = cardPreview
    GeometryReader { geometry in
      let cardSize = geometry.size
      let hoverScale = WallpaperCardLayout.displayScale(
        for: min(cardSize.width, cardSize.height),
        isSelected: isSelected,
        isHovered: presentsHoverEffects,
        reduceMotion: reduceMotion
      )
      let length = min(cardSize.width, cardSize.height)
      let displaySize = CGSize(width: length, height: length)

      ZStack(alignment: .topTrailing) {
        WallpaperSelectionButton(select: select, apply: apply) {
          cardSurface(preview: preview, size: displaySize)
        }
        .buttonStyle(WallpaperCardButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .frame(width: displaySize.width, height: displaySize.height)

        if isFavorite || presentsHoverEffects || isSelected {
          FavoriteButton(isFavorite: isFavorite, placement: .card,
                         projectTitle: project.title, action: toggleFavorite)
            .padding(10)
        }
      }
      .frame(width: displaySize.width, height: displaySize.height)
      // One transform keeps the heart and artwork together throughout the animation.
      .scaleEffect(hoverScale)
      .position(x: cardSize.width / 2, y: cardSize.height / 2)
    }
    .zIndex(isSelected ? 2 : (presentsHoverEffects ? 1 : 0))
    .animation(
      reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8),
      value: isSelected
    )
    .animation(
      reduceMotion ? nil : .easeOut(duration: 0.14),
      value: presentsHoverEffects
    )
    .onHover { hovering in
      isHovered = previewLoadingPolicy.pausesAnimatedPlayback ? false : hovering
    }
    .onChange(of: previewLoadingPolicy.pausesAnimatedPlayback) { _, pauses in
      if pauses {
        isHovered = false
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("\(project.title), \(project.kind.title) wallpaper")
    .accessibilityValue(accessibilityValue)
  }

  private func cardSurface(preview: ProjectPreview, size: CGSize) -> some View {
    liquidGlassCardSurface(preview: preview, size: size)
      .contentShape(
        RoundedRectangle(
          cornerRadius: WallpaperCardLayout.modernCornerRadius,
          style: .continuous
        )
      )
  }

  private func liquidGlassCardSurface(preview: ProjectPreview, size: CGSize) -> some View {
    let outerShape = RoundedRectangle(
      cornerRadius: WallpaperCardLayout.modernCornerRadius,
      style: .continuous
    )

    return cardArtwork(
      preview: preview,
      size: size,
      cornerRadius: WallpaperCardLayout.modernCornerRadius
    )
    .overlay {
      outerShape
        .strokeBorder(
          (isSelected ? Color.accentColor : Color.white).opacity(
            WallpaperCardLayout.modernOutlineOpacity(
              isSelected: isSelected,
              isHovered: presentsHoverEffects
            )
          ),
          lineWidth: isSelected ? 2 : WallpaperCardLayout.modernOutlineWidth
        )
        .allowsHitTesting(false)
    }
    .shadow(
      color: .black.opacity(isSelected ? 0.2 : 0.1),
      radius: isSelected ? 12 : 7,
      y: isSelected ? 5 : 3
    )
    .contentShape(outerShape)
  }

  private var cardPreview: ProjectPreview {
    ProjectPreview(
      project: project,
      contentRevision: previewRevision,
      loadingPolicy: previewLoadingPolicy,
      playsAnimatedPreview: MotionPreferenceResolver.allowsPreviewMotion(
        normalMode: normalPreviewMotion,
        hoverMode: hoverPreviewMotion,
        isHovered: presentsHoverEffects,
        respectsSystemReduceMotion: respectsSystemReduceMotion,
        systemReduceMotionEnabled: reduceMotion
      )
    )
  }

  private func cardArtwork(preview: ProjectPreview, size: CGSize, cornerRadius: CGFloat) -> some View {
    preview
    .frame(width: size.width, height: size.height)
    .overlay {
      LinearGradient(
        colors: [.clear, .black.opacity(0.08), .black.opacity(0.78)],
        startPoint: .top,
        endPoint: .bottom
      )
      .allowsHitTesting(false)
    }
    .overlay(alignment: .topLeading) {
      HStack(spacing: 1) {
        if WorkshopApprovalBadge.matches(project.tags) { WorkshopApprovalBadge() }
        if let status { WallpaperPreviewStatusBadge(status: status) }
      }
      .padding(10)
    }
    .overlay(alignment: .bottomLeading) {
      WallpaperCardTextOverlay(
        title: project.title,
        allowsTranslation: project.translatesTitle,
        contentWidth: WallpaperCardLayout.textContentWidth(
          for: size.width
        )
      )
      .padding(.leading, WallpaperCardLayout.textLeadingInset)
      .padding(.bottom, WallpaperCardLayout.textBottomInset)
      .allowsHitTesting(false)
    }
    .clipShape(
      RoundedRectangle(
        cornerRadius: cornerRadius,
        style: .continuous
      )
    )
  }

  private var accessibilityValue: String {
    var values: [String] = []
    if isSelected { values.append("Selected") }
    if let status { values.append(status.title) }
    if isFavorite { values.append("Favorite") }
    return values.isEmpty ? "Not selected" : values.joined(separator: ", ")
  }

  /// Scrolling moves many cards beneath a stationary pointer. Suppressing the
  /// resulting hover/glass toggles keeps those transient UI effects out of the
  /// scroll transaction itself.
  private var presentsHoverEffects: Bool {
    isHovered && !previewLoadingPolicy.pausesAnimatedPlayback
  }
}

private struct WallpaperCardButtonStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(
        WallpaperCardInteractionVisuals.scale(
          isPressed: configuration.isPressed,
          reduceMotion: reduceMotion
        )
      )
      .brightness(
        WallpaperCardInteractionVisuals.brightness(
          isPressed: configuration.isPressed
        )
      )
      .animation(
        reduceMotion ? nil : .easeOut(duration: 0.08),
        value: configuration.isPressed
      )
  }
}

extension LibrarySelectionModifiers {
  // A queued click can reach the grid after Command or Shift has been
  // released. A plain selection may apply the wallpaper immediately.
  init(event: NSEvent?) {
    let eventModifiers = event?.modifierFlags ?? NSEvent.modifierFlags
    var result: LibrarySelectionModifiers = []
    if eventModifiers.contains(.command) {
      result.insert(.command)
    }
    if eventModifiers.contains(.shift) {
      result.insert(.shift)
    }
    self = result
  }
}

struct ProjectPreviewRequestID: Hashable, Sendable {
  let url: URL?
  let contentRevision: UInt64
}

enum ProjectPreviewRetentionPolicy: Sendable {
  case evictable
  case pinned

  // Let scrolling cards settle, but upgrade an inspector selection immediately.
  var highResolutionDelay: Duration {
    self == .pinned ? .zero : .milliseconds(90)
  }
}

/// Window-scoped continuity for persistent hero surfaces such as the Library
/// inspector. The native split-view bridge may republish its hosting root when
/// selection or compact mode changes; keeping the last decoded frame above
/// that replaceable subtree prevents a valid wallpaper from falling back to a
/// neutral background while the replacement decode starts.
@MainActor
final class ProjectPreviewContinuity {
  struct Snapshot {
    let image: CGImage
    let sourceURL: URL
    let quality: ThumbnailImageLoader.Quality
  }

  private(set) var snapshot: Snapshot?

  func retain(
    _ image: CGImage,
    sourceURL: URL,
    quality: ThumbnailImageLoader.Quality
  ) {
    snapshot = Snapshot(
      image: image,
      sourceURL: sourceURL,
      quality: quality
    )
  }
}

/// Keeps a SwiftUI-rendered still in the compositing tree even when an AppKit
/// GIF surface is mounted above it. macOS can then use the still as input for
/// automatic scroll-edge and titlebar Liquid Glass; nested AppKit preview
/// layers are not included in that sampling pass on macOS 27.
struct ProjectPreviewLayerPlan: Equatable, Sendable {
  let rendersPlaceholder: Bool
  let rendersSwiftUIStill: Bool
  let rendersAnimatedOverlay: Bool

  static func resolve(
    hasDecodedStill: Bool,
    hasTransitionStill: Bool = false,
    hasMountedAnimation: Bool
  ) -> Self {
    Self(
      rendersPlaceholder: !hasDecodedStill && !hasTransitionStill && !hasMountedAnimation,
      rendersSwiftUIStill: hasDecodedStill,
      rendersAnimatedOverlay: hasMountedAnimation
    )
  }
}

struct ProgressiveProjectPreviewState<Image> {
  private(set) var image: Image?
  private(set) var representedURL: URL?
  private(set) var representedRequest: ProjectPreviewRequestID?
  private(set) var quality: ThumbnailImageLoader.Quality?
  private(set) var transitionImage: Image?
  private(set) var transitionURL: URL?
  private(set) var activeRequest: ProjectPreviewRequestID

  init(
    request: ProjectPreviewRequestID,
    cachedImage: Image?,
    cachedQuality: ThumbnailImageLoader.Quality?,
    retainedImage: Image? = nil,
    retainedURL: URL? = nil
  ) {
    activeRequest = request
    image = cachedImage ?? retainedImage
    if cachedImage != nil {
      representedURL = request.url
      representedRequest = request
      quality = cachedQuality
    } else {
      representedURL = retainedImage == nil ? nil : retainedURL
      representedRequest = nil
      quality = nil
    }
    transitionImage = nil
    transitionURL = nil
  }

  /// Starts a new request without blanking the last valid image. A cached
  /// replacement wins immediately; otherwise the previous wallpaper remains
  /// visible until the first progressive frame for the new source arrives.
  mutating func begin(
    _ request: ProjectPreviewRequestID,
    cachedImage: Image?,
    cachedQuality: ThumbnailImageLoader.Quality?
  ) {
    activeRequest = request
    if let cachedImage {
      retainCurrentImageForTransition(to: request.url)
      image = cachedImage
      representedURL = request.url
      representedRequest = request
      quality = cachedQuality
    } else if request.url == nil {
      image = nil
      representedURL = nil
      representedRequest = nil
      quality = nil
      transitionImage = nil
      transitionURL = nil
    }
  }

  func isActive(_ request: ProjectPreviewRequestID) -> Bool {
    activeRequest == request
  }

  func image(representing url: URL?) -> Image? {
    representedURL == url ? image : nil
  }

  func quality(for request: ProjectPreviewRequestID) -> ThumbnailImageLoader.Quality? {
    representedRequest == request ? quality : nil
  }

  /// Accepts only the active request and never lets a late low-resolution
  /// result replace a high-resolution image for that same request.
  @discardableResult
  mutating func accept(
    _ candidate: Image,
    quality candidateQuality: ThumbnailImageLoader.Quality,
    for request: ProjectPreviewRequestID,
    allowingQualityDowngrade: Bool = false
  ) -> Bool {
    guard activeRequest == request else { return false }
    if representedRequest == request,
      quality == .high,
      candidateQuality == .low,
      !allowingQualityDowngrade
    {
      return false
    }
    retainCurrentImageForTransition(to: request.url)
    image = candidate
    representedURL = request.url
    representedRequest = request
    quality = candidateQuality
    return true
  }

  /// Removes the fully opaque outgoing layer once the replacement has faded
  /// over it. Matching the represented request prevents an older transition
  /// task from dismantling the base layer of a newer, rapid selection.
  mutating func completeTransition(for request: ProjectPreviewRequestID) {
    guard representedRequest == request else { return }
    transitionImage = nil
    transitionURL = nil
  }

  /// Clears a transitional image only after both progressive tiers have
  /// failed for the active request. Until then, the prior wallpaper remains
  /// a more useful loading state than a flashing generic placeholder.
  mutating func fail(_ request: ProjectPreviewRequestID) {
    guard activeRequest == request,
      representedRequest != request
    else { return }
    image = nil
    representedURL = nil
    representedRequest = nil
    quality = nil
    transitionImage = nil
    transitionURL = nil
  }

  private mutating func retainCurrentImageForTransition(to incomingURL: URL?) {
    guard representedURL != incomingURL,
      let image,
      let representedURL
    else { return }
    transitionImage = image
    transitionURL = representedURL
  }
}

struct ProjectPreview: View {
  let project: WallpaperProject
  let contentRevision: UInt64
  let retentionPolicy: ProjectPreviewRetentionPolicy
  let loadingPolicy: ProjectPreviewLoadingPolicy
  let playsAnimatedPreview: Bool
  let continuity: ProjectPreviewContinuity?
  @State private var previewState: ProgressiveProjectPreviewState<CGImage>
  @State private var fallback: (request: ProjectPreviewFallbackRequestID, url: URL?)?

  private var resolvedPreviewURL: URL? {
    if let url = Self.immediatePreviewURL(for: project) { return url }
    return fallback?.request == fallbackRequestID ? fallback?.url : nil
  }
  @State private var mountedAnimatedPreviewRequest: ProjectPreviewRequestID?

  init(
    project: WallpaperProject,
    contentRevision: UInt64 = 0,
    retentionPolicy: ProjectPreviewRetentionPolicy = .evictable,
    loadingPolicy: ProjectPreviewLoadingPolicy = .immediate,
    playsAnimatedPreview: Bool = true,
    continuity: ProjectPreviewContinuity? = nil
  ) {
    self.project = project
    self.contentRevision = contentRevision
    self.retentionPolicy = retentionPolicy
    self.loadingPolicy = loadingPolicy
    self.playsAnimatedPreview = playsAnimatedPreview
    self.continuity = continuity
    let initialPreviewURL = Self.immediatePreviewURL(for: project)
    let request = ProjectPreviewRequestID(
      url: initialPreviewURL,
      contentRevision: contentRevision
    )
    let memoryHit = initialPreviewURL.flatMap {
      Self.cachedImage(for: $0, retentionPolicy: retentionPolicy)
    }
    let continuitySnapshot = continuity?.snapshot
    let expectsResolvedFallback = project.previewURL == nil
      && !(project.kind == .image && project.entryURL != nil)
    // Even when the incoming thumbnail is already cached, start a rebuilt
    // inspector from its last visible frame. The loading task applies the
    // cached replacement on the next update, preserving the same crossfade as
    // an uncached decode instead of cutting directly to the new wallpaper.
    let startsFromContinuity = continuitySnapshot != nil
      && (initialPreviewURL != nil || expectsResolvedFallback)
      && continuitySnapshot?.sourceURL != initialPreviewURL
    let initialMemoryHit = startsFromContinuity ? nil : memoryHit
    _previewState = State(
      initialValue: ProgressiveProjectPreviewState(
        request: request,
        cachedImage: initialMemoryHit?.image,
        cachedQuality: initialMemoryHit?.quality,
        retainedImage: startsFromContinuity ? continuitySnapshot?.image : nil,
        retainedURL: startsFromContinuity ? continuitySnapshot?.sourceURL : nil
      )
    )
    let mountsInitialAnimation =
      loadingPolicy.mountsAnimatedPreviewSynchronously
      && playsAnimatedPreview
      && initialPreviewURL.map(ProjectPreviewAnimationPolicy.supportsAnimation) == true
    _mountedAnimatedPreviewRequest = State(
      initialValue: mountsInitialAnimation ? request : nil
    )
  }

  var body: some View {
    // Aspect-fill artwork can be much larger than the proposed viewport.
    // Size each layer from the viewport independently so an outgoing portrait
    // can never enlarge or reposition an incoming landscape (including GIFs).
    Color(nsColor: .windowBackgroundColor)
    .overlay {
      if previewLayerPlan.rendersPlaceholder {
        Image(systemName: project.kind.systemImage)
          .font(.system(size: 42, weight: .light))
          .foregroundStyle(.secondary)
      }
    }
    .overlay {
      if let preview = transitionStaticPreview {
        // Keep the outgoing thumbnail fully opaque. Fading both sides of a
        // dissolve exposes the wallpaper-kind placeholder between them,
        // especially during rapid arrow-key selection.
        Image(decorative: preview.image, scale: 1)
          .resizable()
          .aspectRatio(contentMode: .fill)
          .transition(.identity)
      }
    }
    .overlay {
      if previewLayerPlan.rendersSwiftUIStill,
        let preview = retainedStaticPreview
      {
        // Unlike the former all-AppKit preview surface, this image participates
        // in SwiftUI's backdrop sampling. That makes Library, Favorites,
        // playlists, and the inspector influence the unified Liquid Glass
        // toolbar in the same way as Discover's native SwiftUI thumbnails.
        Image(decorative: preview.image, scale: 1)
          .resizable()
          .aspectRatio(contentMode: .fill)
          .id(preview.sourceURL)
          .transition(.asymmetric(insertion: .opacity, removal: .identity))
      }
    }
    .animation(.easeOut(duration: 0.14), value: retainedStaticPreview?.sourceURL)
    .overlay {
      if previewLayerPlan.rendersAnimatedOverlay,
        let animatedPreviewURL
      {
        AnimatedProjectPreview(
          sourceURL: animatedPreviewURL,
          kind: project.kind,
          pausesAnimatedPlayback: (loadingPolicy.pausesAnimatedPlayback || !playsAnimatedPreview)
        )
        .allowsHitTesting(false)
      }
    }
    .clipped()
    .task(id: staticTransitionRequestID) {
      guard transitionStaticPreview != nil else { return }
      do {
        try await Task.sleep(for: .seconds(CrossfadingAnimatedProjectPreviewView.transitionDuration))
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      previewState.completeTransition(for: requestID)
    }
    .task(id: fallbackRequestID) {
      guard let request = fallbackRequestID else { return }
      let fallbackURL = await ProjectStillPreviewResolver.shared.previewURL(for: project)
      guard !Task.isCancelled else { return }
      // A late failure belongs to this source only. Let the current loading
      // task decide when to clear the outgoing still.
      fallback = (request, fallbackURL)
    }
    .task(id: loadingRequestID, priority: retentionPolicy == .pinned ? .userInitiated : .medium) {
      // A pending lookup and a completed miss both have a nil URL.
      guard !isResolvingFallback else { return }
      let request = requestID
      let memoryHit = resolvedPreviewURL.flatMap {
        Self.cachedImage(for: $0, retentionPolicy: retentionPolicy)
      }
      guard !Task.isCancelled else { return }
      previewState.begin(
        request,
        cachedImage: memoryHit?.image,
        cachedQuality: memoryHit?.quality
      )
      guard let previewURL = resolvedPreviewURL else { return }

      if let memoryHit {
        retainIfNeeded(
          memoryHit.image,
          url: previewURL,
          quality: memoryHit.quality
        )
      }

      let isAnimatedPreview =
        playsAnimatedPreview
        && ProjectPreviewAnimationPolicy.supportsAnimation(at: previewURL)

      var needsLowResolution = previewState.quality(for: request) == nil
      if isAnimatedPreview, memoryHit != nil {
        let validatedHit = await ThumbnailImageLoader.shared
          .validatedBestCachedImage(for: previewURL)
        guard !Task.isCancelled, previewState.isActive(request) else { return }
        if let validatedHit {
          let accepted = previewState.accept(
            validatedHit.image,
            quality: validatedHit.quality,
            for: request,
            allowingQualityDowngrade: true
          )
          guard accepted else { return }
          retainIfNeeded(
            validatedHit.image,
            url: previewURL,
            quality: validatedHit.quality
          )
          needsLowResolution = false
        } else {
          needsLowResolution = true
        }
      }

      // GIFs can remain on a validated, cheap first-frame tier while scrolling.
      // A stale high cache hit may be downgraded here until its animated AppKit
      // surface is allowed to remount after the idle grace period.
      if needsLowResolution {
        if let lowResolution = await ThumbnailImageLoader.shared.image(
          for: previewURL,
          quality: .low
        ) {
          guard !Task.isCancelled, previewState.isActive(request) else { return }
          let accepted = previewState.accept(
            lowResolution,
            quality: .low,
            for: request,
            allowingQualityDowngrade: isAnimatedPreview
          )
          guard accepted else { return }
          retainIfNeeded(lowResolution, url: previewURL, quality: .low)
        }
      }

      // During a scroll, GIF cards use the cheap index-zero thumbnail until
      // the one scroll-level grace period permits their staggered AppKit mount.
      if isAnimatedPreview {
        guard !Task.isCancelled else { return }
        if previewState.quality(for: request) == nil { previewState.fail(request) }
        return
      }

      guard loadingPolicy.permitsHighResolution else { return }

      if previewState.quality(for: request) == .low, retentionPolicy.highResolutionDelay > .zero {
        do {
          try await Task.sleep(for: retentionPolicy.highResolutionDelay)
        } catch {
          return
        }
      }

      guard !Task.isCancelled, previewState.isActive(request) else { return }

      let highResolution = await ThumbnailImageLoader.shared.image(
        for: previewURL,
        quality: .high
      )
      guard !Task.isCancelled, previewState.isActive(request) else { return }
      if let highResolution {
        if previewState.accept(
          highResolution,
          quality: .high,
          for: request
        ) {
          retainIfNeeded(highResolution, url: previewURL, quality: .high)
        }
      } else {
        previewState.fail(request)
      }
    }
    .task(id: animatedMountRequestID) {
      let request = requestID
      guard let previewURL = request.url,
        playsAnimatedPreview,
        ProjectPreviewAnimationPolicy.supportsAnimation(at: previewURL),
        loadingPolicy.permitsAnimatedMount
      else { return }
      guard mountedAnimatedPreviewRequest != request else { return }

      let delay = loadingPolicy.animatedMountDelayMilliseconds
      if delay > 0 {
        do {
          try await Task.sleep(for: .milliseconds(delay))
        } catch {
          return
        }
      }
      guard !Task.isCancelled, requestID == request else { return }
      mountedAnimatedPreviewRequest = request
    }
  }

  private var requestID: ProjectPreviewRequestID {
    ProjectPreviewRequestID(
      url: resolvedPreviewURL,
      contentRevision: contentRevision
    )
  }

  private var loadingRequestID: ProjectPreviewLoadingID {
    ProjectPreviewLoadingID(
      request: requestID,
      isResolvingFallback: isResolvingFallback,
      playsAnimatedPreview: playsAnimatedPreview,
      permitsHighResolution: loadingPolicy.permitsHighResolution
    )
  }

  private var animatedMountRequestID: ProjectPreviewAnimatedMountID {
    ProjectPreviewAnimatedMountID(
      request: requestID,
      playsAnimatedPreview: playsAnimatedPreview,
      permitsAnimatedMount: loadingPolicy.permitsAnimatedMount,
      delayMilliseconds: loadingPolicy.animatedMountDelayMilliseconds
    )
  }

  private var staticTransitionRequestID: ProjectPreviewStaticTransitionID {
    ProjectPreviewStaticTransitionID(
      representedRequest: previewState.representedRequest,
      transitionURL: previewState.transitionURL
    )
  }

  private var fallbackRequestID: ProjectPreviewFallbackRequestID? {
    ProjectPreviewFallbackRequestID(project: project, contentRevision: contentRevision)
  }

  private var isResolvingFallback: Bool {
    guard let request = fallbackRequestID else { return false }
    return fallback?.request != request
  }

  /// The progressive loader deliberately retains the previous decoded image
  /// while a replacement is pending. Keep displaying that image here too, so
  /// moving static previews into SwiftUI does not reintroduce loading flashes.
  private var retainedStaticPreview: (image: CGImage, sourceURL: URL)? {
    guard let image = previewState.image,
      let sourceURL = previewState.representedURL
    else { return nil }
    return (image, sourceURL)
  }

  private var transitionStaticPreview: (image: CGImage, sourceURL: URL)? {
    guard let image = previewState.transitionImage,
      let sourceURL = previewState.transitionURL
    else { return nil }
    return (image, sourceURL)
  }

  private var animatedPreviewURL: URL? {
    guard playsAnimatedPreview,
      let previewURL = resolvedPreviewURL,
      ProjectPreviewAnimationPolicy.supportsAnimation(at: previewURL),
      mountedAnimatedPreviewRequest == requestID
    else { return nil }
    return previewURL
  }

  private var previewLayerPlan: ProjectPreviewLayerPlan {
    ProjectPreviewLayerPlan.resolve(
      hasDecodedStill: retainedStaticPreview != nil,
      hasTransitionStill: transitionStaticPreview != nil,
      hasMountedAnimation: animatedPreviewURL != nil
    )
  }

  private func retainIfNeeded(
    _ image: CGImage,
    url: URL,
    quality: ThumbnailImageLoader.Quality
  ) {
    guard retentionPolicy == .pinned else { return }
    ThumbnailImageLoader.shared.pinCachedImage(image, for: url, quality: quality)
    continuity?.retain(image, sourceURL: url, quality: quality)
  }

  private static func cachedImage(
    for url: URL,
    retentionPolicy: ProjectPreviewRetentionPolicy
  ) -> ThumbnailImageLoader.MemoryCacheHit? {
    if retentionPolicy == .pinned,
      let pinned = ThumbnailImageLoader.shared.bestPinnedImage(for: url)
    {
      return pinned
    }
    return ThumbnailImageLoader.shared.bestMemoryCachedImage(for: url)
  }

  private static func immediatePreviewURL(for project: WallpaperProject) -> URL? {
    if let previewURL = project.previewURL { return previewURL }
    if project.kind == .image { return project.entryURL }
    return nil
  }
}

private struct ProjectPreviewLoadingID: Hashable {
  let request: ProjectPreviewRequestID
  let isResolvingFallback: Bool
  let playsAnimatedPreview: Bool
  let permitsHighResolution: Bool
}

private struct ProjectPreviewAnimatedMountID: Hashable {
  let request: ProjectPreviewRequestID
  let playsAnimatedPreview: Bool
  let permitsAnimatedMount: Bool
  let delayMilliseconds: Int
}

private struct ProjectPreviewStaticTransitionID: Hashable {
  let representedRequest: ProjectPreviewRequestID?
  let transitionURL: URL?
}

struct ProjectPreviewFallbackRequestID: Hashable {
  let projectID: String
  let kind: WallpaperKind
  let directoryURL: URL
  let entryURL: URL?
  let contentRevision: UInt64

  init?(project: WallpaperProject, contentRevision: UInt64) {
    guard project.previewURL == nil, project.kind != .image || project.entryURL == nil else { return nil }
    projectID = project.id
    kind = project.kind
    directoryURL = project.directoryURL
    entryURL = project.entryURL
    self.contentRevision = contentRevision
  }
}

actor ProjectStillPreviewResolver {
  static let shared = ProjectStillPreviewResolver()

  private let synchronizer = SystemWallpaperSynchronizer()

  func previewURL(for project: WallpaperProject) async -> URL? {
    try? await synchronizer.representativeImageURL(for: project)
  }
}

enum ProjectPreviewAnimationPolicy {
  static func supportsAnimation(at url: URL) -> Bool {
    // Wallpaper Engine authors animated library icons as GIF previews. The
    // AppKit path preserves their frame timing instead of flattening index
    // zero through the progressive CGImage thumbnail decoder.
    url.pathExtension.caseInsensitiveCompare("gif") == .orderedSame
  }
}

struct AnimatedProjectPreview: NSViewRepresentable {
  let sourceURL: URL
  let kind: WallpaperKind
  var pausesAnimatedPlayback = false

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(
    sourceURL: URL,
    kind: WallpaperKind = .unknown,
    pausesAnimatedPlayback: Bool = false
  ) {
    self.sourceURL = sourceURL
    self.kind = kind
    self.pausesAnimatedPlayback = pausesAnimatedPlayback
  }

  func makeNSView(context: Context) -> CrossfadingAnimatedProjectPreviewView {
    let previewView = CrossfadingAnimatedProjectPreviewView()
    previewView.setSourceURL(sourceURL, kind: kind, animated: false)
    previewView.setAnimatedPlaybackPaused(pausesAnimatedPlayback || reduceMotion)
    return previewView
  }

  func updateNSView(_ nsView: CrossfadingAnimatedProjectPreviewView, context: Context) {
    nsView.setSourceURL(sourceURL, kind: kind, animated: !reduceMotion)
    nsView.setAnimatedPlaybackPaused(pausesAnimatedPlayback || reduceMotion)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize,
    nsView: CrossfadingAnimatedProjectPreviewView,
    context: Context
  ) -> CGSize? {
    guard let width = proposal.width,
      let height = proposal.height,
      width.isFinite,
      height.isFinite
    else { return nil }
    return CGSize(width: max(0, width), height: max(0, height))
  }

  static func dismantleNSView(
    _ nsView: CrossfadingAnimatedProjectPreviewView,
    coordinator: ()
  ) {
    nsView.stopAnimating()
  }
}

final class CrossfadingAnimatedProjectPreviewView: NSView {
  static let transitionDuration = 0.14

  private(set) var sourceURL: URL?
  private(set) var kind: WallpaperKind?

  private var currentPreview: AnimatedProjectPreviewLayerView?
  private var transitionGeneration = 0
  private var animatedPlaybackIsPaused = false

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
  }

  convenience init() {
    self.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    nil
  }

  func setSourceURL(_ sourceURL: URL, kind: WallpaperKind, animated: Bool) {
    setPreview(
      sourceURL: sourceURL,
      kind: kind,
      staticImage: nil,
      animated: animated
    )
  }

  func setImage(
    _ image: CGImage,
    sourceURL: URL,
    kind: WallpaperKind,
    animated: Bool
  ) {
    if self.sourceURL == sourceURL,
      self.kind == kind,
      let currentPreview,
      !currentPreview.isAnimated
    {
      currentPreview.setImage(image)
      return
    }

    setPreview(
      sourceURL: sourceURL,
      kind: kind,
      staticImage: image,
      animated: animated
    )
  }

  private func setPreview(
    sourceURL: URL,
    kind: WallpaperKind,
    staticImage: CGImage?,
    animated: Bool
  ) {
    guard
      self.sourceURL != sourceURL
        || self.kind != kind
        || currentPreview?.isAnimated != (staticImage == nil)
    else { return }

    let incoming = AnimatedProjectPreviewLayerView(
      sourceURL: sourceURL,
      kind: kind,
      staticImage: staticImage
    )
    guard incoming.hasImage else {
      // A failed GIF must not keep playing the previous project's artwork.
      stopAnimating()
      return
    }
    incoming.setAnimatedPlaybackPaused(animatedPlaybackIsPaused)

    transitionGeneration += 1
    let generation = transitionGeneration
    let outgoing = currentPreview

    // A rapid third selection should crossfade from the most recently visible
    // GIF instead of retaining a stack of superseded animated image views.
    for case let stale as AnimatedProjectPreviewLayerView in subviews
    where stale !== outgoing {
      stale.stopAnimating()
      stale.removeFromSuperview()
    }

    outgoing?.alphaValue = 1
    incoming.frame = bounds
    incoming.autoresizingMask = [.width, .height]
    addSubview(incoming)
    incoming.layoutSubtreeIfNeeded()

    currentPreview = incoming
    self.sourceURL = sourceURL
    self.kind = kind

    guard let outgoing, animated else {
      outgoing?.stopAnimating()
      outgoing?.removeFromSuperview()
      incoming.alphaValue = 1
      return
    }

    incoming.alphaValue = 0
    NSAnimationContext.runAnimationGroup { context in
      context.duration = Self.transitionDuration
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      incoming.animator().alphaValue = 1
    } completionHandler: { [weak self, weak outgoing] in
      MainActor.assumeIsolated {
        guard let self, self.transitionGeneration == generation else { return }
        outgoing?.stopAnimating()
        outgoing?.removeFromSuperview()
      }
    }
  }

  override func layout() {
    super.layout()
    for subview in subviews {
      subview.frame = bounds
    }
  }

  func setAnimatedPlaybackPaused(_ isPaused: Bool) {
    guard animatedPlaybackIsPaused != isPaused else { return }
    animatedPlaybackIsPaused = isPaused
    for case let preview as AnimatedProjectPreviewLayerView in subviews {
      preview.setAnimatedPlaybackPaused(isPaused)
    }
  }

  func stopAnimating() {
    transitionGeneration += 1
    for case let preview as AnimatedProjectPreviewLayerView in subviews {
      preview.stopAnimating()
      preview.removeFromSuperview()
    }
    currentPreview = nil
    sourceURL = nil
    kind = nil
    animatedPlaybackIsPaused = false
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    nil
  }
}

private final class AnimatedProjectPreviewLayerView: NSView {
  let imageView = AnimatedProjectPreviewImageView()

  var hasImage: Bool { imageView.image != nil }
  let isAnimated: Bool

  init(sourceURL: URL, kind _: WallpaperKind, staticImage: CGImage? = nil) {
    isAnimated = staticImage == nil
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    if isAnimated {
      // GIF representations can decode lazily after the layer is mounted.
      // Keep that interval neutral and adaptive; still-image layers remain
      // transparent so their crossfade cannot tint the outgoing preview.
      updateAnimatedPreviewBackground()
    }
    addSubview(imageView)
    if let staticImage {
      imageView.setImage(staticImage, sourceURL: sourceURL)
    } else {
      imageView.setSourceURL(sourceURL)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    nil
  }

  override func layout() {
    super.layout()
    // Library artwork always covers its tile. Wallpaper presentation scaling
    // belongs to desktop playback and must not letterbox card thumbnails.
    imageView.frame = aspectFillFrame(for: imageView.image?.size, in: bounds)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    if isAnimated {
      updateAnimatedPreviewBackground()
    }
  }

  func stopAnimating() {
    imageView.stopAnimating()
  }

  func setAnimatedPlaybackPaused(_ isPaused: Bool) {
    guard isAnimated else { return }
    imageView.setAnimatedPlaybackPaused(isPaused)
  }

  func setImage(_ image: CGImage) {
    guard !isAnimated, let sourceURL = imageView.sourceURL else { return }
    imageView.setImage(image, sourceURL: sourceURL)
    needsLayout = true
  }

  private func aspectFillFrame(for imageSize: NSSize?, in bounds: NSRect) -> NSRect {
    guard let imageSize,
      imageSize.width > 0,
      imageSize.height > 0,
      bounds.width > 0,
      bounds.height > 0
    else { return bounds }

    let scale = max(
      bounds.width / imageSize.width,
      bounds.height / imageSize.height
    )
    let scaledSize = NSSize(
      width: imageSize.width * scale,
      height: imageSize.height * scale
    )
    return NSRect(
      x: bounds.midX - (scaledSize.width / 2),
      y: bounds.midY - (scaledSize.height / 2),
      width: scaledSize.width,
      height: scaledSize.height
    )
  }

  private func updateAnimatedPreviewBackground() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
  }
}

final class AnimatedProjectPreviewImageView: NSImageView {
  private(set) var sourceURL: URL?
  private var sourceIsAnimated = false
  private var animatedPlaybackIsPaused = false

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    imageFrameStyle = .none
    imageAlignment = .alignCenter
    imageScaling = .scaleProportionallyUpOrDown
    animates = true
  }

  convenience init() {
    self.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    nil
  }

  func setSourceURL(_ sourceURL: URL) {
    guard self.sourceURL != sourceURL else { return }
    self.sourceURL = sourceURL
    sourceIsAnimated = true
    image = NSImage(contentsOf: sourceURL)
    animates = !animatedPlaybackIsPaused
  }

  func setImage(_ image: CGImage, sourceURL: URL) {
    self.sourceURL = sourceURL
    sourceIsAnimated = false
    self.image = NSImage(
      cgImage: image,
      size: NSSize(width: image.width, height: image.height)
    )
    animates = false
  }

  func setAnimatedPlaybackPaused(_ isPaused: Bool) {
    guard animatedPlaybackIsPaused != isPaused else { return }
    animatedPlaybackIsPaused = isPaused
    if sourceIsAnimated {
      animates = !isPaused
    }
  }

  func stopAnimating() {
    animates = false
    image = nil
    sourceURL = nil
    sourceIsAnimated = false
    animatedPlaybackIsPaused = false
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    // The surrounding SwiftUI card/button owns selection, double-click,
    // favorite, and context-menu interaction.
    nil
  }
}
