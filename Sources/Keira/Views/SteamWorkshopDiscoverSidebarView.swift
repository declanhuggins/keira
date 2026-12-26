import SwiftUI

/// Discover refinements live in the same persistent sidebar surface as the
/// installed-library filters. Results therefore keep their scroll position and
/// selection while the query changes instead of opening transient menus over
/// the grid.
struct SteamWorkshopDiscoverSidebarView: View {
  @Bindable var store: SteamWorkshopDiscoveryStore
  @Bindable var expansionState: SidebarFilterExpansionState

  @State private var categoryExpanded = false
  private let categories = ["Wallpaper", "Preset", "Asset"]

  private var groups: [SidebarFilterGroupDefinition] {
    let groups = SidebarFilterSchema.groups(for: .discover)
    return store.isBrowsingCollections
      ? groups.filter { [.wallpaperType, .ageRating, .genre].contains($0.id) }
      : groups
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      filterHeader

      ForEach(groups) { group in
        SidebarFilterGroup(
          title: group.title,
          systemImage: group.systemImage,
          activeCount: activeCount(in: group),
          isExpanded: expansionBinding(for: group.id)
        ) {
          if group.id == .resolution {
            resolutionFilters
          } else {
            ForEach(workshopTags(in: group), id: \.self) { tag in
              tagFilterCheckbox(title: tag, tag: tag)
            }
          }
        }
      }
      if store.isBrowsingCollections {
        SidebarFilterGroup(
          title: "Category", systemImage: "tag",
          activeCount: categories.filter { store.filterState(for: $0) != .any }.count,
          isExpanded: $categoryExpanded
        ) {
          ForEach(categories, id: \.self) { tag in
            tagFilterCheckbox(title: tag, tag: tag)
          }
        }
      }
    }
  }

  private var filterHeader: some View {
    SidebarFiltersHeader(
      activeCount: store.activeFilterCount,
      clearHelp: "Clear Discover filters; keep the current sort order",
      clearAccessibilityLabel: "Clear Discover Filters",
      canClear: store.hasWallpaperFilters
    ) {
      store.clearFilters()
    }
  }

  @ViewBuilder
  private var resolutionFilters: some View {
    ForEach(SidebarFilterSchema.resolutionCategories) { category in
      let options = category.options(for: .discover)
      if !options.isEmpty {
        SidebarFilterCategoryRow(
          title: category.title,
          state: store.resolutionCategoryState(category)
        ) { state in
          store.setResolutionCategoryState(state, for: category)
        }

        ForEach(options) { option in
          tagFilterCheckbox(title: option.title, tag: option.workshopTag!)
            .padding(.leading, 15)
        }
      }
    }
  }

  private func tagFilterCheckbox(title: String, tag: String) -> some View {
    let state = store.filterState(for: tag)

    return SidebarTriStateFilterRow(title: title, state: state) { newState in
      store.setFilterState(newState, for: tag)
    }
    .disabled(!store.showsMatureContent && tag == "Everyone")
  }

  private func expansionBinding(for groupID: SidebarFilterGroupID) -> Binding<Bool> {
    Binding(
      get: { expansionState.isExpanded(groupID) },
      set: { expansionState.setExpanded($0, for: groupID) }
    )
  }

  private func activeCount(in group: SidebarFilterGroupDefinition) -> Int {
    workshopTags(in: group).reduce(into: 0) { count, tag in
      if store.filterState(for: tag) != .any {
        count += 1
      }
    }
  }

  private func workshopTags(
    in group: SidebarFilterGroupDefinition
  ) -> [String] {
    guard group.id == .ageRating, !store.showsMatureContent else {
      return group.workshopTags
    }
    return group.workshopTags.filter {
      $0.localizedCaseInsensitiveCompare("Everyone") == .orderedSame
    }
  }

}
