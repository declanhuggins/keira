import SwiftUI

/// A compact, intrinsic-width flow layout for metadata pills and tags.
/// Unlike a horizontal ScrollView it keeps every value visible inside a
/// narrow inspector without clipping the trailing items.
struct WrappingFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6
    var centersRows = false

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let availableWidth = proposal.width ?? subviews.reduce(0) {
            $0 + $1.sizeThatFits(.unspecified).width + horizontalSpacing
        }
        let rows = rows(for: subviews, availableWidth: max(0, availableWidth))
        return CGSize(
            width: proposal.width ?? rows.map(\.width).max() ?? 0,
            height: rows.reduce(0) { $0 + $1.height } + verticalSpacing * CGFloat(max(0, rows.count - 1))
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let rows = rows(for: subviews, availableWidth: bounds.width)
        var y = bounds.minY
        for row in rows {
            var x = centersRows
                ? bounds.minX + max(0, (bounds.width - row.width) / 2)
                : bounds.minX
            for item in row.items {
                item.subview.place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
    }

    private func rows(for subviews: Subviews, availableWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for subview in subviews {
            let idealSize = subview.sizeThatFits(.unspecified)
            let itemWidth = min(idealSize.width, availableWidth)
            let proposedSize = subview.sizeThatFits(
                ProposedViewSize(width: itemWidth, height: nil)
            )
            let size = CGSize(
                width: itemWidth,
                height: proposedSize.height
            )
            let proposedWidth = current.items.isEmpty
                ? size.width
                : current.width + horizontalSpacing + size.width
            if !current.items.isEmpty, proposedWidth > availableWidth {
                rows.append(current)
                current = Row()
            }
            if !current.items.isEmpty {
                current.width += horizontalSpacing
            }
            current.items.append(Item(subview: subview, size: size))
            current.width += size.width
            current.height = max(current.height, size.height)
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }

    private struct Item {
        let subview: LayoutSubview
        let size: CGSize
    }

    private struct Row {
        var items: [Item] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }
}
