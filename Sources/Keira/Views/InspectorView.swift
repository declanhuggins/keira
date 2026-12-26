import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct InspectorApplyAvailability: Equatable {
  let projectID: String
  let contentRevision: UInt64
  let canApply: Bool
}

private struct InspectorApplyAvailabilityRequest: Hashable {
  let projectID: String?
  let contentRevision: UInt64
  let permitsValidation: Bool
}

enum InspectorPrompt: View {
  case wallpaper, collection, noMatches

  var body: some View {
    switch self {
    case .wallpaper:
      prompt("photo", "Select a Wallpaper")
    case .collection:
      prompt("rectangle.stack", "Select a Collection", "Click to preview. Double-click to open.")
    case .noMatches:
      prompt("line.3.horizontal.decrease.circle", "No Matching Wallpapers", "Try changing your filters.")
    }
  }

  private func prompt(_ symbol: String, _ title: LocalizedStringKey, _ hint: LocalizedStringKey? = nil) -> some View {
    VStack(spacing: 5) {
      Image(systemName: symbol)
        .font(.system(size: 30, weight: .light))
        .foregroundStyle(.tertiary)
        .padding(.bottom, 6)
        .accessibilityHidden(true)
      Text(title).font(.headline)
      if let hint { Text(hint).font(.callout).foregroundStyle(.secondary) }
    }
    .multilineTextAlignment(.center)
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, 16)
    // The pane supplies the material. Fill it even when the inspector has no scroll view.
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityElement(children: .combine)
  }
}

struct InspectorView: View {
  @Bindable var store: WallpaperStore
  // Discover can inspect an installation outside the current Library filters
  // without mutating the Library selection or triggering select-to-apply.
  var workshopItem: SteamWorkshopItem?

  private var inspectedProject: WallpaperProject? {
    if let workshopItem { return store.installedProject(for: workshopItem) }
    return store.selectedProjectIDs.count > 1 ? nil : store.selectedProject
  }
  var modernContentTopPadding = LibraryShellMetrics.modernInspectorTopContentInset
  var modernScrollerTopInset: CGFloat = 0
  var usesSoftTopScrollEdge = false
  var previewLoadingPolicy = ProjectPreviewLoadingPolicy.immediate
  var previewContinuity: ProjectPreviewContinuity?
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotionEnabled
  @Environment(SteamWorkshopDiscoveryStore.self) private var discovery: SteamWorkshopDiscoveryStore?
  @State private var isPreviewHovered = false
  @State private var creatingCollection: PlaylistCreationRequest?
  @State private var applyAvailability: InspectorApplyAvailability?

