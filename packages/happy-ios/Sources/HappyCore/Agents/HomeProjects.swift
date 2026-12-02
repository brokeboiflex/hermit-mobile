import Foundation

/// Home's projects (Hermit), as Codex's phone lists them and more: every
/// project the computer has, empty ones too, under a Projects heading
/// whose "+" makes a new one. A project folds what is in it (its chats,
/// then its worktrees with theirs, as `SidebarRows.make` nests them), and
/// each project and worktree has a compose of its own that starts a chat
/// there. What folds is the person's, kept on this phone; a project
/// starts unfolded.
///
/// Laid over home's rows on the phone and on the iPad's sidebar alike,
/// from the rows `SidebarRows.make` draws: their order and their status
/// marks are its.
public enum HomeProjects {
    /// The divider `SidebarRows.make` puts before the projects, which the
    /// heading takes the place of.
    public static let headingId = "direct:projects"

    /// `rows` with the projects drawn as home lists them, and what is
    /// folded left out (`Rows.visible`).
    ///
    /// - `folded`: the projects folded, by ID.
    /// - `heading`: the Projects heading's words, its "+" making a project;
    ///   nil where none is made from the phone (a Happy Cloud server's), and
    ///   the divider stays.
    public static func rows(_ rows: [Row], folded: Set<String>, heading: String?) -> [Row] {
        var drawn: [Row] = []
        drawn.reserveCapacity(rows.count)
        for (index, row) in rows.enumerated() {
            var row = row
            if row.id == headingId, row.kind == .separator, let heading {
                row = Row(id: headingId, nodeId: headingId, kind: .section, label: heading)
                row.trailingAction = .add
                drawn.append(row)
                continue
            }
            switch row.targetKind {
            case "project" where row.kind == .space:
                let nests = rows.indices.contains(index + 1) && rows[index + 1].depth > row.depth
                row.collapsed = nests ? folded.contains(projectId(row) ?? "") : nil
                row.trailingAction = .compose
                // A project without a picture of its own is a folder.
                if case .placeholder = row.mark { row.mark = .glyph(folderGlyph) }
            case "workspace" where row.kind == .space:
                row.trailingAction = .compose
                row.mark = .glyph(worktreeGlyph)
            default:
                break
            }
            drawn.append(row)
        }
        return Rows.visible(drawn)
    }

    /// The project a project's row stands for.
    public static func projectId(_ row: Row) -> String? {
        guard row.targetKind == "project" else { return nil }
        return row.workspaceId
    }

    /// Where a compose on `row` starts its chat: the project's own folder
    /// or the worktree's; nil for any other row.
    public static func workspace(_ row: Row) -> NewTask.Workspace? {
        guard row.kind == .space, row.targetKind == "project" || row.targetKind == "workspace", let id = row.workspaceId else { return nil }
        return NewTask.Workspace(id: id, name: row.label, isWorktree: row.targetKind == "workspace")
    }

    /// `folded` with `projectId` folded or unfolded.
    public static func toggled(_ folded: Set<String>, _ projectId: String) -> Set<String> {
        var folded = folded
        if folded.remove(projectId) == nil { folded.insert(projectId) }
        return folded
    }

    public static let folderGlyph = "folder-outline"
    public static let worktreeGlyph = "git-branch-outline"
}
