//
//  FlowLayout.swift
//  Heavier
//

import SwiftUI

/// A custom Layout that wraps its children like words in a paragraph.
struct FlowLayout: Layout {
    var spacing: CGFloat
    /// Rows are centred unless this is `.leading`
    var alignment: HorizontalAlignment = .center

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = makeRows(proposal: proposal, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + max(0, CGFloat(rows.count - 1)) * spacing
        return CGSize(width: proposal.width ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let fitting = ProposedViewSize(width: bounds.width, height: nil)
        let rows = makeRows(proposal: fitting, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            let rowWidth = row.subviews.reduce(0) { $0 + $1.sizeThatFits(fitting).width } +
                           max(0, CGFloat(row.subviews.count - 1)) * spacing
            var x = bounds.minX + (alignment == .leading ? 0 : (bounds.width - rowWidth) / 2)
            for subview in row.subviews {
                let size = subview.sizeThatFits(fitting)
                subview.place(at: CGPoint(x: x, y: y), proposal: fitting)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var subviews: [LayoutSubview] = []
        var height: CGFloat = 0
    }

    private func makeRows(proposal: ProposedViewSize, subviews: Subviews) -> [Row] {
        let maxWidth = proposal.width ?? .infinity
        var rows: [Row] = []
        var current = Row()
        var currentWidth: CGFloat = 0
        // A child wider than a whole row is offered the row's width, so its text wraps
        let fitting = ProposedViewSize(width: proposal.width, height: nil)

        for subview in subviews {
            let size = subview.sizeThatFits(fitting)
            let neededWidth = currentWidth == 0 ? size.width : currentWidth + spacing + size.width
            if neededWidth > maxWidth, !current.subviews.isEmpty {
                rows.append(current)
                current = Row()
                currentWidth = 0
            }
            current.subviews.append(subview)
            current.height = max(current.height, size.height)
            currentWidth = currentWidth == 0 ? size.width : currentWidth + spacing + size.width
        }
        if !current.subviews.isEmpty { rows.append(current) }
        return rows
    }
}
