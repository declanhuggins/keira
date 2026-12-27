import AppKit
import SwiftUI

@MainActor
func copyMenuText(_ text: String) {
  let board = NSPasteboard.general
  board.clearContents()
  board.setString(text, forType: .string)
}

struct WallpaperTitleCopyActions: View {
  let title: String
  let translation: String?
  let copy: (String) -> Void

  var body: some View {
    if let translation, translation != title {
      Button("Translated Title") { copy(translation) }
      Button("Original Title") { copy(title) }
    } else {
      Button("Title") { copy(title) }
    }
  }
}

struct WorkshopCopyActions: View {
  let id: String

  var body: some View {
    if let links = WorkshopLinks(id) {
      Divider()
      Button("Workshop Link") { copyMenuText(links.page.absoluteString) }
      Button("Workshop ID") { copyMenuText(id) }
    }
  }
}

struct WorkshopOpenActions: View {
  let links: WorkshopLinks

  var body: some View {
    if NSWorkspace.shared.urlForApplication(toOpen: links.steam) != nil {
      Button("Open in Steam", systemImage: "arrow.up.forward.app") {
        SteamWorkshopItemOpener.open(links)
      }
    }
    Button("Open Workshop Page", systemImage: "safari") {
      NSWorkspace.shared.open(links.page)
    }
  }
}

struct WallpaperFileActions: View {
  let store: WallpaperStore
  let project: WallpaperProject

  var body: some View {
    if project.supportsEditorCopy {
      Button("Edit in Wallpaper Editor…", systemImage: "square.and.pencil") {
        WallpaperEditorWindowController.shared.show(store: store, editing: project)
      }
      .help("Edit a separate copy. The original wallpaper stays unchanged.")
    }
    WallpaperSharingActions(store: store, projects: [project])
    Divider()
    Button("Show in Finder", systemImage: "folder") { store.reveal(project) }
    if let id = project.workshopID, let links = WorkshopLinks(id) {
      Menu("Steam Workshop", systemImage: "storefront") {
        WorkshopOpenActions(links: links)
        if SteamWorkshopCredentials.shared.canManageSubscriptions {
          Divider()
          SteamWorkshopSubscriptionMenuButton(
            library: store, project: project, publishedFileID: id,
            isLocallySubscribed: store.metadata(for: project).steamSubscribedAt != nil
          )
        }
      }
    }
    Menu("Copy", systemImage: "doc.on.doc") {
      WallpaperTitleCopyActions(
        title: project.title, translation: project.translatesTitle ? store.titleIndex.translations[project.title] : nil,
        copy: store.copyWallpaperTitle
      )
      if let id = project.workshopID ?? project.sourceWorkshopID { WorkshopCopyActions(id: id) }
      Divider()
      Button("Wallpaper Identifier") { store.copyIdentifier(for: project) }
      Button("File Path") { store.copyPath(for: project) }
    }
  }
}

struct AddWallpapersToPlaylistMenu: View {
  let store: WallpaperStore
  let projectIDs: [String]
  var showsCount = true
  var create: (() -> Void)? = nil

  var body: some View {
    if create != nil || !store.playlists.isEmpty {
      Menu(
        !showsCount || projectIDs.count == 1 ? "Add to Collection" : "Add \(projectIDs.count) Wallpapers to Collection",
        systemImage: "text.badge.plus"
      ) {
        ForEach(store.playlists) { playlist in
          let included = playlist.containsAllWallpapers(projectIDs)
          Button {
            store.addProjectIDs(projectIDs, to: playlist.id)
          } label: {
            if included {
              Label(playlist.name, systemImage: "checkmark")
            } else {
              Label(playlist.name, systemImage: playlist.icon.rawValue)
            }
          }
          .disabled(included)
        }
        if let create {
          if !store.playlists.isEmpty { Divider() }
          Button("Create Collection…", systemImage: "plus", action: create)
        }
      }
      .disabled(!store.playlistsAreEditable)
    }
  }
}

struct WallpaperAutomationMenu: View {
  let store: WallpaperStore
  let project: WallpaperProject

