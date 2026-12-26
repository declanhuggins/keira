import SwiftUI

struct SidebarFiltersHeader: View {
  let activeCount: Int
  let clearHelp: String
  let clearAccessibilityLabel: String
  var canClear = true
  let onClear: () -> Void

  private var showsClear: Bool { canClear && activeCount > 0 }

  var body: some View {
    HStack(spacing: 7) {
      Label("Filters", systemImage: "line.3.horizontal.decrease")
        .font(.headline)

      // Reserve the same height before the first selection and after Clear All.
      Text("\(activeCount)")
        .font(.caption2.monospacedDigit().weight(.semibold))
        .lineLimit(1)
        .padding(.horizontal, 4)
        .frame(minWidth: 18, minHeight: 18)
        .background(Color.primary.opacity(0.10), in: Capsule())
        .foregroundStyle(.primary)
        .opacity(activeCount > 0 ? 1 : 0)
        .accessibilityHidden(activeCount == 0)

      Spacer(minLength: 0)

      Button("Clear All", action: onClear)
        .buttonStyle(.link)
        .font(.callout)
        .fixedSize()
        .help(clearHelp)
        .accessibilityLabel(clearAccessibilityLabel)
        .disabled(!showsClear)
        .opacity(showsClear ? 1 : 0)
        .accessibilityHidden(!showsClear)
    }
  }
}

/// Category-level selection cannot use the checkbox's mixed state because a
/// mixed category and an excluded category are different things. A compact
/// native menu makes all four summaries explicit and offers predictable bulk
/// actions for the category's children.
struct SidebarFilterCategoryRow: View {
  let title: String
  let state: SidebarFilterAggregateState
  let onChange: (SidebarFilterSelectionState) -> Void

  var body: some View {
    Menu {
      categoryAction("Any", systemImage: "circle", state: .any)
      categoryAction("Include All", systemImage: "checkmark.circle", state: .included)
      categoryAction("Exclude All", systemImage: "minus.circle", state: .excluded)
    } label: {
      HStack(spacing: 4) {
        Text(title).font(.callout.weight(.medium))
        Spacer(minLength: 0)
        Image(systemName: state.systemImage)
          .symbolRenderingMode(.hierarchical)
          .frame(width: 15)
        Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
      }
      .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(.plain)
    .controlSize(.small)
    .help("\(title): \(state.title). Choose how to filter this category.")
    .accessibilityLabel("\(title) Resolution Category")
    .accessibilityValue(state.title)
  }

  @ViewBuilder
  private func categoryAction(
    _ title: String,
    systemImage: String,
    state actionState: SidebarFilterSelectionState
  ) -> some View {
    Button {
      onChange(actionState)
    } label: {
      if selectedMenuState == actionState {
        Label(title, systemImage: "checkmark")
      } else {
        Label(title, systemImage: systemImage)
      }
    }
  }

  private var selectedMenuState: SidebarFilterSelectionState? {
    switch state {
    case .any: .any
    case .included: .included
    case .excluded: .excluded
    case .mixed: nil
    }
  }
}

private enum LibraryBooleanFilter {
  case favorites
  case customizable
  case audioResponsive
}

/// Persistent, scrollable filters hosted directly in the library sidebar.
/// Facets remain visible while browsing instead of living in a transient
/// toolbar popover.
struct LibrarySidebarFiltersView: View {
  @Bindable var store: WallpaperStore
  @Bindable var expansionState: SidebarFilterExpansionState

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      SidebarFiltersHeader(
        activeCount: store.activeLibraryFacetCount,
        clearHelp: "Clear all filters; keep the current sort order",
        clearAccessibilityLabel: "Clear Library Filters"
      ) {
        store.clearLibraryFacets()
      }

