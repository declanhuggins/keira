import CoreGraphics

enum WallpaperDescriptionExpansionMetrics {
    static let collapsedBlockLimit = 2
    static let collapsedLineLimit = 6

    static func isTruncated(
        blockCount: Int,
        collapsedTextHeights: [Int: CGFloat],
        fullTextHeights: [Int: CGFloat],
        tolerance: CGFloat = 0.5
    ) -> Bool {
        if blockCount > collapsedBlockLimit { return true }
        return fullTextHeights.contains { blockIndex, fullHeight in
            textIsTruncated(
                at: blockIndex,
                collapsedTextHeights: collapsedTextHeights,
                fullTextHeights: fullTextHeights,
                tolerance: tolerance
            )
        }
    }

    /// A later image or divider must not appear ahead of text hidden by the
    /// collapsed line limit. Until a preceding text block is measured, stop at
    /// that block rather than briefly revealing later content out of order.
    static func collapsedVisibleBlockCount(
        blockCount: Int,
        textBlockIndices: Set<Int>,
        collapsedTextHeights: [Int: CGFloat],
        fullTextHeights: [Int: CGFloat],
        tolerance: CGFloat = 0.5
    ) -> Int {
        let candidateCount = min(blockCount, collapsedBlockLimit)
        for index in 0 ..< candidateCount where textBlockIndices.contains(index) {
            guard collapsedTextHeights[index] != nil, fullTextHeights[index] != nil else {
                return index + 1
            }
            if textIsTruncated(
                at: index,
                collapsedTextHeights: collapsedTextHeights,
                fullTextHeights: fullTextHeights,
                tolerance: tolerance
            ) {
                return index + 1
            }
        }
        return candidateCount
    }

    private static func textIsTruncated(
        at blockIndex: Int,
        collapsedTextHeights: [Int: CGFloat],
        fullTextHeights: [Int: CGFloat],
        tolerance: CGFloat
    ) -> Bool {
        guard let collapsedHeight = collapsedTextHeights[blockIndex],
              let fullHeight = fullTextHeights[blockIndex],
              collapsedHeight > 0 else { return false }
        return fullHeight > collapsedHeight + tolerance
    }
}
