import SwiftUI

extension View {
  @ViewBuilder
  func keiraTopScrollEdgeEffect(isEnabled: Bool) -> some View {
    if #available(macOS 26.0, *) {
      // Changing view identity here resets the inspector's scroll position
      // and all of its task-backed controls when switching window modes.
      scrollEdgeEffectStyle(isEnabled ? .soft : nil, for: .top)
    } else {
      self
    }
  }
}

extension EnvironmentValues {
  @Entry var sidebarHasDetachedToolbar = false
}

/// Sample both masks at fixed window heights. A glyph crossing the edge
/// can be sharp at the baseline and soft at the cap line.
enum SidebarRowEdge {
  static let height = LibraryShellMetrics.unifiedToolbarHeight

  // The detached toolbar hides the first 52 points. Keep the soft portion
  // of the gradient in the visible strip before the first section heading.
  static func bottom(detached: Bool) -> CGFloat { detached ? height + 13 : height }

  static func interval(top: CGFloat, height rowHeight: CGFloat, detached: Bool = false) -> ClosedRange<CGFloat> {
    let length = max(1, rowHeight)
    let start = detached ? height - 13 : 0
    return ((start - top) / length)...((bottom(detached: detached) - top) / length)
  }

  static func mask(top: CGFloat, height rowHeight: CGFloat, softened: Bool, detached: Bool) -> LinearGradient {
    let range = interval(top: top, height: rowHeight, detached: detached)
    return LinearGradient(
      stops: softened
        ? [.init(color: .clear, location: 0),
           .init(color: .white.opacity(detached ? 0 : 0.1), location: 0.50),
           .init(color: .white.opacity(0.58), location: 0.70),
           .init(color: .white.opacity(0.38), location: 0.80),
           .init(color: .clear, location: 0.97)]
        : [.init(color: .clear, location: 0.65),
           .init(color: .white.opacity(0.12), location: 0.73),
           .init(color: .white.opacity(0.76), location: 0.86),
           .init(color: .white, location: 0.96)],
      startPoint: UnitPoint(x: 0.5, y: range.lowerBound),
      endPoint: UnitPoint(x: 0.5, y: range.upperBound)
    )
  }
}

extension View {
  func sidebarRowEdgeEffect() -> some View {
    modifier(SidebarRowEdgeModifier())
  }
}

private struct SidebarRowEdgeModifier: ViewModifier {
  @Environment(\.sidebarHasDetachedToolbar) private var detached

  func body(content: Content) -> some View {
    let bottom = SidebarRowEdge.bottom(detached: detached)
    // List cells have separate hosting roots. Use the window coordinate
    // space so the gradient stays put as rows scroll through it.
    return content.mask {
      GeometryReader { proxy in
        let top = proxy.frame(in: .global).minY
        if top >= bottom {
          Color.white
        } else {
          SidebarRowEdge.mask(top: top, height: proxy.size.height, softened: false, detached: detached)
        }
      }
    }
    .overlay {
      GeometryReader { proxy in
        let top = proxy.frame(in: .global).minY
        if top < bottom {
          content.frame(width: proxy.size.width, height: proxy.size.height)
            .blur(radius: 1.7)
            .mask(SidebarRowEdge.mask(top: top, height: proxy.size.height, softened: true, detached: detached))
        }
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }
}
