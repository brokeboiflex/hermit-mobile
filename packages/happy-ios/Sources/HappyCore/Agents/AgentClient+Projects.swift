import Foundation
import HappyWire

// Projects made from the phone, and chats started in them (happy-agent
// API.md, "Projects and workspaces", `GET /v0/folders` and "Agents").

/// A folder on the computer and the folders in it, as `GET /v0/folders`
/// lists them: where a new project's folder is chosen or made.
public struct FolderListing: Decodable, Equatable, Sendable {
    public struct Folder: Decodable, Equatable, Sendable {
        /// Absolute, on the computer.
        public var path: String
        public var name: String
        /// The folder it is in; nil at the top of the computer's disk.
        public var parent: String?
        /// This folder is the person's home on the computer. The daemon may
        /// say so as a flag or by naming home's path; either is read.
        public var isHome: Bool

        public init(path: String, name: String, parent: String?, isHome: Bool) {
            self.path = path
            self.name = name
            self.parent = parent
            self.isHome = isHome
        }

        enum CodingKeys: String, CodingKey { case path, name, parent, home }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            path = try container.decode(String.self, forKey: .path)
            name = try container.decode(String.self, forKey: .name)
            parent = try container.decodeIfPresent(String.self, forKey: .parent)
            if let flag = try? container.decodeIfPresent(Bool.self, forKey: .home) {
                isHome = flag
            } else if let home = try? container.decodeIfPresent(String.self, forKey: .home) {
                isHome = home == path
            } else {
                isHome = false
            }
        }
    }

    /// One folder inside: a project already when `projectId` is set, a Git
    /// repository when `git`.
    public struct Entry: Decodable, Equatable, Sendable {
        public var name: String
        public var path: String
        public var projectId: String?
        public var git: Bool

        public init(name: String, path: String, projectId: String? = nil, git: Bool = false) {
            self.name = name
            self.path = path
            self.projectId = projectId
            self.git = git
        }

        enum CodingKeys: String, CodingKey { case name, path, projectId, git }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            path = try container.decode(String.self, forKey: .path)
            projectId = try container.decodeIfPresent(String.self, forKey: .projectId)
            git = try container.decodeIfPresent(Bool.self, forKey: .git) ?? false
        }
    }

    public var folder: Folder
    public var entries: [Entry]
    /// The computer listed only the first of a folder's many folders.
    public var truncated: Bool

    public init(folder: Folder, entries: [Entry], truncated: Bool = false) {
        self.folder = folder
        self.entries = entries
        self.truncated = truncated
    }

    enum CodingKeys: String, CodingKey { case folder, entries, truncated }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        folder = try container.decode(Folder.self, forKey: .folder)
        entries = try container.decode([Entry].self, forKey: .entries)
        truncated = try container.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
    }
}

/// A project as the computer answered its making: enough to name it and
/// start a chat in it. The rest comes with home's sync.
public struct AddedProject: Equatable, Sendable {
    public var id: String
    public var name: String
    /// Its folder on the computer; nil where the computer doesn't say (a
    /// clone on a runner not yet connected).
    public var path: String?
    /// Its setup (a clone, Git's first read) is still running.
    public var initializing: Bool
    /// What went wrong setting it up, as the computer says it.
    public var failure: String?

    public init(id: String, name: String, path: String? = nil, initializing: Bool = false, failure: String? = nil) {
        self.id = id
        self.name = name
        self.path = path
        self.initializing = initializing
        self.failure = failure
    }

    init?(_ project: JSONValue?) {
        guard let project, let id = project["id"]?.stringValue, let name = project["name"]?.stringValue else { return nil }
        self.id = id
        self.name = name
        path = project["compute"]?["path"]?.stringValue
        let initialization = project["initialization"]
        initializing = initialization?["status"]?.stringValue == "initializing"
        failure = initialization?["status"]?.stringValue == "failed" ? initialization?["error"]?.stringValue : nil
    }
}

extension AgentClient {
    /// The folders in `path` on the computer (`GET /v0/folders`); nil for
    /// the person's home there.
    public func folders(in path: String?) async throws -> FolderListing {
        let query = path.map { "?path=\(Self.escape($0))" } ?? ""
        return try await decode(FolderListing.self, "GET", "/v0/folders" + query)
    }

    /// Makes the folder at `path` a project (`POST /v0/projects`); with
    /// `create`, makes that one last folder first (its parent must exist).
    /// A folder that is a project already answers that project.
    public func addProject(path: String, create: Bool = false) async throws -> AddedProject {
        var fields: [String: JSONValue] = ["path": .string(path)]
        if create { fields["create"] = .bool(true) }
        let answer = try await decode(JSONValue.self, "POST", "/v0/projects", json: .object(fields))
        guard let project = AddedProject(answer["project"]) else { throw AgentClientError.invalidResponse }
        return project
    }

    /// Clones `owner/name` from GitHub into a project of its own
    /// (`POST /v0/projects/clone`), named `name`. The computer answers at
    /// once; the clone lands later, and home's sync brings it.
    public func cloneProject(repository: String, name: String) async throws -> AddedProject {
        let body: JSONValue = .object([
            "name": .string(name),
            "source": .object(["kind": .string("github"), "repository": .string(repository)]),
        ])
        let answer = try await decode(JSONValue.self, "POST", "/v0/projects/clone", json: body)
        guard let project = AddedProject(answer["project"]) else { throw AgentClientError.invalidResponse }
        return project
    }

    /// Makes a conversation in a project or one of its worktrees
    /// (`POST /v0/agents`), as desktop's project row makes one, under the
    /// ID this phone named for it: asked again, the same ID answers the
    /// same conversation. Its ID, as the computer gives it.
    public func createAgent(id: String, workspaceId: String, mutationId: String) async throws -> String {
        let body: JSONValue = .object(["id": .string(id), "workspaceId": .string(workspaceId), "mutationId": .string(mutationId)])
        let answer = try await decode(JSONValue.self, "POST", "/v0/agents", json: body)
        guard let agentId = answer["agent"]?["id"]?.stringValue else { throw AgentClientError.invalidResponse }
        return agentId
    }
}

/// A GitHub repository as the person types it: `owner/name`, or the
/// address it is at. Nil for anything else.
public struct GitHubRepository: Equatable, Sendable {
    public var owner: String
    public var name: String

    /// `owner/name`, as the clone route takes it.
    public var path: String { "\(owner)/\(name)" }

    public init?(_ typed: String) {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://"] where text.lowercased().hasPrefix(prefix) { text.removeFirst(prefix.count) }
        if text.lowercased().hasPrefix("www.") { text.removeFirst(4) }
        if text.lowercased().hasPrefix("github.com/") { text.removeFirst("github.com/".count) }
        if text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix(".git") { text.removeLast(4) }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        func valid(_ part: Substring) -> Bool {
            !part.isEmpty && part != "." && part != ".." && part.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
        }
        guard valid(parts[0]), valid(parts[1]) else { return nil }
        owner = String(parts[0])
        name = String(parts[1])
    }
}

/// A new folder's name as typed: one folder, no path. Nil when it can't
/// be one.
public enum FolderName {
    public static func valid(_ typed: String) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"), !name.contains("\0"), name.utf8.count <= 255 else { return nil }
        return name
    }

    /// `name` inside `folder`, joined as the computer writes its paths: a
    /// Windows computer's with its own separator.
    public static func path(_ name: String, in folder: String) -> String {
        let separator = folder.contains("\\") && !folder.contains("/") ? "\\" : "/"
        return folder.hasSuffix(separator) ? folder + name : folder + separator + name
    }
}
