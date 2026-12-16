import SwiftUI

extension View {
  func wallpaperOverlaySymbol(onCard: Bool = true) -> some View {
    let diameter = onCard ? WallpaperCardLayout.modernFavoriteButtonDiameter : 28
    return self
      .shadow(color: .black.opacity(onCard ? 0.65 : 0), radius: 2, y: 1)
      .frame(width: diameter, height: diameter)
  }
}

/// All placements share the same feedback. Only the icon grows on hover,
/// keeping the hit area and the inspector layout stationary.
struct FavoriteButton: View {
  enum Placement { case card, inspector, menuBar }

  let isFavorite: Bool
  let placement: Placement
  let projectTitle: String
  let action: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false
  @State private var pulse = false

  var body: some View {
    let card = placement == .card
    let diameter = card ? WallpaperCardLayout.modernFavoriteButtonDiameter : 28
    Button {
      // Changes from selection, filtering or another view must not bounce.
      if !isFavorite && !reduceMotion { pulse.toggle() }
      action()
    } label: {
      Image(systemName: isFavorite ? "heart.fill" : "heart")
        .resizable()
        .symbolRenderingMode(.monochrome)
        .fontWeight(card ? .semibold : .medium)
        .frame(width: card ? 14 : 18, height: card ? 13 : 16)
        .foregroundStyle(isFavorite || hovered ? Color.pink : (card ? Color.white : Color.primary))
        .contentTransition(.identity)
        .symbolEffect(.bounce, value: pulse)
        .scaleEffect(hovered && !reduceMotion ? 1.1 : 1)
        .animation(.easeOut(duration: 0.14), value: hovered)
        .wallpaperOverlaySymbol(onCard: card)
        .contentShape(.rect(cornerRadius: card ? diameter / 2 : 0))
    }
    .buttonStyle(FavoritePressStyle(reduceMotion: reduceMotion))
    .onHover { hovered = $0 }
    .fixedSize()
    .accessibilityLabel(isFavorite ? "Remove \(projectTitle) from Favorites" : "Add \(projectTitle) to Favorites")
    .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
  }
}

private struct FavoritePressStyle: ButtonStyle {
  let reduceMotion: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(configuration.isPressed ? 0.72 : 1)
      .scaleEffect(configuration.isPressed && !reduceMotion ? 0.9 : 1)
      .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
  }
}
