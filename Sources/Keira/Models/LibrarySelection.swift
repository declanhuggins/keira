import Foundation

enum LibraryDestination: String, Hashable, Sendable {
    case library
    case discover
}

/// Keyboard modifiers that participate in Finder-style library selection.
struct LibrarySelectionModifiers: OptionSet, Sendable {
    let rawValue: Int

    static let command = LibrarySelectionModifiers(rawValue: 1 << 0)
    static let shift = LibrarySelectionModifiers(rawValue: 1 << 1)
}

/// Pure selection logic shared by the grid and tests. The primary identifier
/// drives the inspector, while every selected identifier receives the grid's
/// selection treatment.
struct LibrarySelectionResult: Equatable, Sendable {
    var selectedIDs: Set<String>
    var primaryID: String?
    var anchorID: String?
}

enum LibrarySelectionCommand {
    case selectAll, deselectAll
}

enum LibrarySelectionReducer {
    static func bulkSelection(
        _ command: LibrarySelectionCommand,
        orderedIDs: [String],
        primaryID: String?
    ) -> LibrarySelectionResult {
        guard command == .selectAll else {
            return LibrarySelectionResult(selectedIDs: [], primaryID: nil, anchorID: nil)
        }
        let ids = Set(orderedIDs)
        let primary = primaryID.flatMap { ids.contains($0) ? $0 : nil } ?? orderedIDs.first
        return LibrarySelectionResult(selectedIDs: ids, primaryID: primary, anchorID: primary)
    }

    static func select(
        _ clickedID: String,
        orderedIDs: [String],
        current: LibrarySelectionResult,
        modifiers: LibrarySelectionModifiers
    ) -> LibrarySelectionResult {
        guard orderedIDs.contains(clickedID) else { return current }

        if modifiers.contains(.shift),
           let anchorID = current.anchorID ?? current.primaryID,
           let anchorIndex = orderedIDs.firstIndex(of: anchorID),
           let clickedIndex = orderedIDs.firstIndex(of: clickedID) {
            let lowerBound = min(anchorIndex, clickedIndex)
            let upperBound = max(anchorIndex, clickedIndex)
            let rangeIDs = Set(orderedIDs[lowerBound ... upperBound])
            let selectedIDs = modifiers.contains(.command)
                ? current.selectedIDs.union(rangeIDs)
                : rangeIDs
            return LibrarySelectionResult(
                selectedIDs: selectedIDs,
                primaryID: clickedID,
                anchorID: anchorID
            )
        }

        if modifiers.contains(.command) {
            var selectedIDs = current.selectedIDs
            if selectedIDs.contains(clickedID) {
                selectedIDs.remove(clickedID)
            } else {
                selectedIDs.insert(clickedID)
            }
            let primaryID = selectedIDs.contains(clickedID)
                ? clickedID
                : orderedIDs.first(where: selectedIDs.contains)
            return LibrarySelectionResult(
                selectedIDs: selectedIDs,
                primaryID: primaryID,
                anchorID: primaryID
            )
        }

        return LibrarySelectionResult(
            selectedIDs: [clickedID],
            primaryID: clickedID,
            anchorID: clickedID
        )
    }

    static func reconcile(
        _ current: LibrarySelectionResult,
        orderedIDs: [String],
        selectsFirstWhenEmpty: Bool
    ) -> LibrarySelectionResult {
        let availableIDs = Set(orderedIDs)
        var selectedIDs = current.selectedIDs.intersection(availableIDs)
        var primaryID = current.primaryID.flatMap { availableIDs.contains($0) ? $0 : nil }

        if primaryID == nil {
            primaryID = orderedIDs.first(where: selectedIDs.contains)
        }
        if selectedIDs.isEmpty, selectsFirstWhenEmpty, let firstID = orderedIDs.first {
            selectedIDs = [firstID]
            primaryID = firstID
        }

        let anchorID = current.anchorID.flatMap { availableIDs.contains($0) ? $0 : nil }
            ?? primaryID
        return LibrarySelectionResult(
            selectedIDs: selectedIDs,
            primaryID: primaryID,
            anchorID: anchorID
        )
    }
}