      ForEach(SidebarFilterSchema.groups(for: .library)) { group in
        SidebarFilterGroup(
          title: group.title,
          systemImage: group.systemImage,
          activeCount: activeCount(in: group),
          isExpanded: expansionBinding(for: group.id)
        ) {
          filterContent(for: group)
        }
      }
    }
  }

  @ViewBuilder
  private func filterContent(for group: SidebarFilterGroupDefinition) -> some View {
    switch group.id {
    case .showOnly:
      booleanFilterRow("Favorites", filter: .favorites)
        .help("Show wallpapers you marked as favorites")
      booleanFilterRow("Customizable", filter: .customizable)
        .help("Show wallpapers with user-editable properties")
      booleanFilterRow("Audio responsive", filter: .audioResponsive)
        .help("Show manifests that declare Wallpaper Engine audio processing support")
      ForEach(additionalShowOnlyTags(in: group), id: \.self) { tag in
        tagFilterRow(tag, selected: \.selectedFeatureTags, excluded: \.excludedFeatureTags)
          .help("Show wallpapers tagged \(tag)")
      }

    case .wallpaperType:
      ForEach(WallpaperKind.libraryCases, id: \.self) { kind in
        valueFilterRow(
          kind.title,
          value: kind,
          selected: \.selectedKinds,
          excluded: \.excludedKinds
        )
      }

    case .ageRating:
      ForEach(contentRatings) { rating in
        valueFilterRow(
          rating.filterTitle,
          value: rating,
          selected: \.selectedContentRatings,
          excluded: \.excludedContentRatings
        )
        .help(ratingHelp(rating))
      }

    case .genre:
      ForEach(group.workshopTags, id: \.self) { genre in
        tagFilterRow(genre, selected: \.selectedTags, excluded: \.excludedTags)
      }

    case .resolution:
      ForEach(SidebarFilterSchema.resolutionCategories) { category in
        let options = category.options(for: .library)
        if !options.isEmpty {
          SidebarFilterCategoryRow(
            title: category.title,
            state: resolutionCategoryState(category)
          ) { state in
            setResolutionCategory(category, to: state)
          }

          ForEach(options) { option in
            resolutionFilterRow(option)
              .padding(.leading, 15)
          }
        }
      }

    case .source:
      ForEach(LibraryProjectSource.allCases) { source in
        valueFilterRow(
          source.title,
          value: source,
          selected: \.selectedSources,
          excluded: \.excludedSources
        )
        .help(sourceHelp(source))
      }

    case .dateAdded:
      Picker("Added to this Mac", selection: $store.libraryQuery.dateAddedRange) {
        Text("Any time").tag(nil as LibraryDateAddedRange?)
        ForEach(LibraryDateAddedRange.allCases) { range in
          Text(range.title).tag(Optional(range))
        }
      }
      .labelsHidden()
      .help(
        "Uses the local wallpaper folder creation date. Use Date Subscribed to match Steam's account subscription order."
      )
    }
  }

  private func expansionBinding(for group: SidebarFilterGroupID) -> Binding<Bool> {
    Binding(
      get: { expansionState.isExpanded(group) },
      set: { expansionState.setExpanded($0, for: group) }
    )
  }

  private func activeCount(in group: SidebarFilterGroupDefinition) -> Int {
    switch group.id {
    case .showOnly:
      return (booleanFilterState(.favorites) == .any ? 0 : 1)
        + (booleanFilterState(.customizable) == .any ? 0 : 1)
        + (booleanFilterState(.audioResponsive) == .any ? 0 : 1)
        + activeSelectedFeatureTagCount(in: additionalShowOnlyTags(in: group))
    case .wallpaperType:
      return store.libraryQuery.selectedKinds.count + store.libraryQuery.excludedKinds.count
    case .ageRating:
      return store.libraryQuery.selectedContentRatings.count
        + store.libraryQuery.excludedContentRatings.count
    case .genre:
      return activeSelectedTagCount(in: group.workshopTags)
    case .resolution:
      return store.libraryQuery.selectedAspectGroups.count
        + store.libraryQuery.excludedAspectGroups.count
        + store.libraryQuery.selectedResolutionClasses.count
        + store.libraryQuery.excludedResolutionClasses.count
    case .source:
      return store.libraryQuery.selectedSources.count
        + store.libraryQuery.excludedSources.count
    case .dateAdded:
      return store.libraryQuery.dateAddedRange == nil ? 0 : 1
    }
  }

  private func additionalShowOnlyTags(
    in group: SidebarFilterGroupDefinition
  ) -> [String] {
    group.workshopTags.filter { tag in
      tag.caseInsensitiveCompare("Customizable") != .orderedSame
        && tag.caseInsensitiveCompare("Audio responsive") != .orderedSame
    }
  }

  private func activeSelectedTagCount(in tags: [String]) -> Int {
    let normalizedCandidates = Set(tags.map(normalizedTag))
    return store.libraryQuery.selectedTags
      .union(store.libraryQuery.excludedTags)
      .reduce(into: 0) { count, selectedTag in
        if normalizedCandidates.contains(normalizedTag(selectedTag)) {
          count += 1
        }
      }
  }

  private func activeSelectedFeatureTagCount(in tags: [String]) -> Int {
    let normalizedCandidates = Set(tags.map(normalizedTag))
    return store.libraryQuery.selectedFeatureTags
      .union(store.libraryQuery.excludedFeatureTags)
      .reduce(into: 0) { count, selectedTag in
        if normalizedCandidates.contains(normalizedTag(selectedTag)) {
          count += 1
        }
      }
  }

  private var contentRatings: [WallpaperContentRating] {
    let standard: Set<WallpaperContentRating> = [.everyone, .questionable, .mature]
    let ratings = Array(
      standard
        .union(store.availableContentRatings)
        .union(store.libraryQuery.selectedContentRatings)
    )
    .sorted { $0.sortOrder < $1.sortOrder }
    return ratings.filter {
      store.settings.showsMatureContent || !$0.isRestrictedMatureContent
    }
  }

  private func valueFilterRow<Value: Hashable>(
    _ title: String,
    value: Value,
    selected: WritableKeyPath<LibraryQuery, Set<Value>>,
    excluded: WritableKeyPath<LibraryQuery, Set<Value>>
  ) -> some View {
    let state = selectionState(value, selected: selected, excluded: excluded)
    return SidebarTriStateFilterRow(title: title, state: state) { newState in
      var query = store.libraryQuery
      query[keyPath: selected].remove(value)
      query[keyPath: excluded].remove(value)
      switch newState {
      case .any: break
      case .included: query[keyPath: selected].insert(value)
      case .excluded: query[keyPath: excluded].insert(value)
      }
      store.libraryQuery = query
    }
  }

  private func selectionState<Value: Hashable>(
    _ value: Value,
    selected: KeyPath<LibraryQuery, Set<Value>>,
    excluded: KeyPath<LibraryQuery, Set<Value>>
  ) -> SidebarFilterSelectionState {
    if store.libraryQuery[keyPath: selected].contains(value) { return .included }
    if store.libraryQuery[keyPath: excluded].contains(value) { return .excluded }
    return .any
  }

  private func tagFilterRow(
    _ tag: String,
    selected: WritableKeyPath<LibraryQuery, Set<String>>,
    excluded: WritableKeyPath<LibraryQuery, Set<String>>
  ) -> some View {
    let state = tagFilterState(tag, selected: selected, excluded: excluded)
    return SidebarTriStateFilterRow(title: tag, state: state) { newState in
      var query = store.libraryQuery
      query[keyPath: selected] = removing(tag, from: query[keyPath: selected])
      query[keyPath: excluded] = removing(tag, from: query[keyPath: excluded])
      switch newState {
      case .any: break
      case .included: query[keyPath: selected].insert(tag)
      case .excluded: query[keyPath: excluded].insert(tag)
      }
      store.libraryQuery = query
    }
  }

  private func tagFilterState(
    _ tag: String,
    selected: KeyPath<LibraryQuery, Set<String>>,
    excluded: KeyPath<LibraryQuery, Set<String>>
  ) -> SidebarFilterSelectionState {
    let normalized = normalizedTag(tag)
    if store.libraryQuery[keyPath: selected].contains(where: { normalizedTag($0) == normalized }) {
      return .included
    }
    if store.libraryQuery[keyPath: excluded].contains(where: { normalizedTag($0) == normalized }) {
      return .excluded
    }
    return .any
  }

  private func removing(_ tag: String, from tags: Set<String>) -> Set<String> {
    Set(tags.filter { normalizedTag($0) != normalizedTag(tag) })
  }

  private func booleanFilterRow(
    _ title: String,
    filter: LibraryBooleanFilter
  ) -> some View {
    let state = booleanFilterState(filter)
    return SidebarTriStateFilterRow(title: title, state: state) { newState in
      var query = store.libraryQuery
      switch filter {
      case .favorites:
        query.favoritesOnly = newState == .included
        query.excludeFavorites = newState == .excluded
      case .customizable:
        query.customizableOnly = newState == .included
        query.excludeCustomizable = newState == .excluded
      case .audioResponsive:
        query.audioResponsiveOnly = newState == .included
        query.excludeAudioResponsive = newState == .excluded
      }
      store.libraryQuery = query
    }
  }

  private func booleanFilterState(
    _ filter: LibraryBooleanFilter
  ) -> SidebarFilterSelectionState {
    switch filter {
    case .favorites:
      if store.libraryQuery.favoritesOnly { return .included }
      if store.libraryQuery.excludeFavorites { return .excluded }
    case .customizable:
      if store.libraryQuery.customizableOnly { return .included }
      if store.libraryQuery.excludeCustomizable { return .excluded }
    case .audioResponsive:
      if store.libraryQuery.audioResponsiveOnly { return .included }
      if store.libraryQuery.excludeAudioResponsive { return .excluded }
    }
    return .any
  }

  private func resolutionFilterRow(_ option: SidebarResolutionOption) -> some View {
    let value = option.libraryValue!
    let state = store.libraryQuery.resolutionFilterState(for: value)
    return SidebarTriStateFilterRow(title: option.title, state: state) { newState in
      var query = store.libraryQuery
      query.setResolutionFilterState(newState, for: value)
      store.libraryQuery = query
    }
    .help("Uses the wallpaper's authored image, video, or Scene resolution—not its preview")
  }

  private func resolutionCategoryState(
    _ category: SidebarResolutionCategory
  ) -> SidebarFilterAggregateState {
    SidebarFilterAggregateState(
      category.options(for: .library).compactMap(\.libraryValue).map {
        store.libraryQuery.resolutionFilterState(for: $0)
      }
    )
  }

  private func setResolutionCategory(
    _ category: SidebarResolutionCategory,
    to state: SidebarFilterSelectionState
  ) {
    var query = store.libraryQuery
    for value in category.options(for: .library).compactMap(\.libraryValue) {
      query.setResolutionFilterState(state, for: value)
    }
    store.libraryQuery = query
  }

  private func normalizedTag(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines).folding(
      options: [.caseInsensitive, .diacriticInsensitive],
      locale: Locale(identifier: "en_US_POSIX")
    )
  }

  private func ratingHelp(_ rating: WallpaperContentRating) -> String {
    switch rating {
    case .everyone: "Wallpaper Engine content rating: Everyone"
    case .questionable: "Wallpaper Engine content rating: Questionable"
    case .mature: "Wallpaper Engine content rating: Mature"
    case .other(let value): "Wallpaper Engine content rating: \(value)"
    }
  }

  private func sourceHelp(_ source: LibraryProjectSource) -> String {
    switch source {
    case .bundled: "Wallpapers included with Keira"
    case .macOS: "Images and videos installed with macOS"
    case .workshop: "Downloaded Steam Workshop wallpapers with numeric Workshop IDs"
    case .local: "Imported wallpapers and custom library folders"
    }
  }
}

