import SwiftUI
import UniformTypeIdentifiers

/// Only an opaque, single-use token crosses the pasteboard. The ordered IDs
/// stay in the originating library, including if the drag is cancelled.
struct LibraryWallpaperDrag {
  static let type = UTType(exportedAs: "com.keiraengine.keira.wallpaper-selection", conformingTo: .data)
  let token = UUID()
  let projectIDs: [String]
}

extension WallpaperStore {
  func beginWallpaperDrag(_ project: WallpaperProject) -> NSItemProvider {
    let drag = LibraryWallpaperDrag(projectIDs: selectedProjectIDs(including: project))
    wallpaperDrag = drag
    let provider = NSItemProvider()
    let data = Data(drag.token.uuidString.utf8)
    provider.registerDataRepresentation(forTypeIdentifier: LibraryWallpaperDrag.type.identifier,
                                        visibility: .ownProcess) { completion in
      completion(data, nil)
      return nil
    }
    return provider
  }

  func finishWallpaperDrop(_ token: UUID, into playlistID: UUID) {
    guard let drag = wallpaperDrag, token == drag.token else { return }
    wallpaperDrag = nil
    guard playlistsAreEditable, playlist(withID: playlistID) != nil else { return }
    let available = drag.projectIDs.filter { project(withID: $0) != nil }
    guard !available.isEmpty else { return }
    addProjectIDs(available, to: playlistID)
  }
}

struct CollectionDropTarget: ViewModifier {
  let store: WallpaperStore
  let playlistID: UUID
  @State private var targeted = false
  @State private var hovered = false

  func body(content: Content) -> some View {
    content
      .background {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .fill(targeted ? Color.accentColor.opacity(0.22) : Color.primary.opacity(hovered ? 0.07 : 0))
          .strokeBorder(Color.accentColor.opacity(targeted ? 1 : 0), lineWidth: 1.5)
          .padding(.horizontal, -6)
          .padding(.vertical, -3)
          .animation(.easeOut(duration: 0.1), value: hovered)
          .allowsHitTesting(false)
      }
      .onHover { hovered = $0 }
      .overlay {
        CollectionDropSurface(store: store, playlistID: playlistID, targeted: $targeted)
          .padding(.horizontal, -6)
          .padding(.vertical, -3)
      }
  }
}

private struct CollectionDropSurface: NSViewRepresentable {
  let store: WallpaperStore
  let playlistID: UUID
  @Binding var targeted: Bool

  func makeNSView(context: Context) -> DropView {
    let view = DropView()
    view.registerForDraggedTypes([DropView.type])
    view.setAccessibilityElement(false)
    return view
  }

  func updateNSView(_ view: DropView, context: Context) {
    view.store = store
    view.playlistID = playlistID
    view.targeted = $targeted
  }

  final class DropView: NSView {
    static let type = NSPasteboard.PasteboardType(LibraryWallpaperDrag.type.identifier)
    weak var store: WallpaperStore?
    var playlistID: UUID?
    var targeted: Binding<Bool>?

    // Keep selection, right-click and the List's own reorder drag on the row.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      guard store?.playlistsAreEditable == true, sender.draggingPasteboard.availableType(from: [Self.type]) != nil else { return [] }
      targeted?.wrappedValue = true
      return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
      targeted?.wrappedValue = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
      targeted?.wrappedValue = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      targeted?.wrappedValue = false
      guard let store, let playlistID, let data = sender.draggingPasteboard.data(forType: Self.type), data.count == 36,
            let token = UUID(uuidString: String(decoding: data, as: UTF8.self)),
            store.wallpaperDrag?.token == token else { return false }
      store.finishWallpaperDrop(token, into: playlistID)
      return true
    }
  }
}

struct LibraryDragPreview: View {
  let project: WallpaperProject
  let count: Int
  let revision: UInt64

  var body: some View {
    ZStack(alignment: .topTrailing) {
      ProjectPreview(project: project, contentRevision: revision, playsAnimatedPreview: false)
        .frame(width: 76, height: 76)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.45)) }
        .shadow(radius: 3, y: 2)
        .padding(8)
      if count > 1 {
        Text("\(count)").font(.callout.bold()).monospacedDigit()
          .foregroundStyle(.white)
          .padding(.horizontal, 6).frame(minWidth: 22, minHeight: 22)
          .background(.red, in: Capsule())
          .overlay { Capsule().strokeBorder(.white, lineWidth: 1.5) }
      }
    }
  }
}
