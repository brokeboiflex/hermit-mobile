import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The share extension's send screen, for Save to Bible and for a
/// conversation, under its navigation bar, in a scroll view's content:
/// where it goes, the message going with it (a conversation's), then the
/// files, one row each in a card, then what happened.
///
///     ┌ safe area ───────────────────────────────┐
///     │ 16 To the Bible on Studio Mac, in …    16│ 16 down
///     │ 16 ┌ Add a message ──────────────────┐ 16│ 16 under it, 96 to 200 tall
///     │    └─────────────────────────────────┘   │
///     │ 16 ┌─────────────────────────────────┐ 16│ 16 under it
///     │    │ 16 trip-plan.pdf             16 │   │ 12 down
///     │    │ 16 1.2 MB                       │   │ 2 under the name
///     │    │ ─────────────────────────────── │   │ a hairline from 16 in
///     │    │ 16 whiteboard.png               │   │
///     │    │ 16 340 KB                       │   │ 12 under the last
///     │    └─────────────────────────────────┘   │
///     │ 16 Saving…                             16│ 16 under the card
///     │ 16 ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━ 16│ 12 under it, 4 tall
///     └ the content's foot: 24 past the last ────┘ and the safe area's
///
/// Any part may be missing (an iPhone not paired has only its words); what
/// is there stands in this order, each 16 under the one before.
public struct ShareLayout: Equatable, Sendable {
    public enum Metrics {
        public static let inset: CGFloat = 16
        public static let top: CGFloat = 16
        public static let spacing: CGFloat = 16
        public static let rowPadding: CGFloat = 12
        public static let detailSpacing: CGFloat = 2
        public static let cardRadius: CGFloat = 12
        public static let fieldMinHeight: CGFloat = 96
        public static let fieldMaxHeight: CGFloat = 200
        /// Around the field's text, and its placeholder's.
        public static let fieldPadding: CGFloat = 12
        public static let progressSpacing: CGFloat = 12
        public static let progressHeight: CGFloat = 4
        public static let bottom: CGFloat = 24
    }

    /// One saved thing in the card, in the content's coordinates.
    public struct Row: Equatable, Sendable {
        public var name: CGRect
        public var detail: CGRect
        /// The hairline over it; none over the first.
        public var separator: CGRect?
    }

    public var destination: CGRect?
    /// The message's text view, its own height between the two bounds:
    /// past the larger it scrolls inside.
    public var field: CGRect?
    /// The field's placeholder, where its first line of text starts.
    public var placeholder: CGRect?
    public var card: CGRect?
    public var rows: [Row]
    public var message: CGRect?
    public var progress: CGRect?
    /// The scroll view's content size.
    public var contentSize: CGSize

    /// `size` is the screen's, `safeArea` its safe area with the bar.
    /// `field` measures the message's text view at the content's width,
    /// `placeholder` its placeholder inside its padding.
    /// `rows` measure each thing's name and its detail; `progress` is shown
    /// while saving. `hairline` is a pixel at the screen's scale.
    public init(size: CGSize, safeArea: LayoutInsets, destination: Measurable?, field: Measurable? = nil, placeholder: Measurable? = nil, rows: [(name: Measurable, detail: Measurable)],
                message: Measurable?, progress: Bool, hairline: CGFloat) {
        typealias M = Metrics
        let band = safeArea.sides(of: size)
        let left = band.minX + M.inset
        let width = max(0, band.width - 2 * M.inset)
        var y = safeArea.top + M.top
        var placed = false
        func next() { if placed { y += M.spacing }; placed = true }

        if let destination {
            next()
            let height = destination.height(fitting: width).rounded(.up)
            self.destination = CGRect(x: left, y: y, width: width, height: height)
            y += height
        } else {
            self.destination = nil
        }

        if let field {
            next()
            let height = min(M.fieldMaxHeight, max(M.fieldMinHeight, field.height(fitting: width).rounded(.up)))
            self.field = CGRect(x: left, y: y, width: width, height: height)
            let inner = max(0, width - 2 * M.fieldPadding)
            self.placeholder = placeholder.map {
                CGRect(x: left + M.fieldPadding, y: y + M.fieldPadding, width: inner, height: $0.height(fitting: inner).rounded(.up))
            }
            y += height
        } else {
            self.field = nil
            self.placeholder = nil
        }

        var placedRows: [Row] = []
        if rows.isEmpty {
            card = nil
        } else {
            next()
            let top = y
            let inner = max(0, width - 2 * M.inset)
            var rowY = top
            for (index, row) in rows.enumerated() {
                let separator = index == 0 ? nil : CGRect(x: left + M.inset, y: rowY, width: inner, height: hairline)
                let nameHeight = row.name.height(fitting: inner).rounded(.up)
                let detailHeight = row.detail.height(fitting: inner).rounded(.up)
                let name = CGRect(x: left + M.inset, y: rowY + M.rowPadding, width: inner, height: nameHeight)
                let detail = CGRect(x: left + M.inset, y: name.maxY + M.detailSpacing, width: inner, height: detailHeight)
                placedRows.append(Row(name: name, detail: detail, separator: separator))
                rowY = detail.maxY + M.rowPadding
            }
            card = CGRect(x: left, y: top, width: width, height: rowY - top)
            y = rowY
        }
        self.rows = placedRows

        if let message {
            next()
            let height = message.height(fitting: width).rounded(.up)
            self.message = CGRect(x: left, y: y, width: width, height: height)
            y += height
        } else {
            self.message = nil
        }

        if progress {
            y += placed ? M.progressSpacing : 0
            placed = true
            self.progress = CGRect(x: left, y: y, width: width, height: M.progressHeight)
            y += M.progressHeight
        } else {
            self.progress = nil
        }

        contentSize = CGSize(width: size.width, height: y + M.bottom + safeArea.bottom)
    }
}
