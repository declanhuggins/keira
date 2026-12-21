import SwiftUI

/// Adds the compact browser's overlaid status bar around inspector content.
/// Compact mode hosts it as a width-flexible window root so live resizing can
/// reflow naturally instead of clipping an expanded split hierarchy.
struct CompactLibraryBrowserView<Content: View>: View {
  @Bindable var store: WallpaperStore
  let isCompact: Bool
  private let content: Content

  init(
    store: WallpaperStore,
    isCompact: Bool,
    @ViewBuilder content: () -> Content
  ) {
    self.store = store
    self.isCompact = isCompact
    self.content = content()
  }

  var body: some View {
    ZStack(alignment: .bottom) {
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .safeAreaInset(edge: .bottom, spacing: 0) {
          if isCompact {
            Color.clear
              .frame(height: LibraryShellMetrics.libraryStatusBarHeight)
              .accessibilityHidden(true)
          }
        }
        .clipped()

      LibraryStatusBar(
        store: store,
        matchesCompactToolbar: isCompact
      )
      .offset(y: isCompact ? 0 : 28)
      .opacity(isCompact ? 1 : 0)
      .allowsHitTesting(isCompact)
      .accessibilityHidden(!isCompact)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .clipped()
    .background {
      // Match the full library's leading source pane with the same
      // semantic, behind-window Liquid Glass surface.
      KeiraSidebarMaterial()
    }
  }
}
