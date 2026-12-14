import SwiftUI

/// Wrapping horizontal layout: places subviews left-to-right at their ideal size and starts a new
/// row whenever the next one doesn't fit, instead of compressing them like `HStack` does (which
/// squeezed tag capsules until their labels wrapped mid-word). A subview marked with
/// `.flowFillsRemainingWidth(minWidth:)` stretches to the end of its row, wrapping to a new row
/// first if less than `minWidth` is left.
///
/// Used by ``TagsEditorView`` to lay out tag capsules followed by the "Add tag…" field. Shared by
/// macOS and iOS. Subviews in a row are vertically centered on the row's tallest item.
///
/// - Important: `.flowFillsRemainingWidth(minWidth:)` must be the **outermost** modifier on the
///   subview it marks, because a `Layout` only reads layout values off its direct subviews — any
///   modifier wrapped around it hides the value.
struct FlowLayout: Layout {
    /// Gap between adjacent subviews in the same row.
    var horizontalSpacing: CGFloat = 6
    /// Gap between consecutive rows.
    var verticalSpacing: CGFloat = 6

    /// Reports the height of all wrapped rows; the width is the proposed width when finite,
    /// otherwise the widest row.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews: subviews, maxWidth: proposal.width ?? .infinity)
        let contentWidth = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + verticalSpacing * CGFloat(max(rows.count - 1, 0))
        let width = if let proposed = proposal.width, proposed.isFinite { proposed } else { contentWidth }
        return CGSize(width: width, height: height)
    }

    /// Places each subview at the position computed by `arrange(subviews:maxWidth:)`, vertically
    /// centered within its row.
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews: subviews, maxWidth: bounds.width)
        var y = bounds.minY
        for row in rows {
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: bounds.minX + item.x, y: y + (row.height - item.size.height) / 2),
                    proposal: ProposedViewSize(item.size)
                )
            }
            y += row.height + verticalSpacing
        }
    }

    /// A subview's computed placement within its row.
    private struct Item {
        /// Index into the layout's `Subviews` collection.
        let index: Int
        /// Horizontal offset from the row's leading edge.
        let x: CGFloat
        /// Size the subview is proposed and placed at.
        let size: CGSize
    }

    /// One wrapped row of subviews.
    private struct Row {
        /// Items in left-to-right order.
        var items: [Item] = []
        /// Trailing edge of the last item.
        var width: CGFloat = 0
        /// Height of the tallest item.
        var height: CGFloat = 0
    }

    /// Greedily distributes subviews into rows that fit `maxWidth`.
    ///
    /// Regular subviews are measured at their ideal size and wrap when they would overflow; only a
    /// single subview wider than the whole row is given a constrained width proposal. A subview
    /// carrying a `.flowFillsRemainingWidth(minWidth:)` value takes all remaining row width (or its
    /// `minWidth` when `maxWidth` is infinite), wrapping first if less than `minWidth` is left.
    ///
    /// - Parameters:
    ///   - subviews: The layout's subviews.
    ///   - maxWidth: Available row width; may be `.infinity` for an unspecified proposal.
    /// - Returns: The rows with per-item offsets and sizes.
    private func arrange(subviews: Subviews, maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for index in subviews.indices {
            let subview = subviews[index]
            var x = current.items.isEmpty ? 0 : current.width + horizontalSpacing
            let size: CGSize

            if let fillMinWidth = subview[FlowFillsRemainingWidthKey.self] {
                if !current.items.isEmpty, maxWidth - x < fillMinWidth {
                    rows.append(current)
                    current = Row()
                    x = 0
                }
                let width = maxWidth.isFinite ? max(maxWidth - x, 0) : fillMinWidth
                let height = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
                size = CGSize(width: width, height: height)
            } else {
                let ideal = subview.sizeThatFits(.unspecified)
                let width = min(ideal.width, maxWidth)
                if !current.items.isEmpty, x + width > maxWidth {
                    rows.append(current)
                    current = Row()
                    x = 0
                }
                // Only a single subview wider than the whole row gets a constrained proposal.
                size = width < ideal.width
                    ? subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
                    : ideal
            }

            current.items.append(Item(index: index, x: x, size: size))
            current.width = x + size.width
            current.height = max(current.height, size.height)
        }

        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}

/// Layout value carrying the minimum width of a subview that should fill the rest of its
/// ``FlowLayout`` row; `nil` for regular subviews.
private struct FlowFillsRemainingWidthKey: LayoutValueKey {
    static let defaultValue: CGFloat? = nil
}

extension View {
    /// Inside a ``FlowLayout``, stretches this view to the end of its row; wraps it onto a new row
    /// when less than `minWidth` would be left.
    ///
    /// - Important: Must be the **outermost** modifier on the subview — ``FlowLayout`` only reads
    ///   layout values from its direct subviews, so wrapping this in further modifiers (padding,
    ///   frame, etc.) silently disables it.
    /// - Parameter minWidth: Minimum width the view needs; if less remains in the current row, it
    ///   starts a new row. Also used as the view's width when the proposal is unbounded.
    /// - Returns: The view tagged with the fill-remaining-width layout value.
    func flowFillsRemainingWidth(minWidth: CGFloat) -> some View {
        layoutValue(key: FlowFillsRemainingWidthKey.self, value: minWidth)
    }
}
