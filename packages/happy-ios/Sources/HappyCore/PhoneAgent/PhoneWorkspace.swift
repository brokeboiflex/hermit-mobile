import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// The one folder an agent on this phone may read and write: `Workspace`
/// in the app's Documents. Every path a tool is given is resolved here,
/// and nothing outside the folder is ever opened. (The Files app shows it
/// only if the app shares its Documents, which it does not today.)
///
/// A path names a place under the folder, with or without a leading `/`.
/// It is refused when it has a `..` step, and when anything along it that
/// exists is, or leads through, a symbolic link ending outside the folder:
/// each existing step is replaced by its real path and checked before the
/// next is taken. Steps that don't exist yet can't be links, so a new
/// file's place is the checked folder it is made in.
public struct PhoneWorkspace: Sendable {
    public struct Place: Equatable, Sendable {
        /// Where it is on disk, links resolved.
        public var url: URL
        /// The path inside the workspace, as the transcript shows it; `.`
        /// for the workspace itself.
        public var path: String
        public var exists: Bool
    }

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// The app's own: `Documents/Workspace`.
    public static func inDocuments() -> PhoneWorkspace? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first.map {
            PhoneWorkspace(root: $0.appendingPathComponent("Workspace", isDirectory: true))
        }
    }

    static let maxDepth = 32
    static let maxPathBytes = 1024

    /// The folder's real path, made if it isn't there yet.
    func realRoot() throws -> String {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard let real = Self.realPath(root.path) else { throw PhoneToolFailure("The workspace folder can't be opened.") }
        return real
    }

    /// Where `path` is, or would be, inside the workspace. Throws a
    /// `PhoneToolFailure` for one that leaves it.
    public func place(_ path: String) throws -> Place {
        guard !path.utf8.contains(0) else { throw PhoneToolFailure("The path contains a NUL character.") }
        guard path.utf8.count <= Self.maxPathBytes else { throw PhoneToolFailure("The path is too long.") }
        let steps = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init).filter { $0 != "." }
        guard !steps.contains("..") else { throw PhoneToolFailure("The path `\(path)` leaves the workspace: `..` is not allowed.") }
        guard steps.count <= Self.maxDepth else { throw PhoneToolFailure("The path is nested too deeply.") }
        let base = try realRoot()
        var current = base
        var exists = true
        for step in steps {
            let next = current + "/" + step
            guard exists, Self.entryExists(next) else {
                // Nothing here yet, so nothing below it either: no link to follow.
                exists = false
                current = next
                continue
            }
            // A link, wherever it points, is followed to its end before it is trusted.
            guard let real = Self.realPath(next) else { throw PhoneToolFailure("The path `\(path)` goes through a link that leads nowhere.") }
            guard Self.contains(base, real) else { throw PhoneToolFailure("The path `\(path)` leaves the workspace through a link.") }
            current = real
        }
        return Place(url: URL(fileURLWithPath: current), path: steps.isEmpty ? "." : steps.joined(separator: "/"), exists: exists)
    }

    /// Whether `path` is `base` or under it, both real paths.
    static func contains(_ base: String, _ path: String) -> Bool {
        path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    /// Whether anything is at `path`, a link that leads nowhere included.
    static func entryExists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// `realpath(3)`: every link resolved, nil when the path doesn't lead anywhere.
    static func realPath(_ path: String) -> String? {
        guard let pointer = realpath(path, nil) else { return nil }
        defer { free(pointer) }
        return String(cString: pointer)
    }
}
