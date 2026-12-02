import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Home's projects (`HomeProjects`): a project's fold after its title, as
/// Codex draws it, and the compose and "+" buttons at the rows' ends.
extension GroupedSidebarMetrics {
    /// From a project's title to its fold's glyph square; the glyph's own
    /// side bearing adds to it.
    public static let foldAfterTitleGap: CGFloat = 2
    /// A project's or worktree's compose, in the trailing square.
    public static let composeGlyph: CGFloat = 20
    /// The Projects heading's "+", on its title's middle.
    public static let addGlyph: CGFloat = 20
}
