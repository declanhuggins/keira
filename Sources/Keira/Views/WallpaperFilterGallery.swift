import CoreImage
import SwiftUI

/// Live choices update the wallpaper immediately. Escape restores just the
/// two values owned by the gallery, leaving any other edits alone.
struct WallpaperFilterSelection {
  static let columnCount = 3
  let filter: WallpaperImageFilter
  let strength: Double

  init(_ presentation: WallpaperPresentation) {
    filter = presentation.imageFilter
    strength = presentation.imageFilterStrength
  }

  func restoring(in presentation: WallpaperPresentation) -> WallpaperPresentation {
    var value = presentation
    value.imageFilter = filter
    value.imageFilterStrength = strength
    return value
  }

  func applying(_ choice: WallpaperImageFilter, to presentation: WallpaperPresentation) -> WallpaperPresentation {
    var value = presentation
    value.imageFilter = choice
    value.imageFilterStrength = choice == .none || strength == 0 ? 1 : strength
    return value
  }

  static func destination(
    from current: WallpaperImageFilter, direction: LibraryGridNavigationDirection,
    in choices: [WallpaperImageFilter]
  ) -> WallpaperImageFilter? {
    LibraryGridNavigation.destinationIndex(
      from: choices.firstIndex(of: current) ?? 0, direction: direction,
      itemCount: choices.count, columnCount: columnCount
    ).map { choices[$0] }
  }
}

/// A still per project keeps the comparison stable, including for animated previews.
struct WallpaperFilterGallery: View {
  let project: WallpaperProject?
  @Binding var presentation: WallpaperPresentation
  @State private var showsEffects: Bool
  @State private var initial: WallpaperFilterSelection
  @State private var original: CGImage?
  @State private var previews: [WallpaperImageFilter: CGImage] = [:]
  @FocusState private var gridFocused: Bool
  @Environment(\.dismiss) private var dismiss

  init(project: WallpaperProject?, presentation: Binding<WallpaperPresentation>) {
    self.project = project
    _presentation = presentation
    _showsEffects = State(initialValue: presentation.wrappedValue.imageFilter.isKeiraEffect)
    _initial = State(initialValue: WallpaperFilterSelection(presentation.wrappedValue))
  }

  private var choices: [WallpaperImageFilter] {
    [.none] + (showsEffects ? WallpaperImageFilter.keiraEffects : WallpaperImageFilter.wallpaperEngineFilters)
  }

  var body: some View {
    VStack(spacing: 12) {
      Picker("Filter collection", selection: $showsEffects) {
        Text("Classics").tag(false)
        Text("Keira Effects").tag(true)
      }
      .labelsHidden()
      .pickerStyle(.segmented)
      .padding(.horizontal, 15)

      ScrollViewReader { proxy in
        ScrollView {
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12),
                                  count: WallpaperFilterSelection.columnCount), spacing: 12) {
            ForEach(choices) { filter in
              tile(filter).id(filter)
            }
          }
          .padding(.horizontal, 15)
          .padding(.vertical, 4)
        }
        .id(showsEffects)
        .frame(height: 312)
        .scrollBounceBehavior(.basedOnSize)
        .focusable()
        .focused($gridFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
          guard press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty
          else { return .ignored }
          let direction: LibraryGridNavigationDirection
          switch press.key {
          case .leftArrow: direction = .left
          case .rightArrow: direction = .right
          case .upArrow: direction = .up
          case .downArrow: direction = .down
          default: return .ignored
          }
          if let next = WallpaperFilterSelection.destination(
            from: presentation.imageFilter, direction: direction, in: choices
          ) {
            select(next)
            proxy.scrollTo(next)
          }
          return .handled
        }
        .onKeyPress(.return) {
          dismiss()
          return .handled
        }
        .onAppear {
          gridFocused = true
          if choices.contains(presentation.imageFilter) {
            proxy.scrollTo(presentation.imageFilter, anchor: .center)
          }
        }
      }
      .task {
        guard original == nil, let project else { return }
        let url: URL?
        if let preview = project.previewURL {
          url = preview
        } else {
          url = await ProjectStillPreviewResolver.shared.previewURL(for: project)
        }
        guard let url else { return }
        let image = await ThumbnailImageLoader.shared.image(for: url, quality: .high)
        guard !Task.isCancelled else { return }
        original = image
      }

      if initial.strength > 0 && initial.strength < 1 {
        Text("Previews at 100% strength")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .controlSize(.regular)
    .padding(.vertical, 14)
    .frame(width: 396)
    .onExitCommand {
      presentation = initial.restoring(in: presentation)
      dismiss()
    }
  }

  private func select(_ filter: WallpaperImageFilter) {
    gridFocused = true
    presentation = initial.applying(filter, to: presentation)
  }

  private func tile(_ filter: WallpaperImageFilter) -> some View {
    let selected = presentation.imageFilter == filter
    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    return Button {
      select(filter)
    } label: {
      VStack(spacing: 5) {
        shape.fill(.quaternary)
          .overlay {
            if let image = previews[filter] {
              Image(decorative: image, scale: 2)
                .resizable()
                .scaledToFill()
            } else {
              Image(systemName: "camera.filters").foregroundStyle(.secondary)
            }
          }
          .frame(height: 70)
          .clipShape(shape)
          .overlay(alignment: .topTrailing) {
            if selected {
              Image(systemName: "checkmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.accentColor)
                .font(.system(size: 16, weight: .semibold))
                .shadow(radius: 2)
                .padding(5)
            }
          }
          .overlay {
            if selected { shape.strokeBorder(Color.accentColor, lineWidth: 2) }
          }
        Text(filter.title)
          .font(.caption.weight(selected ? .semibold : .regular))
          .lineLimit(1)
          .minimumScaleFactor(0.85)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(filter.title)
    .accessibilityAddTraits(selected ? .isSelected : [])
    // Start with the visible rows, including when reopening at the last filter.
    .task(id: original != nil) {
      guard let original, previews[filter] == nil else { return }
      let image = await FilterThumbnailRenderer.shared.render(original, filter: filter)
      guard !Task.isCancelled else { return }
      previews[filter] = image
    }
  }
}

private actor FilterThumbnailRenderer {
  static let shared = FilterThumbnailRenderer()
  private let context = CIContext(options: [.cacheIntermediates: false])

  func render(_ image: CGImage, filter: WallpaperImageFilter) -> CGImage? {
    guard !Task.isCancelled else { return nil }
    let size = CGRect(x: 0, y: 0, width: 228, height: 140)
    let scale = max(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
    let centered = CGAffineTransform(
      a: scale, b: 0, c: 0, d: scale,
      tx: size.midX - CGFloat(image.width) * scale / 2,
      ty: size.midY - CGFloat(image.height) * scale / 2
    )
    var result = CIImage(cgImage: image).transformed(by: centered).cropped(to: size)
    if filter == .softFocus || filter == .glassMosaic { result = result.clampedToExtent() }
    // Preserve enough detail to judge a spatial effect on a 114-point tile.
    for operation in WallpaperFilterPipeline.presetFilters(filter, strength: 1, radiusScale: 0.32) {
      operation.setValue(result, forKey: kCIInputImageKey)
      guard let output = operation.outputImage else { return nil }
      result = output
    }
    return context.createCGImage(result, from: size)
  }
}