struct SidebarFilterGroup<Content: View>: View {
  let title: String
  let systemImage: String
  let activeCount: Int
  @Binding var isExpanded: Bool
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      DisclosureRowButton(isExpanded: $isExpanded, trailingChevron: true) {
        Image(systemName: systemImage)
          .symbolRenderingMode(.hierarchical)
          .foregroundStyle(.secondary)
          .frame(width: 17)
        Text(title)
        Spacer(minLength: 4)
        if activeCount > 0 {
          Text("\(activeCount)")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }
      .font(.callout.weight(.medium))
      .accessibilityLabel(title)

      if isExpanded {
        VStack(alignment: .leading, spacing: 7) {
          content
        }
        .padding(.top, 7)
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}

extension LibrarySortField {
  var filterTitle: String {
    switch self {
    case .title: "Title"
    case .type: "Type"
    case .size: "Installed Size"
    case .contentRating: "Age Rating"
    case .dateAdded: "Date Added"
    case .dateSubscribed: "Date Subscribed"
    }
  }
}

extension LibraryDateAddedRange {
  var title: String {
    switch self {
    case .today: "Past 24 Hours"
    case .pastWeek: "Past Week"
    case .pastMonth: "Past Month"
    case .pastYear: "Past Year"
    }
  }
}

extension LibraryAspectGroup {
  var resolutionFilterTitle: String {
    switch self {
    case .widescreen: "All Widescreen"
    case .ultrawide: "All Ultra Widescreen"
    case .multiMonitor: "All Multi-Monitor"
    case .portrait: "All Portrait"
    case .square: "All Square"
    case .other: "Other Aspect Ratios"
    case .dynamic: "Dynamic / Unknown"
    }
  }
}

extension WallpaperContentRating {
  var filterTitle: String {
    title
  }

  fileprivate var sortOrder: String {
    switch self {
    case .everyone: "0"
    case .questionable: "1"
    case .mature: "2"
    case .other(let value): "3\(value)"
    }
  }
}


struct LibrarySortMenuItems: View {
  @Bindable var store: WallpaperStore

  var body: some View {
    Picker("Sort By", selection: sortFieldBinding) {
      ForEach(LibrarySortField.allCases) { field in
        Text(field.filterTitle).tag(field)
      }
    }
    .pickerStyle(.inline)
    Divider()
    Picker("Order", selection: $store.libraryQuery.sortDirection) {
      Text("Ascending").tag(LibrarySortDirection.ascending)
      Text("Descending").tag(LibrarySortDirection.descending)
    }
    .pickerStyle(.inline)
  }

  private var sortFieldBinding: Binding<LibrarySortField> {
    Binding(
      get: { store.libraryQuery.sortField },
      set: { field in
        let changed = store.libraryQuery.sortField != field
        var query = store.libraryQuery
        query.sortField = field
        if changed, field == .dateSubscribed {
          // Steam's Subscribed Items page and its local ledger list
          // the newest subscriptions first.
          query.sortDirection = .descending
        }
        store.libraryQuery = query
      }
    )
  }
}

struct WorkshopSortMenuItems: View {
  @Bindable var store: SteamWorkshopDiscoveryStore

  let recommendations: Bool

  var body: some View {
    let current = store.order(recommendations: recommendations)
    Picker(store.isBrowsingCollections ? "Sort Collections By" : "Sort Wallpapers By",
           selection: Binding(get: { store.order(recommendations: recommendations) },
                              set: { store.selectOrder($0) })) {
      if store.offersRecommendations(enabled: recommendations) {
        Text(store.recommendationsTitle).tag(SteamWorkshopDiscoveryStore.Order.recommended)
      }
      ForEach(store.availableSorts) { sort in
        Text(store.sortTitle(sort)).tag(SteamWorkshopDiscoveryStore.Order.ranking(sort))
      }
    }
    .pickerStyle(.inline)
    if current == .ranking(.trending) && store.usesTrendingPeriod {
      Divider()
      Picker(store.isBrowsingCollections ? "Popularity Period" : "Trending Period", selection: $store.trendingPeriod) {
        // Steam's all-time ranking is already available as Top Rated.
        ForEach(SteamWorkshopTrendingPeriod.allCases.filter { $0 != .allTime }) { period in
          Text(period.title).tag(period)
        }
      }
      .pickerStyle(.inline)
    }
  }
}
