import SwiftUI

enum WallpaperFilterScope {
    case discover
    case library
}

enum WallpaperFilterSheetDestination: String, Identifiable {
    case filters
    var id: String { rawValue }
}

struct WallpaperFiltersSheet: View {
    @Environment(\.dismiss) private var dismiss
    let scope: WallpaperFilterScope
    let allowsMatureContent: Bool
    let onApply: (WallpaperFacetFilters) -> Void
    @State private var draft: WallpaperFacetFilters

    init(
        scope: WallpaperFilterScope,
        filters: WallpaperFacetFilters,
        allowsMatureContent: Bool,
        onApply: @escaping (WallpaperFacetFilters) -> Void
    ) {
        self.scope = scope
        self.allowsMatureContent = allowsMatureContent
        self.onApply = onApply
        var initialFilters = filters
        if !allowsMatureContent {
            initialFilters.includedRatings.subtract([.questionable, .mature])
            initialFilters.excludedRatings.subtract([.questionable, .mature])
        }
        _draft = State(initialValue: initialFilters)
    }

    var body: some View {
        NavigationStack {
            Form {
                showOnlySection
                typeSection
                ratingSection
                tagSection("Genre", values: WallpaperFacetTaxonomy.genres,
                           included: \WallpaperFacetFilters.includedGenres,
                           excluded: \WallpaperFacetFilters.excludedGenres)
                tagSection("Features", values: WallpaperFacetTaxonomy.features,
                           included: \WallpaperFacetFilters.includedFeatures,
                           excluded: \WallpaperFacetFilters.excludedFeatures)
                tagSection("Resolution", values: WallpaperFacetTaxonomy.resolutions,
                           included: \WallpaperFacetFilters.includedResolutions,
                           excluded: \WallpaperFacetFilters.excludedResolutions)
                if scope == .library { sourceSection }
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Apply") {
                        onApply(draft)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("Clear All", systemImage: "line.3.horizontal.decrease.circle") {
                        draft = WallpaperFacetFilters()
                    }
                    .disabled(draft.activeCount == 0)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private var showOnlySection: some View {
        Section("Show Only") {
            if scope == .library {
                selectionPicker("Favorites", selection: $draft.favorites)
            }
            selectionPicker("Customizable", selection: $draft.customizable)
            selectionPicker("Audio responsive", selection: $draft.audioResponsive)
        }
    }

    private var typeSection: some View {
        Section("Wallpaper Type") {
            ForEach([WallpaperKind.scene, .video, .web, .image], id: \.self) { kind in
                selectionPicker(
                    kind.title,
                    selection: selection(
                        for: kind,
                        included: \WallpaperFacetFilters.includedKinds,
                        excluded: \WallpaperFacetFilters.excludedKinds
                    )
                )
            }
        }
    }

    private var ratingSection: some View {
        Section("Age Rating") {
            ForEach(visibleRatings, id: \.self) { rating in
                selectionPicker(
                    rating.rawValue.capitalized,
                    selection: selection(
                        for: rating,
                        included: \WallpaperFacetFilters.includedRatings,
                        excluded: \WallpaperFacetFilters.excludedRatings
                    )
                )
            }
        }
    }

    private var visibleRatings: [WallpaperContentRating] {
        allowsMatureContent ? WallpaperContentRating.allCases : [.everyone]
    }

    private var sourceSection: some View {
        Section("Source") {
            ForEach(WallpaperLibrarySource.allCases, id: \.self) { source in
                selectionPicker(
                    source.title,
                    selection: selection(
                        for: source,
                        included: \WallpaperFacetFilters.includedSources,
                        excluded: \WallpaperFacetFilters.excludedSources
                    )
                )
            }
        }
    }

    private func tagSection(
        _ title: String,
        values: [String],
        included: WritableKeyPath<WallpaperFacetFilters, Set<String>>,
        excluded: WritableKeyPath<WallpaperFacetFilters, Set<String>>
    ) -> some View {
        Section(title) {
            ForEach(values, id: \.self) { value in
                selectionPicker(
                    value,
                    selection: selection(for: value, included: included, excluded: excluded)
                )
            }
        }
    }

    private func selectionPicker(
        _ title: String,
        selection: Binding<WallpaperFacetSelection>
    ) -> some View {
        Picker(title, selection: selection) {
            ForEach(WallpaperFacetSelection.allCases, id: \.self) { state in
                Text(state.title).tag(state)
            }
        }
        .pickerStyle(.menu)
    }

    private func selection<Value: Hashable>(
        for value: Value,
        included: WritableKeyPath<WallpaperFacetFilters, Set<Value>>,
        excluded: WritableKeyPath<WallpaperFacetFilters, Set<Value>>
    ) -> Binding<WallpaperFacetSelection> {
        Binding {
            if draft[keyPath: included].contains(value) { return .included }
            if draft[keyPath: excluded].contains(value) { return .excluded }
            return .any
        } set: { state in
            draft[keyPath: included].remove(value)
            draft[keyPath: excluded].remove(value)
            switch state {
            case .any: break
            case .included: draft[keyPath: included].insert(value)
            case .excluded: draft[keyPath: excluded].insert(value)
            }
        }
    }
}