  var body: some View {
    Group {
      if workshopItem == nil, store.selectedProjectIDs.count > 1 {
        ScrollView {
          WallpaperSelectionInspector(store: store, projects: store.selectedProjects)
            .padding(.horizontal, inspectorHorizontalInset)
            .padding(.top, inspectorContentTopPadding)
            .padding(.bottom, 20)
            .background { KeiraScrollContentInsetInstaller(topInset: 0).frame(width: 0, height: 0) }
        }
        .contentMargins(.top, inspectorScrollerTopInset, for: .scrollIndicators)
        .keiraTopScrollEdgeEffect(isEnabled: usesSoftTopScrollEdge)
      } else if let project = inspectedProject {
        let canApply = applyAvailability(for: project)
        let metadata = store.metadata(for: project)
        let workshopID = discoverableID(for: project)
        let resolution = metadata.dimensionsDescription
          ?? workshopItem?.displayResolution
          ?? SteamWorkshopItem.displayResolution(in: project.tags)
          ?? workshopID.flatMap { discovery?.creators.resolution(for: $0) }
        let genres = matchingProjectTags(project.tags, group: .genre)
        let features = matchingProjectTags(project.tags, group: .showOnly)
        // Keep ScrollView at the inspector boundary so content clips at the
        // window edge. The initial toolbar clearance is document padding, so
        // it scrolls away instead of moving the viewport's clipping edge.
        ScrollView {
          // Inspector sections below the fold can contain rich descriptions,
          // remote/local images, and many property editors. Building them
          // eagerly makes compact -> library expansion pay for the complete
          // document before its first animation frame. A lazy stack keeps the
          // initially visible preview and actions immediate and realizes the
          // remaining sections only as they approach the viewport.
          LazyVStack(alignment: .leading, spacing: 16) {
            SquareWallpaperGridCell {
              ProjectPreview(
                project: project,
                contentRevision: store.libraryContentGeneration,
                retentionPolicy: .pinned,
                loadingPolicy: previewLoadingPolicy,
                playsAnimatedPreview: MotionPreferenceResolver.allowsPreviewMotion(
                  normalMode: store.settings.inspectorPreviewMotion,
                  hoverMode: store.settings.inspectorPreviewHoverMotion,
                  isHovered: isPreviewHovered,
                  respectsSystemReduceMotion: store.settings.respectsSystemReduceMotion,
                  systemReduceMotionEnabled: systemReduceMotionEnabled
                ),
                continuity: previewContinuity
              )
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .onHover { isPreviewHovered = $0 }

            VStack(alignment: .leading, spacing: 4) {
              HStack(alignment: .top, spacing: 8) {
                WallpaperInspectorTitle(title: project.title, alignment: .leading, allowsTranslation: project.translatesTitle)
                FavoriteButton(
                  isFavorite: store.isFavorite(project),
                  placement: .inspector,
                  projectTitle: project.title
                ) { store.toggleFavorite(project) }
                organizationActions(for: project)
              }
              if let workshopID {
                WorkshopCreatorByline(publishedFileID: workshopID, creatorID: workshopItem?.creatorID,
                                      library: workshopItem == nil ? store : nil)
                  .id(workshopID)
              }
              let details = [project.kind.title, resolution, project.displaySize ?? workshopItem?.displaySize]
                .compactMap { $0 }.joined(separator: " · ")
              if !details.isEmpty {
                Text(verbatim: details).foregroundStyle(.secondary)
              }
            }
            .font(.callout)

            if let id = discoverableID(for: project) {
              HStack(spacing: 8) {
                primaryActionButton(for: project, canApply: canApply, compact: true)
                WorkshopSubscriptionButton(library: store, publishedFileID: id, project: project, item: workshopItem)
                  .id(id)
              }
              .controlSize(.large)
              WorkshopSubscriptionError(publishedFileID: id)
            } else {
              primaryActionButton(for: project, canApply: canApply)
                .controlSize(.large)
            }

            RendererAvailabilityCallout(
              project: project,
              canApply: canApply,
              sceneRuntimeReady: store.isSceneRuntimeAvailabilityResolved
                ? store.sceneRuntimeAvailability.isReady
                : nil,
              sceneRuntimeEnabled: store.settings.enablesExperimentalSceneRuntime
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            WallpaperPropertiesSection(store: store, project: project)
              .frame(maxWidth: .infinity, alignment: .leading)

            if !genres.isEmpty {
              InspectorSection("Genre", systemImage: "theatermasks") {
                WrappingFlowLayout {
                  ForEach(genres, id: \.self) { genre in
                    Text(genre)
                      .font(.caption.weight(.medium))
                      .lineLimit(1)
                      .truncationMode(.tail)
                      .padding(.horizontal, 8)
                      .padding(.vertical, 4)
                      .background(.quaternary, in: Capsule())
                  }
                }
                .padding(.top, 3)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !features.isEmpty {
              InspectorSection("Features", systemImage: "checklist") {
                WrappingFlowLayout {
                  ForEach(features, id: \.self) { feature in
                    Text(feature)
                      .font(.caption.weight(.medium))
                      .lineLimit(1)
                      .truncationMode(.tail)
                      .padding(.horizontal, 8)
                      .padding(.vertical, 4)
                      .background(.quaternary, in: Capsule())
                  }
                }
                .padding(.top, 3)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let description = project.description, !description.isEmpty {
              InspectorSection("About", systemImage: "text.alignleft") {
                RichWallpaperDescriptionView(
                  text: description,
                  baseDirectoryURL: project.directoryURL
                )
                .id(project.id)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 3)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }

            InspectorSection("Information", systemImage: "info.circle") {
              VStack(spacing: 8) {
                InspectorMetadataRow("Type", value: project.kind.title)
                InspectorMetadataRow("Source", value: store.metadata(for: project).source.title)
                InspectorMetadataRow("Age rating", value: project.contentRating.filterTitle)
                InspectorMetadataRow(
                  "Aspect family", value: store.metadata(for: project).aspectGroup.title)
                if let dimensions = resolution {
                  InspectorMetadataRow("Wallpaper resolution", value: dimensions)
                }
                InspectorMetadataRow(
                  "Customizable",
                  value: project.hasMeaningfulCustomization ? "Yes" : "No"
                )
                InspectorMetadataRow(
                  "Audio responsive", value: project.supportsAudioResponse ? "Yes" : "No")
                if let size = project.displaySize {
                  InspectorMetadataRow("Installed size", value: size)
                }
                if let workshopID = project.workshopID {
                  WorkshopIDRow(id: workshopID)
                }
                if let date = store.metadata(for: project).localAddedAt {
                  InspectorMetadataRow(
                    "Added to this Mac",
                    value: date.formatted(date: .abbreviated, time: .omitted)
                  )
                }
                if let date = store.metadata(for: project).steamSubscribedAt {
                  InspectorMetadataRow(
                    "Date subscribed",
                    value: date.formatted(date: .abbreviated, time: .omitted)
                  )
                }
              }
              .font(.callout)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .padding(.horizontal, inspectorHorizontalInset)
          .padding(.top, inspectorContentTopPadding)
          .padding(.bottom, 20)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background {
            // Disable AppKit's automatic titlebar inset without moving the
            // clip view; document padding owns the initial content gap.
            KeiraScrollContentInsetInstaller(topInset: 0)
              .frame(width: 0, height: 0)
          }
        }
        .id(project.id)
        // The compact document still clips and scrolls at the window edge,
        // but its complete indicator rail begins below the glass toolbar.
        .contentMargins(
          .top,
          inspectorScrollerTopInset,
          for: .scrollIndicators
        )
        .keiraTopScrollEdgeEffect(
          isEnabled: usesSoftTopScrollEdge
        )
      } else if workshopItem == nil, let project = store.removedWorkshopSelection,
                let id = project.workshopID, store.settings.enablesWorkshopDiscovery {
        RemovedWorkshopInspector(library: store, project: project, publishedFileID: id,
                                 scrollerTopInset: inspectorScrollerTopInset,
                                 contentTopInset: inspectorContentTopPadding)
          .id(id)
      } else if store.visibleProjects.isEmpty, !store.projects.isEmpty {
        InspectorPrompt.noMatches
      } else {
        InspectorPrompt.wallpaper
      }
    }
    .sheet(item: $creatingCollection) { request in
      QuickPlaylistCreationView(store: store, projectIDs: request.projectIDs)
    }
    .task(id: applyAvailabilityRequest) {
      guard workshopItem != nil, previewLoadingPolicy.permitsHighResolution,
        let project = inspectedProject
      else { return }
      guard
        applyAvailability?.projectID != project.id
          || applyAvailability?.contentRevision != store.libraryContentGeneration
      else { return }
      let contentRevision = store.libraryContentGeneration
      let canApply = await Task.detached(priority: .utility) {
        project.canApply
      }.value
      guard !Task.isCancelled,
        inspectedProject?.id == project.id,
        store.libraryContentGeneration == contentRevision
      else { return }
      applyAvailability = InspectorApplyAvailability(
        projectID: project.id,
        contentRevision: contentRevision,
        canApply: canApply
      )
    }
    .background(Color.clear)
  }

  private var inspectorHorizontalInset: CGFloat {
    LibraryShellMetrics.modernInspectorHorizontalContentInset
  }

  private var inspectorContentTopPadding: CGFloat {
    modernContentTopPadding
  }

  private var inspectorScrollerTopInset: CGFloat {
    modernScrollerTopInset
  }

  private func applyAvailability(for project: WallpaperProject) -> Bool? {
    // Discover can inspect an installation independently of Library selection.
    if workshopItem == nil { return store.selectedProjectCanApply }
    guard applyAvailability?.projectID == project.id,
      applyAvailability?.contentRevision == store.libraryContentGeneration else { return nil }
    return applyAvailability?.canApply
  }

  private var applyAvailabilityRequest: InspectorApplyAvailabilityRequest {
    InspectorApplyAvailabilityRequest(
      projectID: workshopItem == nil ? nil : inspectedProject?.id,
      contentRevision: store.libraryContentGeneration,
      permitsValidation: previewLoadingPolicy.permitsHighResolution
    )
  }

  private func matchingProjectTags(
    _ projectTags: [String],
    group: SidebarFilterGroupID
  ) -> [String] {
    SidebarFilterSchema.group(group).workshopTags.filter { candidate in
      projectTags.contains {
        $0.caseInsensitiveCompare(candidate) == .orderedSame
      }
    }
  }

  private func discoverableID(for project: WallpaperProject) -> String? {
    guard store.settings.enablesWorkshopDiscovery, let id = project.workshopID,
          WorkshopLinks(id) != nil else { return nil }
    return id
  }

  private func organizationActions(for project: WallpaperProject) -> some View {
    Menu {
      let create = { creatingCollection = PlaylistCreationRequest(projectIDs: [project.id]) }
      if store.playlists.isEmpty {
        Button("Create Collection…", systemImage: "text.badge.plus", action: create)
          .disabled(!store.playlistsAreEditable)
      } else {
        AddWallpapersToPlaylistMenu(store: store, projectIDs: [project.id], create: create)
      }
      Divider()
      WallpaperFileActions(store: store, project: project)
      if wallpaperPropertiesAreModified(for: project) {
        Divider()
        Menu("Reset") {
          if store.presentationIsModified(for: project) {
            Button("Presentation") { store.resetPresentation(for: project) }
          }
          if store.hasModifiedProperties(in: project) {
            Button("Wallpaper Settings") { store.resetAllProperties(in: project) }
          }
          if store.presentationIsModified(for: project) && store.hasModifiedProperties(in: project) {
            Divider()
            Button("All Wallpaper Properties") { resetWallpaperProperties(for: project) }
          }
        }
      }
    } label: {
      Image(systemName: "ellipsis")
        .font(.system(size: 16, weight: .semibold))
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel("More actions for \(project.title)")
    .help("Collections and more actions")
  }

  private func primaryActionButton(
    for project: WallpaperProject,
    canApply: Bool?, compact: Bool = false
  ) -> some View {
    Button {
      store.applyManually(project: project, remember: true)
    } label: {
      Label(
        primaryActionTitle(for: project, canApply: canApply, compact: compact),
        systemImage: primaryActionIcon(for: project)
      )
      .lineLimit(1)
      .minimumScaleFactor(0.82)
      .frame(maxWidth: .infinity)
    }
    .keiraProminentGlassButtonStyle()
    .disabled(
      canApply != true
        || (store.applyLifecycle.projectID == project.id
          && store.applyLifecycle.isLoading)
    )
  }

  private func wallpaperPropertiesAreModified(for project: WallpaperProject) -> Bool {
    store.presentationIsModified(for: project) || store.hasModifiedProperties(in: project)
  }

  private func resetWallpaperProperties(for project: WallpaperProject) {
    store.resetPresentation(for: project)
    store.resetAllProperties(in: project)
  }

  private func primaryActionTitle(
    for project: WallpaperProject,
    canApply: Bool?, compact: Bool
  ) -> String {
    if store.applyLifecycle.projectID == project.id, store.applyLifecycle.isLoading {
      return compact ? "Applying…" : "Applying Wallpaper…"
    }
    if canApply == false { return compact ? "Can't Apply" : "Can't Apply Wallpaper" }
    if store.applyLifecycle.projectID == project.id, store.applyLifecycle.isActive {
      return compact ? "Restart" : "Restart Wallpaper"
    }
    if store.applyLifecycle.projectID == project.id,
      store.applyLifecycle.failureMessage != nil
    {
      return "Try Again"
    }
    return compact ? "Apply" : "Apply Wallpaper"
  }

  private func primaryActionIcon(for project: WallpaperProject) -> String {
    if store.applyLifecycle.projectID == project.id, store.applyLifecycle.isLoading {
      return "hourglass"
    }
    if store.applyLifecycle.projectID == project.id, store.applyLifecycle.isActive {
      return "arrow.clockwise"
    }
    return "desktopcomputer"
  }


}

struct WallpaperPropertiesSection: View {
  @Bindable var store: WallpaperStore
  let project: WallpaperProject

  private var schemeColorProperty: WallpaperProperty? {
    WallpaperPropertyLayout.schemeColor(in: project.properties)
  }

  private var hasWallpaperSettings: Bool {
    !WallpaperPropertyLayout.wallpaperSettings(in: project.properties).isEmpty
  }

  private var hasChanges: Bool {
    store.presentationIsModified(for: project) || store.hasModifiedProperties(in: project)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 11) {
      Divider()
      HStack(spacing: 8) {
        Text("Wallpaper Properties")
          .font(.headline)
          .lineLimit(1)
        Spacer(minLength: 0)
        if hasChanges {
          Button("Reset Wallpaper Properties", systemImage: "arrow.counterclockwise", action: resetAll)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Reset Wallpaper Properties")
        }
        if WallpaperKind.libraryCases.contains(project.kind) {
          WallpaperPresetMenu(store: store, project: project)
            .id(project.id)
        }
      }
      .controlSize(.small)

      LazyVStack(alignment: .leading, spacing: 13) {
        if let schemeColorProperty {
          PropertyEditorRow(
            property: schemeColorProperty,
            value: propertyBinding(schemeColorProperty),
            reset: { store.resetProperty(schemeColorProperty, in: project) }
          )
        }

        WallpaperPresentationEditor(
          presentation: presentationBinding,
          projectKind: project.kind,
          defaultScaling: store.settings.scaling,
          defaultMuted: store.settings.muteAudio,
          project: project
        )

        if project.isDynamicPicture {
          Picker("Appearance", selection: presentationBinding.pictureMode) {
            if project.hasPictureSchedule {
              Text("Dynamic (Local Time)").tag(ApplePictureMode.automatic)
              Text("Follow macOS").tag(ApplePictureMode.system)
            } else {
              Text("Follow macOS").tag(ApplePictureMode.automatic)
            }
            Text(project.hasPictureSchedule ? "Day" : "Light").tag(ApplePictureMode.light)
            Text(project.hasPictureSchedule ? "Night" : "Dark").tag(ApplePictureMode.dark)
          }
          .pickerStyle(.menu)
          .help(project.hasPictureSchedule
            ? "Dynamic uses the picture’s scenes and your local clock. Follow macOS uses Light or Dark appearance."
            : "Switch with macOS appearance or keep a fixed version of this picture.")
        }

        if hasWallpaperSettings {
          Divider()
          WallpaperPropertyEditorList(store: store, project: project)
            .id(project.id)
        }

        if store.appliedProjectID == project.id,
          project.kind == .scene,
          !store.scenePropertiesUpdateLive,
          hasWallpaperSettings
        {
          Divider()
          ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
              reloadRequiredLabel
              Spacer(minLength: 8)
              Button("Reload Now") { store.reloadSceneProperties() }
            }

            VStack(alignment: .leading, spacing: 7) {
              reloadRequiredLabel
              Button("Reload Now") { store.reloadSceneProperties() }
            }
          }
        }
      }
      .font(.callout)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var presentationBinding: Binding<WallpaperPresentation> {
    Binding(
      get: { store.presentation(for: project) },
      set: { store.setPresentation($0, for: project) }
    )
  }

  private func propertyBinding(_ property: WallpaperProperty) -> Binding<JSONValue> {
    Binding(
      get: { store.propertyValue(for: property, in: project) ?? .null },
      set: { store.setPropertyValue($0, for: property, in: project) }
    )
  }

  private var reloadRequiredLabel: some View {
    Label("This provider reloads to apply changes.", systemImage: "arrow.clockwise")
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func resetAll() {
    store.resetPresentation(for: project)
    store.resetAllProperties(in: project)
  }
}

private struct WallpaperPresetMenu: View {
  let store: WallpaperStore
  let project: WallpaperProject

  @State private var name = ""
  @State private var isNamingPreset = false
  @State private var isConfirmingDeletion = false
  @State private var pendingDeletion: WallpaperPreset?

  var body: some View {
    if let error = store.wallpaperPresetLoadError {
      Label(error, systemImage: "exclamationmark.triangle")
        .labelStyle(.iconOnly)
        .foregroundStyle(.secondary)
        .help(error)
    } else {
      let presets = store.presets(for: project)
      Menu {
        Button("Save Current Settings…") {
          name = ""
          isNamingPreset = true
        }
        Button("Import Preset…") { store.importWallpaperPreset(for: project) }
        if !presets.isEmpty {
          Section("Apply Preset") {
            ForEach(presets) { preset in
              Button(preset.name) { store.applyWallpaperPreset(preset.id, to: project) }
            }
          }
          Menu("Export Preset") {
            ForEach(presets) { preset in
              Button("\(preset.name)…") { store.exportWallpaperPreset(preset.id, from: project) }
            }
          }
          Menu("Delete Preset") {
            ForEach(presets) { preset in
              Button(preset.name) {
                pendingDeletion = preset
                isConfirmingDeletion = true
              }
            }
          }
        }
      } label: {
        Text("Presets")
      }
      .menuStyle(.borderlessButton)
      .fixedSize()
      .help("Save, restore, import, or export appearance, playback, and wallpaper options.")
      .alert("Save Wallpaper Preset", isPresented: $isNamingPreset) {
        TextField("Preset name", text: $name)
        Button("Save") { store.saveWallpaperPreset(named: name, for: project) }
          .disabled(WallpaperPreset.validatedName(name) == nil)
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Local file, folder, and texture selections stay with the wallpaper.")
      }
      .alert("Delete Preset?", isPresented: $isConfirmingDeletion, presenting: pendingDeletion) { preset in
        Button("Delete", role: .destructive) { store.deleteWallpaperPreset(preset.id, from: project) }
        Button("Cancel", role: .cancel) {}
      } message: { preset in
        Text(preset.name)
      }
    }
  }
}

enum WallpaperPropertyLayout {
  static func schemeColor(in properties: [WallpaperProperty]) -> WallpaperProperty? {
    properties.first(where: \.isWallpaperEngineSchemeColor)
  }

  static func wallpaperSettings(in properties: [WallpaperProperty]) -> [WallpaperProperty] {
    properties.filter { !$0.isWallpaperEngineSchemeColor }
  }
}

enum WallpaperPropertyBatching {
  static let batchSize = 32

  static func initiallyCollapsed(_ properties: [WallpaperProperty]) -> Set<String> {
    Set(properties.lazy.filter { $0.kind == .group && $0.rawConfiguration["open"] != .bool(true) }.map(\.id))
  }

  static func groupExpansion(
    _ id: String, collapsed: Binding<Set<String>?>, defaults: Set<String>
  ) -> Binding<Bool> {
    Binding(
      get: { !(collapsed.wrappedValue ?? defaults).contains(id) },
      set: { expanded in
        var groups = collapsed.wrappedValue ?? defaults
        if expanded { groups.remove(id) } else { groups.insert(id) }
        collapsed.wrappedValue = groups
      }
    )
  }

  struct Section: Identifiable {
    let first: WallpaperProperty
    var children: [WallpaperProperty] = []
    var id: String { first.id }
  }

  struct Page {
    var sections: [Section] = []
    var total = 0
  }

  static func page(
    _ properties: [WallpaperProperty], values: [String: JSONValue], collapsed: Set<String>,
    limit: Int = batchSize
  ) -> Page {
    var page = Page()
    var inGroup = false
    var skipChildren = false
    for property in properties {
      if property.kind == .groupEnd {
        inGroup = false
        skipChildren = false
        continue
      }
      let isHeader = property.kind == .group
      if !isHeader && skipChildren { continue }
      let visible = WallpaperPropertyDisplayCondition.isVisible(property.displayCondition, values: values)
      if isHeader {
        inGroup = true
        skipChildren = !visible || collapsed.contains(property.id)
      }
      guard visible else { continue }
      page.total += 1
      guard page.total <= limit else { continue }
      if inGroup && !isHeader {
        page.sections[page.sections.count - 1].children.append(property)
      } else {
        page.sections.append(Section(first: property))
      }
    }
    return page
  }

  static func visibleCount(total: Int, requested: Int = batchSize) -> Int {
    min(max(0, requested), max(0, total))
  }

  static func expandedVisibleCount(total: Int, currentlyVisible: Int) -> Int {
    visibleCount(total: total, requested: currentlyVisible + batchSize)
  }
}

private struct WallpaperPropertyEditorList: View {
  @Bindable var store: WallpaperStore
  let project: WallpaperProject
  @State private var requestedPropertyCount = WallpaperPropertyBatching.batchSize
  @State private var collapsedGroupIDs: Set<String>?

  private var collapsedGroups: Set<String> {
    collapsedGroupIDs ?? WallpaperPropertyBatching.initiallyCollapsed(properties)
  }

  private var properties: [WallpaperProperty] {
    WallpaperPropertyLayout.wallpaperSettings(in: project.properties)
  }

  private var currentValues: [String: JSONValue] {
    Dictionary(
      uniqueKeysWithValues: project.properties.compactMap { property in
        (store.propertyValue(for: property, in: project) ?? property.value).map {
          (property.id, $0)
        }
      })
  }

  var body: some View {
    let collapsed = collapsedGroups
    let page = WallpaperPropertyBatching.page(
      properties, values: currentValues, collapsed: collapsed, limit: requestedPropertyCount
    )
    let visiblePropertyCount = WallpaperPropertyBatching.visibleCount(
      total: page.total, requested: requestedPropertyCount
    )
    let remainingPropertyCount = page.total - visiblePropertyCount
    // Keep the rows and their pagination control in one stable lazy-stack child.
    VStack(alignment: .leading, spacing: 13) {
      ForEach(page.sections) { section in
        let property = section.first
        if property.kind == .group {
          // Clip each reveal at its own animated edge, even when more rows follow it.
          VStack(alignment: .leading, spacing: 13) {
            DisclosureRowButton(
              isExpanded: WallpaperPropertyBatching.groupExpansion(
                property.id, collapsed: $collapsedGroupIDs, defaults: collapsed
              ),
              trailingChevron: true
            ) {
              WallpaperText(property.inspectorDisplayTitle, kind: .properties).font(.headline)
              Spacer(minLength: 0)
            }
            ForEach(section.children) { child in
              row(child)
            }
          }
          .clipped()
        } else {
          row(property)
        }
      }

      if remainingPropertyCount > 0 {
        HStack {
          Text("Showing \(visiblePropertyCount) of \(page.total)")
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer(minLength: 8)
          Button("Show \(min(WallpaperPropertyBatching.batchSize, remainingPropertyCount)) More", systemImage: "chevron.down") {
            requestedPropertyCount = WallpaperPropertyBatching.expandedVisibleCount(
              total: page.total,
              currentlyVisible: visiblePropertyCount
            )
          }
          .keiraGlassButtonStyle()
          .buttonBorderShape(.capsule)
          .controlSize(.small)
        }
      }
    }
  }

  @ViewBuilder
  private func row(_ property: WallpaperProperty) -> some View {
    if property.kind.isLayout {
      WallpaperPropertyLayoutRow(property: property, directory: project.directoryURL)
    } else {
      PropertyEditorRow(
        property: property,
        value: propertyBinding(property),
        reset: { store.resetProperty(property, in: project) }
      )
    }
  }

  private func propertyBinding(_ property: WallpaperProperty) -> Binding<JSONValue> {
    Binding(
      get: { store.propertyValue(for: property, in: project) ?? .null },
      set: { store.setPropertyValue($0, for: property, in: project) }
    )
  }
}

private struct WallpaperPropertyLayoutRow: View {
  let property: WallpaperProperty
  let directory: URL
  @State private var image: CGImage?
  @State private var pendingLink: URL?
  @Environment(\.openURL) private var openURL

  private static let imageLoader = WallpaperDescriptionImageLoader(
    maximumDownloadBytes: 1_000_000,
    maximumPixelSize: 1_000
  )

  var body: some View {
    content
      .environment(\.openURL, OpenURLAction { url in
        guard let url = Self.allowedLink(url.absoluteString) else { return .discarded }
        pendingLink = url
        return .handled
      })
      .confirmationDialog(
        "Open wallpaper link?",
        isPresented: Binding(
          get: { pendingLink != nil },
          set: { if !$0 { pendingLink = nil } }
        ),
        presenting: pendingLink
      ) { url in
        Button("Open Link") { openURL(url) }
      } message: { url in
        Text(url.absoluteString)
      }
  }

  @ViewBuilder private var content: some View {
    switch property.kind {
    case .title:
      Text(markdown).font(.headline)
    case .description:
      if let tint {
        Text(markdown)
          .padding(8)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
      } else {
        Text(markdown)
      }
    case .divider:
      if property.rawConfiguration["style"]?.stringValue == "fade" {
        LinearGradient(colors: [.clear, .secondary.opacity(0.45), .clear],
                       startPoint: .leading, endPoint: .trailing)
          .frame(height: 1)
      } else {
        Divider()
      }
    case .image:
      Group {
        if let image {
          let picture = Image(decorative: image, scale: 1)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: property.rawConfiguration["alignment"]?.stringValue == "fit"
                   ? .infinity : CGFloat(image.width))
          if let url = Self.allowedLink(property.rawConfiguration["url"]?.stringValue) {
            Button { pendingLink = url } label: { picture }
              .buttonStyle(.plain)
              .accessibilityLabel("Open wallpaper link")
          } else {
            picture
          }
        }
      }
      .frame(maxWidth: .infinity)
      .task(id: imageURL) {
        image = nil
        if let imageURL {
          image = await Self.imageLoader.image(for: .local(imageURL))
        }
      }
    default:
      EmptyView()
    }
  }

  private var markdown: AttributedString {
    let raw = property.rawConfiguration["text"]?.stringValue ?? property.title
    let source = WallpaperPropertyTextParser.plainText(from: String(raw.prefix(8_192)))
    return (try? AttributedString(
      markdown: source,
      options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    )) ?? AttributedString(source)
  }

  private var tint: Color? {
    switch property.rawConfiguration["alerttype"]?.stringValue {
    case "info": .blue
    case "success": .green
    case "warning": .orange
    case "danger": .red
    default: nil
    }
  }

  private var imageURL: URL? {
    guard let path = property.rawConfiguration["image"]?.stringValue, path.utf8.count <= 1_024,
          !path.contains(":"), !path.contains("\0") else { return nil }
    let parts = path.replacingOccurrences(of: "\\", with: "/")
      .split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count > 1, parts.first == "assets",
          parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
    var url = directory.standardizedFileURL.resolvingSymlinksInPath()
    for part in parts {
      url.appendPathComponent(String(part))
      guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else {
        return nil
      }
    }
    guard ["png", "apng", "jpg", "jpeg", "gif", "webp", "avif"].contains(url.pathExtension.lowercased())
    else { return nil }
    return url
  }

  private static func allowedLink(_ source: String?) -> URL? {
    guard let source, source.utf8.count <= 2_048,
          let parts = URLComponents(string: source), let scheme = parts.scheme?.lowercased(),
          parts.user == nil, parts.password == nil else { return nil }
    if scheme == "mailto", !parts.path.isEmpty { return parts.url }
    guard ["https", "http"].contains(scheme), parts.host?.isEmpty == false else { return nil }
    return parts.url
  }
}

struct PropertyEditorRow: View {
  let property: WallpaperProperty
  @Binding var value: JSONValue
  let reset: () -> Void

  var body: some View {
    WallpaperPropertyEditor(property: property, value: $value, reset: reset)
      .controlSize(.small)
      .frame(maxWidth: .infinity)
  }
}

struct MetadataPill: View {
  let text: String
  let systemImage: String

  var body: some View {
    Label(text, systemImage: systemImage)
      .font(.caption.weight(.medium))
      .lineLimit(1)
      .truncationMode(.tail)
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .background(.quaternary, in: Capsule())
  }
}

struct WorkshopIDRow: View {
  let id: String

  var body: some View {
    Button { copyMenuText(id) } label: {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text("Workshop ID").foregroundStyle(.secondary)
        Spacer(minLength: 0)
        Text(verbatim: id).multilineTextAlignment(.trailing)
        Text("Copy").foregroundStyle(.tint).fixedSize()
      }
      .frame(minHeight: 20)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Copy Workshop ID")
    .accessibilityLabel("Copy Workshop ID")
    .accessibilityValue(id)
  }
}

struct InspectorMetadataRow: View {
  let label: String
  let value: String

  init(_ label: String, value: String) {
    self.label = label
    self.value = value
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(label)
        .foregroundStyle(.secondary)
        .lineLimit(3)
        .frame(maxWidth: .infinity, alignment: .leading)
      Text(value)
        .multilineTextAlignment(.trailing)
        .lineLimit(3)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
    .accessibilityValue(value)
  }
}

struct InspectorSection<Content: View>: View {
  let title: String
  let systemImage: String
  @ViewBuilder let content: Content

  init(
    _ title: String,
    systemImage: String,
    @ViewBuilder content: () -> Content
  ) {
    self.title = title
    self.systemImage = systemImage
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 11) {
      Divider()
      Label(title, systemImage: systemImage)
        .font(.headline)
        .foregroundStyle(.primary)
      content
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct WallpaperPresentationEditor: View {
  @Binding var presentation: WallpaperPresentation
  let projectKind: WallpaperKind
  var defaultScaling: WallpaperScaling = .fill
  var defaultMuted = true
  var project: WallpaperProject? = nil
  @State private var showsFilterGallery = false
  @State private var showsColorOptions = false

  var body: some View {
    VStack(spacing: 11) {
      if supportsMediaControls {
        HStack {
          presentationLabel("Audio", systemImage: "speaker.wave.2")
          Spacer()
          Picker("Audio", selection: $presentation.muteOverride) {
            Text(defaultMuted ? "Default (Muted)" : "Default (Sound On)").tag(nil as Bool?)
            Text("Sound On").tag(false as Bool?)
            Text("Muted").tag(true as Bool?)
          }
          .labelsHidden()
          .fixedSize()
        }
        presentationSlider(
          "Volume",
          systemImage: "speaker.wave.2",
          value: $presentation.audioVolume,
          defaultValue: WallpaperPresentation.default.audioVolume,
          range: 0...1,
          formattedValue: presentation.audioVolume.formatted(.percent.precision(.fractionLength(0)))
        )
        presentationSlider(
          "Playback Rate",
          systemImage: "play.fill",
          value: $presentation.playbackRate,
          defaultValue: WallpaperPresentation.default.playbackRate,
          range: 0.25...2,
          minimumDragInterval: 1.0 / 30,
          formattedValue: presentation.playbackRate.formatted(
            .number.precision(.fractionLength(2))) + "×"
        )
      }

      HStack {
        presentationLabel("Scaling", systemImage: "aspectratio")
        Spacer()
        Picker("Scaling", selection: Binding<WallpaperScaling?>(
          get: { presentation.inheritsScaling == true ? nil : presentation.scaling },
          set: { selection in
            var value = presentation
            value.inheritsScaling = selection == nil ? true : nil
            value.scaling = selection ?? defaultScaling
            presentation = value
          }
        )) {
          Text("Default (\(defaultScaling.title))").tag(nil as WallpaperScaling?)
          ForEach(WallpaperScaling.allCases) { scaling in
            Text(scaling.title).tag(Optional(scaling))
          }
        }
        .labelsHidden()
        .fixedSize()
      }

      if presentation.scaling == .free {
        presentationSlider(
          "Horizontal",
          systemImage: "arrow.left.and.right",
          value: $presentation.horizontalPosition,
          defaultValue: WallpaperPresentation.default.horizontalPosition,
          range: -1...1,
          formattedValue: signedPercent(presentation.horizontalPosition)
        )
        presentationSlider(
          "Vertical",
          systemImage: "arrow.up.and.down",
          value: $presentation.verticalPosition,
          defaultValue: WallpaperPresentation.default.verticalPosition,
          range: -1...1,
          formattedValue: signedPercent(presentation.verticalPosition)
        )
        presentationSlider(
          "Zoom",
          systemImage: "arrow.up.left.and.arrow.down.right",
          value: $presentation.zoom,
          defaultValue: WallpaperPresentation.default.zoom,
          range: 0.1...4,
          formattedValue: presentation.zoom.formatted(.percent.precision(.fractionLength(0)))
        )

      }

      HStack {
        presentationLabel("Flip Horizontally", systemImage: "arrow.left.and.right")
        Spacer()
        Toggle("Flip Horizontally", isOn: $presentation.isFlippedHorizontally)
          .labelsHidden()
          .toggleStyle(.switch)

      }

      DisclosureGroup(isExpanded: $showsColorOptions) {
        VStack(spacing: 11) {
          Button {
            showsFilterGallery = true
          } label: {
            HStack {
              presentationLabel("Image Filter", systemImage: "camera.filters")
              Spacer(minLength: 4)
              Label(presentation.imageFilter.title, systemImage: "square.grid.2x2")
                .foregroundStyle(.tint)
                .imageScale(.small)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
            }
            .frame(minHeight: 22)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help("Browse image filters")
          .accessibilityLabel("Image Filter")
          .accessibilityValue(presentation.imageFilter.title)
          .popover(isPresented: $showsFilterGallery) {
            WallpaperFilterGallery(project: project, presentation: $presentation)
              .id(project?.id)
          }

          if presentation.imageFilter != .none {
            presentationSlider(
              "Filter Strength",
              systemImage: "slider.horizontal.3",
              value: $presentation.imageFilterStrength,
              defaultValue: WallpaperPresentation.default.imageFilterStrength,
              range: 0...1,
              minimumDragInterval: 1.0 / 30,
              formattedValue: presentation.imageFilterStrength.formatted(
                .percent.precision(.fractionLength(0)))
            )
          }

          ColorPicker(
            selection: tintColorBinding,
            supportsOpacity: false
          ) {
            presentationLabel("Tint", systemImage: "paintpalette")
          }

          presentationSlider(
            "Tint Strength",
            systemImage: "circle.lefthalf.filled",
            value: $presentation.tintStrength,
            defaultValue: WallpaperPresentation.default.tintStrength,
            range: 0...1,
            formattedValue: presentation.tintStrength.formatted(
              .percent.precision(.fractionLength(0)))
          )
          presentationSlider(
            "Brightness",
            systemImage: "sun.max",
            value: $presentation.brightness,
            defaultValue: WallpaperPresentation.default.brightness,
            range: -1...1,
            formattedValue: signedPercent(presentation.brightness)
          )
          presentationSlider(
            "Contrast",
            systemImage: "circle.lefthalf.filled",
            value: $presentation.contrast,
            defaultValue: WallpaperPresentation.default.contrast,
            range: 0...2,
            formattedValue: presentation.contrast.formatted(
              .percent.precision(.fractionLength(0)))
          )
          presentationSlider(
            "Saturation",
            systemImage: "drop.fill",
            value: $presentation.saturation,
            defaultValue: WallpaperPresentation.default.saturation,
            range: 0...2,
            formattedValue: presentation.saturation.formatted(
              .percent.precision(.fractionLength(0)))
          )
          presentationSlider(
            "Hue Shift",
            systemImage: "paintpalette.fill",
            value: $presentation.hueShift,
            defaultValue: WallpaperPresentation.default.hueShift,
            range: -180...180,
            formattedValue: presentation.hueShift.formatted(
              .number.precision(.fractionLength(0))) + "°"
          )
        }
        .padding(.top, 8)
      } label: {
        presentationLabel("Color Options", systemImage: "paintpalette")
      }
      .disclosureGroupStyle(FullRowDisclosureStyle(trailingChevron: true))
    }
    .controlSize(.small)
    .font(.callout)
  }

  private var supportsMediaControls: Bool {
    projectKind != .image
  }

  @ViewBuilder
  private func presentationLabel(_ title: String, systemImage: String) -> some View {
    Label(title, systemImage: systemImage)
      .labelStyle(InspectorControlLabelStyle())
  }

  private func presentationSlider(
    _ title: String,
    systemImage: String,
    value: Binding<Double>,
    defaultValue: Double,
    range: ClosedRange<Double>,
    minimumDragInterval: TimeInterval = 0,
    formattedValue: String
  ) -> some View {
    VStack(spacing: 5) {
      HStack(spacing: 8) {
        presentationLabel(title, systemImage: systemImage)
        Spacer(minLength: 8)
        Text(formattedValue)
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      ResettableSlider(
        value: value,
        in: range,
        minimumDragInterval: minimumDragInterval,
        onReset: { value.wrappedValue = defaultValue }
      )
      .accessibilityLabel(title)
      .accessibilityValue(formattedValue)
      .accessibilityAction(named: "Reset to Default") {
        value.wrappedValue = defaultValue
      }
      .help("Double-click to reset to default")
    }
  }

  private var tintColorBinding: Binding<Color> {
    Binding(
      get: { Color(nsColor: NSColor(keiraInspectorHex: presentation.tintHex) ?? .black) },
      set: { color in
        guard let converted = NSColor(color).usingColorSpace(.sRGB) else { return }
        presentation.tintHex = String(
          format: "#%02X%02X%02X",
          Int((converted.redComponent * 255).rounded()),
          Int((converted.greenComponent * 255).rounded()),
          Int((converted.blueComponent * 255).rounded())
        )
      }
    )
  }

  private func signedPercent(_ value: Double) -> String {
    value.formatted(
      .percent
        .sign(strategy: .always(includingZero: false))
        .precision(.fractionLength(0))
    )
  }
}

private struct InspectorControlLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 7) {
      configuration.icon
        .foregroundStyle(.secondary)
        .frame(width: 15)
      configuration.title
    }
  }
}

extension NSColor {
  fileprivate convenience init?(keiraInspectorHex value: String) {
    guard value.count == 7, value.first == "#",
      let rgb = UInt32(value.dropFirst(), radix: 16)
    else { return nil }
    self.init(
      srgbRed: CGFloat((rgb >> 16) & 0xff) / 255,
      green: CGFloat((rgb >> 8) & 0xff) / 255,
      blue: CGFloat(rgb & 0xff) / 255,
      alpha: 1
    )
  }
}

private struct RendererAvailabilityCallout: View {
  let project: WallpaperProject
  let canApply: Bool?
  let sceneRuntimeReady: Bool?
  let sceneRuntimeEnabled: Bool

  private var message: String? {
    guard let canApply else { return nil }
    guard canApply else {
      return switch project.kind {
      case .scene:
        "This Scene is missing a valid project manifest or Scene package."
      case .unknown:
        "Keira could not identify a safe renderer for this project."
      default:
        "This wallpaper's required content file is missing or unavailable."
      }
    }
    if project.kind == .scene, sceneRuntimeReady == false {
      return
        "Keira's built-in Scene renderer is damaged, or its shared Wallpaper Engine assets are missing. Check Settings → Scene Wallpapers."
    }
    if project.kind == .scene, !sceneRuntimeEnabled {
      return "Enable Scene wallpapers in Settings → Scene Wallpapers to apply this wallpaper."
    }
    return nil
  }

  var body: some View {
    if let message {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(.orange)
        Text(message)
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(11)
      .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
    }
  }
}

private struct WallpaperPropertyEditor: View {
  let property: WallpaperProperty
  @Binding var value: JSONValue
  let reset: () -> Void

  var body: some View {
    switch property.kind {
    case .bool:
      HStack {
        propertyTitleView
        Spacer()
        Toggle(property.inspectorDisplayTitle, isOn: boolBinding)
          .labelsHidden()
          .toggleStyle(.switch)
          // Reserve the small switch's final height on insertion. Its first
          // intrinsic measurement can otherwise shift the divider by 4 pt per row.
          .frame(height: 20)
      }
    case .slider:
      VStack(alignment: .leading, spacing: 5) {
        HStack {
          propertyTitleView
          Spacer()
          Text(formattedSliderValue)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        ResettableSlider(
          value: doubleBinding,
          in: sliderRange,
          step: min(property.sliderStep, sliderRange.upperBound - sliderRange.lowerBound),
          onReset: reset
        )
        .accessibilityLabel(property.inspectorDisplayTitle)
        .accessibilityValue(
          formattedSliderValue
        )
        .accessibilityAction(named: "Reset to Default", reset)
        .help("Double-click to reset to default")
      }
    case .combo:
      Picker(selection: comboIndexBinding) {
        ForEach(property.options.indices, id: \.self) { index in
          WallpaperText(property.options[index].label, kind: .properties).tag(index)
        }
      } label: {
        propertyTitleView
      }
    case .text:
      if property.value == nil || property.value == .null {
        propertyTitleView
          .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        LabeledContent {
          TextField(property.inspectorDisplayTitle, text: stringBinding)
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
        } label: {
          propertyTitleView
        }
      }
    case .color:
      WallpaperPropertyColorEditor(
        title: property.inspectorDisplayTitle,
        value: $value
      )
      .contextMenu { Button("Reset Color", action: reset) }
      .accessibilityAction(named: "Reset Color", reset)
    case .file, .directory, .texture:
      WallpaperFilePropertyEditor(property: property, value: $value)
    case .userShortcut:
      InspectorMetadataRow(property.inspectorDisplayTitle, value: "System shortcuts are disabled")
    case .group, .groupEnd, .title, .description, .divider, .image:
      propertyTitleView
    case .unknown:
      if property.value == nil || property.value == .null {
        propertyTitleView
          .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        InspectorMetadataRow(property.inspectorDisplayTitle, value: displayValue)
      }
    }
  }

  @ViewBuilder
  private var propertyTitleView: some View {
    WallpaperText(property.isWallpaperEngineSchemeColor ? "Scheme Color" : property.inspectorDisplayTitle, kind: .properties)
  }

  private var boolBinding: Binding<Bool> {
    Binding(
      get: {
        switch value {
        case .bool(let value): value
        case .number(let value): value != 0
        default: false
        }
      },
      set: { value = .bool($0) }
    )
  }

  private var doubleBinding: Binding<Double> {
    Binding(
      get: { value.doubleValue ?? property.minimum ?? 0 },
      set: { value = .number($0) }
    )
  }

  private var sliderRange: ClosedRange<Double> {
    let lower = property.minimum ?? 0
    let upper = property.maximum ?? 1
    return lower < upper ? lower...upper : lower...(lower + 1)
  }

  private var formattedSliderValue: String {
    doubleBinding.wrappedValue.formatted(
      .number.precision(.fractionLength(property.sliderPrecision))
    )
  }

  private var stringBinding: Binding<String> {
    Binding(
      get: { value.stringValue ?? "" },
      set: { value = .string($0) }
    )
  }

  private var comboIndexBinding: Binding<Int> {
    Binding(
      get: { property.options.firstIndex(where: { $0.value == value }) ?? 0 },
      set: { index in
        guard property.options.indices.contains(index) else { return }
        value = property.options[index].value
      }
    )
  }

  private var displayValue: String {
    switch value {
    case .string(let value): value
    case .number(let value): value.formatted()
    case .bool(let value): value ? "On" : "Off"
    case .object: "Object"
    case .array: "List"
    case .null: "—"
    }
  }
}

enum WallpaperRGB {
  static func decode(_ value: JSONValue) -> Color {
    let rgb = (value.stringValue ?? "").split(whereSeparator: \.isWhitespace)
      .prefix(3).compactMap { Double($0) }.filter(\.isFinite).map { min(1, max(0, $0)) }
    guard rgb.count == 3 else { return .white }
    return Color(.sRGB, red: rgb[0], green: rgb[1], blue: rgb[2])
  }

  static func encode(_ color: Color) -> JSONValue? {
    guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
    let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
    guard channels.allSatisfy(\.isFinite) else { return nil }
    return .string(channels.map { String(format: "%.4f", Double(min(1, max(0, $0)))) }
      .joined(separator: " "))
  }
}

private struct WallpaperPropertyColorEditor: View {
  let title: String
  @Binding var value: JSONValue

  var body: some View {
    HStack {
      WallpaperText(title, kind: .properties)
      Spacer(minLength: 8)
      ColorPicker(title, selection: Binding(
        get: { WallpaperRGB.decode(value) },
        set: { if let encoded = WallpaperRGB.encode($0) { value = encoded } }
      ), supportsOpacity: false)
      .labelsHidden()
    }
  }
}

private struct WallpaperFilePropertyEditor: View {
  let property: WallpaperProperty
  @Binding var value: JSONValue
  @State private var isChoosingFile = false

  var body: some View {
    LabeledContent {
      HStack(spacing: 6) {
        if hasSelectedFile {
          Button("Clear") { value = .string("") }
            .buttonStyle(.link)
        }
        Button(hasSelectedFile ? selectedFileTitle : "Choose…") {
          isChoosingFile = true
        }
        .lineLimit(1)
      }
    } label: {
      WallpaperText(property.inspectorDisplayTitle, kind: .properties)
    }
    .fileImporter(
      isPresented: $isChoosingFile,
      allowedContentTypes: selectableContentTypes,
      allowsMultipleSelection: false
    ) { result in
      guard case .success(let URLs) = result, let URL = URLs.first else { return }
      value = .string(URL.standardizedFileURL.path)
    }
  }

  private var hasSelectedFile: Bool {
    !(value.stringValue ?? "").isEmpty
  }

  private var selectedFileTitle: String {
    guard let path = value.stringValue, !path.isEmpty else { return "Choose…" }
    return URL(fileURLWithPath: path).lastPathComponent
  }

  private var selectableContentTypes: [UTType] {
    if property.kind == .directory { return [.folder] }
    if property.kind == .texture { return [.image] }
    switch property.rawConfiguration["filetype"]?.stringValue?.lowercased() {
    case "image": return [.image]
    case "video": return [.movie]
    default: return [.image, .movie]
    }
  }
}

extension WallpaperProperty {
  fileprivate var inspectorDisplayTitle: String {
    guard title.contains("_"), !title.contains(" ") else { return title }

    let implementationPrefixes: Set<String> = ["ui", "browse", "properties", "property"]
    let words =
      title
      .split(separator: "_")
      .map(String.init)
      .drop(while: { implementationPrefixes.contains($0.lowercased()) })

    guard !words.isEmpty else { return title }
    return
      words
      .map { $0.prefix(1).uppercased() + String($0.dropFirst()) }
      .joined(separator: " ")
  }
}

extension WallpaperStore {
  func installedProject(for item: SteamWorkshopItem) -> WallpaperProject? {
    guard let project = project(withID: item.id), project.workshopID == item.id,
          item.consumerAppID == nil || item.consumerAppID == SteamWorkshopAPIClient.wallpaperEngineAppID
    else { return nil }
    return project
  }
}

struct WorkshopCreatorByline: View {
  let publishedFileID: String
  let creatorID: String?
  var library: WallpaperStore? = nil
  @Environment(SteamWorkshopDiscoveryStore.self) private var discovery: SteamWorkshopDiscoveryStore?
  @State private var resolved = false
  @State private var hoveringCreator = false

  private struct Lookup: Hashable {
    let fileID: String
    let creatorID: String?
    let revision: Int
  }

  var body: some View {
    let credentials = SteamWorkshopCredentials.shared
    let lookup = Lookup(fileID: publishedFileID, creatorID: creatorID == "" ? nil : creatorID,
                        revision: credentials.keyRevision)
    let artist = credentials.hasAPIKey ? discovery?.creators.creator(for: publishedFileID, creatorID: lookup.creatorID) : nil
    Group {
      if let artist {
        Button {
          discovery?.creatorRequest = artist
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "person.crop.circle")
            Text(verbatim: artist.name).lineLimit(1)
            Image(systemName: "chevron.right").font(.caption2)
          }
          .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.link)
        .help("Browse wallpapers by \(artist.name)")
        .onHover { hoveringCreator = $0 }
        .task(id: hoveringCreator) {
          // Start immediately on hover. Otherwise skip transient selections
          // when moving through wallpapers with the keyboard.
          if !hoveringCreator {
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
          }
          guard credentials.keyRevision == lookup.revision, let key = credentials.apiKey else { return }
          await discovery?.prefetchCreator(id: artist.id, apiKey: key)
        }
        .id(artist.id)
      } else if !credentials.hasAPIKey, let creatorID, let url = WorkshopLinks.creatorURL(creatorID) {
        Link(destination: url) {
          Text("View Creator on Steam")
            .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
            .contentShape(Rectangle())
        }
      } else if resolved || !credentials.hasAPIKey {
        Text("Steam Workshop").foregroundStyle(.secondary)
      } else {
        Capsule().fill(.quaternary).frame(width: 84, height: 9)
          .accessibilityHidden(true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .frame(height: 18)
    .task(id: lookup) {
      resolved = false
      defer { if !Task.isCancelled { resolved = true } }
      guard let directory = discovery?.creators, let key = credentials.apiKey else { return }
      if let creatorID = lookup.creatorID {
        await directory.loadNames([creatorID], apiKey: key)
      } else {
        await directory.resolveLibraryFile(publishedFileID, neighbors: nearbyFiles, apiKey: key)
      }
    }
  }

  private var nearbyFiles: [String] {
    guard let library, let index = library.selectedVisibleProjectIndex else { return [] }
    let projects = library.visibleProjects
    guard projects.indices.contains(index), projects[index].workshopID == publishedFileID else { return [] }
    return projects[max(0, index - 4)..<min(projects.count, index + 5)]
      .compactMap(\.workshopID).filter { $0 != publishedFileID }
  }
}