  var body: some View {
    Menu("Automate", systemImage: "clock") {
      ForEach(WallpaperTrigger.allCases) { trigger in
        Button(trigger.title) {
          WallpaperAutomation.shared.set(trigger, to: project.id)
          let needsLocation = (trigger == .sunrise || trigger == .sunset) && WallpaperAutomation.shared.rules.latitude == nil
          store.presentNotice(UserNotice(message: needsLocation
            ? "Set a location in Settings → Automation to use sunrise and sunset."
            : "Assigned to \(trigger.title).", style: .info))
        }
      }
      Divider()
      Button("Assign to This Space Until Quit") { WallpaperAutomation.shared.assignCurrentSpace(project) }
      Button("Forget This Space") { WallpaperAutomation.shared.clearCurrentSpace() }
        .disabled(WallpaperAutomation.shared.activeSpaceID == nil)
    }.disabled(!store.allowsAutomation(project))
  }
}

/// A batch exports one portable file per item. Scene rendering and unpacking
/// always target a single wallpaper, never the first item in a selection.
enum WallpaperExportOptions: Equatable {
  case file
  case files
  case scene(WallpaperProject)

  init?(_ projects: [WallpaperProject]) {
    guard let first = projects.first else { return nil }
    if projects.count > 1 { self = .files }
    else if first.kind == .scene { self = .scene(first) }
    else { self = .file }
  }
}

struct WallpaperSharingActions: View {
  let store: WallpaperStore
  let projects: [WallpaperProject]

  var body: some View {
    if let options = WallpaperExportOptions(projects) {
      Button("Share…", systemImage: "square.and.arrow.up") {
        WallpaperSharing.begin(projects, store: store, save: false)
      }
      if case .scene(let project) = options {
        Menu("Export", systemImage: "square.and.arrow.down") {
          Button("Wallpaper File…", systemImage: "doc.zipper", action: exportFiles)
          Divider()
          SceneExportActions(store: store, project: project)
        }
      } else {
        Button(options == .file ? "Export Wallpaper File…" : "Export Wallpaper Files…",
               systemImage: "square.and.arrow.down", action: exportFiles)
      }
    }
  }

  private func exportFiles() {
    WallpaperSharing.begin(projects, store: store, save: true)
  }
}

private struct SceneExportActions: View {
  let store: WallpaperStore
  let project: WallpaperProject

  var body: some View {
    let playable = store.selectedProjectID == project.id ? store.selectedProjectCanApply : project.canApply
    Group {
      Button("Live Photo…", systemImage: "livephoto") {
        SceneMovieExport.choose(.livePhoto, project: project, store: store)
      }
      Button("Android Video…", systemImage: "film") {
        SceneMovieExport.choose(.android, project: project, store: store)
      }
    }
    .disabled(!playable || !store.settings.enablesExperimentalSceneRuntime)
    if let package = project.scenePackageURL, FileManager.default.fileExists(atPath: package.path) {
      Divider()
      Button(store.isUnpacking ? "Unpacking…" : "Unpack Scene Package…", systemImage: "shippingbox") {
        store.unpackScene(project)
      }
      .disabled(store.isUnpacking)
    }
  }
}

struct WallpaperOrganizationActions: View {
  let store: WallpaperStore
  let project: WallpaperProject
  let dialogs: WallpaperActionDialogs

  var body: some View {
    let projectIDs = [project.id]
    AddWallpapersToPlaylistMenu(store: store, projectIDs: projectIDs) {
      dialogs.playlistCreationRequest = PlaylistCreationRequest(projectIDs: projectIDs)
    }
    Button(store.isFavorite(project) ? "Remove from Favorites" : "Add to Favorites",
           systemImage: store.isFavorite(project) ? "heart.slash" : "heart") {
      store.toggleFavorite(project)
    }
    Button(store.isHidden(project) ? "Unhide Wallpaper" : "Hide from Library",
           systemImage: store.isHidden(project) ? "eye" : "eye.slash") {
      store.toggleHidden(project)
    }
  }
}
