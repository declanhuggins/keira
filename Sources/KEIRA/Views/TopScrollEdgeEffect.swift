import SwiftUI

extension View {
  @ViewBuilder
  func keiraTopScrollEdgeEffect(isEnabled: Bool) -> some View {
    if #available(macOS 26.0, *), isEnabled {
      scrollEdgeEffectStyle(.soft, for: .top)
    } else {
      self
    }
  }
}

/// Sample both masks at fixed window heights. A glyph crossing the edge
/// can be sharp at the baseline and soft at the cap line.
enum SidebarRowEdge {
  static let height = LibraryShellMetrics.unifiedToolbarHeight

  static func interval(top: CGFloat, height rowHeight: CGFloat) -> ClosedRange<CGFloat> {
    let length = max(1, rowHeight)
    return (-top / length)...((height - top) / length)
  }

  static func mask(top: CGFloat, height rowHeight: CGFloat, softened: Bool) -> LinearGradient {
    let range = interval(top: top, height: rowHeight)
    return LinearGradient(
      stops: softened
        ? [.init(color: .clear, location: 0),
           .init(color: .white.opacity(0.1), location: 0.50),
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
    // List cells have separate hosting roots. Use the window coordinate
    // space so the gradient stays put as rows scroll through it.
    mask {
      GeometryReader { proxy in
        let top = proxy.frame(in: .global).minY
        if top >= SidebarRowEdge.height {
          Color.white
        } else {
          SidebarRowEdge.mask(top: top, height: proxy.size.height, softened: false)
        }
      }
    }
    .overlay {
      GeometryReader { proxy in
        let top = proxy.frame(in: .global).minY
        if top < SidebarRowEdge.height {
          self.frame(width: proxy.size.width, height: proxy.size.height)
            .blur(radius: 1.7)
            .mask(SidebarRowEdge.mask(top: top, height: proxy.size.height, softened: true))
        }
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }
}
