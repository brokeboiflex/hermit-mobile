import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Desktop's chat wallpaper (`styles/chat-wallpaper.css`) over an agent's
/// chat screen of `size`. It is the screen's ground and holds still: the
/// transcript scrolls over it, and the composer stands on it. A pattern is
/// its 480 tile repeated from the screen's top-left corner, so a wider
/// screen adds pattern without moving any; the person's own picture covers
/// the screen, centred, under a veil of the surface (the view's aspect
/// fill), and needs no frames of its own.
public struct ChatWallpaperLayout: Equatable, Sendable {
    public enum Metrics {
        /// `var(--happy-chat-wallpaper-image) 0 0 / 480px 480px repeat`.
        public static let tile: CGFloat = 480
        /// `--happy-chat-wallpaper-veil`: `color-mix(in srgb, var(--surface)
        /// 82%, transparent)`, so prose keeps its contrast on a picture.
        public static let veilOpacity: CGFloat = 0.82
    }

    /// The tiles that cover the screen, a row at a time from its top-left
    /// corner; the last in each row and column runs past its edge.
    public var tiles: [CGRect]

    /// `tile` is the pattern's side: the chat's, or a smaller one for a
    /// preview of it (`ChatWallpaperPickerLayout.Metrics.previewTile`).
    public init(size: CGSize, tile: CGFloat = Metrics.tile) {
        guard size.width > 0, size.height > 0, tile > 0 else {
            tiles = []
            return
        }
        let columns = Int((size.width / tile).rounded(.up))
        let rows = Int((size.height / tile).rounded(.up))
        tiles = (0..<rows).flatMap { row in
            (0..<columns).map { column in
                CGRect(x: CGFloat(column) * tile, y: CGFloat(row) * tile, width: tile, height: tile)
            }
        }
    }
}

/// Settings › Appearance › Chat Wallpaper: every wallpaper as a preview of
/// a chat's ground, Telegram's grid of backgrounds, three to a row in the
/// settings column with its cards' margins, each named under it. The chosen
/// one wears a check in its corner; the ring around it is drawn inside its
/// own edge, so nothing moves when the choice does.
public struct ChatWallpaperPickerLayout: Equatable, Sendable {
    public enum Metrics {
        public static let columns = 3
        /// Between previews, as desktop's picker spaces its swatches.
        public static let gap: CGFloat = 12
        public static let rowGap: CGFloat = 16
        public static let top: CGFloat = 20
        /// A preview's height for its width: a phone's chat, upright.
        public static let aspect: CGFloat = 1.6
        public static let radius: CGFloat = 14
        /// The chosen one's ring, inside its edge.
        public static let ring: CGFloat = 2.5
        public static let check: CGFloat = 24
        public static let checkInset: CGFloat = 6
        /// The glyph a preview without a picture yet shows in its middle.
        public static let glyph: CGFloat = 28
        public static let labelGap: CGFloat = 6
        public static let labelHeight: CGFloat = 18
        /// desktop's swatch: the tile at a quarter of the chat's, so a few
        /// of its marks fit.
        public static let previewTile: CGFloat = 120
    }

    public struct Choice: Equatable, Sendable {
        /// The whole choice, preview and name, in the page's space.
        public var frame: CGRect
        /// In the choice's own space.
        public var preview: CGRect
        public var label: CGRect
        /// In the preview's own space.
        public var check: CGRect
        public var glyph: CGRect
    }

    public var choices: [Choice]
    public var contentHeight: CGFloat

    /// `count` previews in a column `width` wide.
    public init(width: CGFloat, count: Int) {
        typealias M = Metrics
        let side = SettingsLayout.Metrics.side
        let columns = CGFloat(M.columns)
        let previewWidth = max(0, ((width - side * 2 - M.gap * (columns - 1)) / columns).rounded(.down))
        let previewHeight = (previewWidth * M.aspect).rounded()
        let rowHeight = previewHeight + M.labelGap + M.labelHeight
        choices = (0..<max(0, count)).map { index in
            let column = CGFloat(index % M.columns)
            let row = CGFloat(index / M.columns)
            return Choice(
                frame: CGRect(x: side + column * (previewWidth + M.gap), y: M.top + row * (rowHeight + M.rowGap), width: previewWidth, height: rowHeight),
                preview: CGRect(x: 0, y: 0, width: previewWidth, height: previewHeight),
                label: CGRect(x: 0, y: previewHeight + M.labelGap, width: previewWidth, height: M.labelHeight),
                check: CGRect(x: previewWidth - M.checkInset - M.check, y: previewHeight - M.checkInset - M.check, width: M.check, height: M.check),
                glyph: CGRect(x: ((previewWidth - M.glyph) / 2).rounded(), y: ((previewHeight - M.glyph) / 2).rounded(), width: M.glyph, height: M.glyph)
            )
        }
        let rows = (max(0, count) + M.columns - 1) / M.columns
        contentHeight = M.top + CGFloat(rows) * rowHeight + CGFloat(max(0, rows - 1)) * M.rowGap + SettingsLayout.Metrics.bottom
    }
}
