import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A new note for the Bible (`BibleNoteViewController`): where it is saved
/// under the bar, the title's field, a hairline, then the text to the
/// screen's foot, scrolling clear of the keyboard.
///
///     ┌ safe area ───────────────────────────────┐
///     │ 16 Saved as a Markdown file in …       16│ 12 down
///     │ 16 Title ······························ 16│ 8 under it, 44 tall
///     │ 16 ─────────────────────────────────── 16│ a hairline
///     │    Write your note ······················│ the text view, edge to
///     │    ······································│ edge, its words 12 down
///     └ the view's foot ─────────────────────────┘ and 16 in from the sides
public struct BibleNoteLayout: Equatable, Sendable {
    public enum Metrics {
        public static let inset: CGFloat = 16
        public static let top: CGFloat = 12
        public static let noteSpacing: CGFloat = 8
        public static let titleHeight: CGFloat = 44
        public static let textTop: CGFloat = 12
        public static let textBottom: CGFloat = 24
    }

    /// Where the note is saved, in small words.
    public var note: CGRect
    public var title: CGRect
    public var divider: CGRect
    /// The text view: the view's width, from the hairline to the foot.
    public var body: CGRect
    /// Where the words sit in the text view (its text container's inset).
    public var text: LayoutInsets
    /// What the text view keeps clear at its foot: the keyboard while it is
    /// up, else the safe area's bottom.
    public var bottomInset: CGFloat
    /// "Write your note", where the first word goes, in the text view.
    public var placeholder: CGRect

    /// `keyboardTop` is the keyboard's top in the view's coordinates; nil
    /// while it is down.
    public init(size: CGSize, safeArea: LayoutInsets, note: Measurable, placeholder: Measurable, hairline: CGFloat, keyboardTop: CGFloat?) {
        typealias M = Metrics
        let left = safeArea.left + M.inset
        let width = max(0, size.width - safeArea.left - safeArea.right - 2 * M.inset)
        var y = safeArea.top + M.top
        let noteHeight = note.height(fitting: width).rounded(.up)
        self.note = CGRect(x: left, y: y, width: width, height: noteHeight)
        y += noteHeight + M.noteSpacing
        title = CGRect(x: left, y: y, width: width, height: M.titleHeight)
        y += M.titleHeight
        divider = CGRect(x: left, y: y, width: width, height: hairline)
        y += hairline
        body = CGRect(x: 0, y: y, width: size.width, height: max(0, size.height - y))
        text = LayoutInsets(top: M.textTop, left: left, bottom: M.textBottom, right: safeArea.right + M.inset)
        if let keyboardTop, keyboardTop < size.height {
            bottomInset = max(0, size.height - keyboardTop)
        } else {
            bottomInset = safeArea.bottom
        }
        let measured = placeholder.size(fitting: width)
        self.placeholder = CGRect(x: left, y: M.textTop, width: measured.width.rounded(.up), height: measured.height.rounded(.up))
    }
}

/// A Bible file that is no longer there (`BibleFileViewController`): one
/// line of words 24 under the bar, 16 in from the safe area's sides.
public struct BibleFileLayout: Equatable, Sendable {
    public static let inset: CGFloat = 16
    public static let top: CGFloat = 24

    public var message: CGRect

    public init(size: CGSize, safeArea: LayoutInsets, message: Measurable?) {
        let width = max(0, size.width - safeArea.left - safeArea.right - 2 * Self.inset)
        let height = message.map { $0.height(fitting: width).rounded(.up) } ?? 0
        self.message = CGRect(x: safeArea.left + Self.inset, y: safeArea.top + Self.top, width: width, height: height)
    }
}
