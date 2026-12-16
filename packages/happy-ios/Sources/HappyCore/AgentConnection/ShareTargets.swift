import Foundation
import HappyWire

/// A conversation the share extension can send what another app shared
/// to: a bot, a task, or a chat in a project, by its conversation's ID.
public struct ShareTarget: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case bot
        case task
        case chat
    }

    public var agentId: String
    public var kind: Kind
    /// As home names it; nil for a chat that has no title yet.
    public var name: String?
    /// A chat's project or worktree, as home names it; nil for a bot or a task.
    public var place: String?

    public init(agentId: String, kind: Kind, name: String?, place: String? = nil) {
        self.agentId = agentId
        self.kind = kind
        self.name = name
        self.place = place
    }
}

/// Where the share extension offers to send things, read from the
/// computer's `GET /v0/bootstrap/desktop` as the share sheet opens: the
/// bots and the tasks the person joined in home's order, then the chats
/// in projects that did something last, at most `recentChats` of them.
/// Archived conversations, subtasks and ones that take no messages are
/// left out. `settings` are the person's, for the mode a message goes with.
public struct ShareTargets: Equatable, Sendable {
    public static let recentChats = 20

    public var bots: [ShareTarget]
    public var tasks: [ShareTarget]
    public var chats: [ShareTarget]
    /// Whether the computer keeps a Bible (`capabilities.bible`).
    public var servesBible: Bool
    public var settings: [String: JSONValue]

    public init(_ desktop: DesktopSnapshot, servesBible: Bool) {
        func open(_ agent: AgentWire.Agent?) -> AgentWire.Agent? {
            guard let agent, agent.archivedAt == nil, agent.canSendMessages != false else { return nil }
            return agent
        }
        let owners = (desktop.bots ?? []) + (desktop.tasks ?? [])
        let ownersAgents = Set(owners.compactMap { $0.agent?.id })
        bots = (desktop.bots ?? []).filter { $0.status != "archived" }.compactMap { bot in
            open(bot.agent).map { ShareTarget(agentId: $0.id, kind: .bot, name: bot.name) }
        }
        let tasksByID = Dictionary((desktop.tasks ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        tasks = (desktop.taskMemberships ?? []).compactMap { tasksByID[$0.taskId] }.filter { $0.status != "archived" }.compactMap { task in
            open(task.agent).map { ShareTarget(agentId: $0.id, kind: .task, name: task.name) }
        }
        var places: [(agents: [AgentWire.Agent], name: String)] = desktop.projects.filter { $0.status != "archived" }.map { ($0.agents, $0.name) }
        places += desktop.workspaces.filter { $0.status != "archived" }.map { ($0.agents, $0.name) }
        var seen = Set<String>()
        let chats = places.flatMap { place in
            place.agents.compactMap { agent -> (AgentWire.Agent, String)? in
                guard let agent = open(agent), agent.parentAgentId == nil, !ownersAgents.contains(agent.id), seen.insert(agent.id).inserted else { return nil }
                return (agent, place.name)
            }
        }
        self.chats = chats.sorted { ($0.0.activityAt ?? 0) > ($1.0.activityAt ?? 0) }.prefix(Self.recentChats).map { agent, place in
            ShareTarget(agentId: agent.id, kind: .chat, name: agent.title, place: place)
        }
        self.servesBible = servesBible
        var settings: [String: JSONValue] = [:]
        for setting in desktop.userSettings ?? [] where setting.value != .null { settings[setting.key] = setting.value }
        self.settings = settings
    }
}

extension AgentClient {
    /// Where the share extension can send things, as `ShareTargets` reads them.
    public func shareTargets() async throws -> ShareTargets {
        let value = try await decode(JSONValue.self, "GET", "/v0/bootstrap/desktop")
        let desktop = try JSONDecoder().decode(DesktopSnapshot.self, from: JSONEncoder().encode(value))
        return ShareTargets(desktop, servesBible: value["health"]?["capabilities"]?["bible"]?.boolValue == true)
    }

    /// What another app shared, sent to `agentId` as one message under the
    /// ID `id` (the same on every try): `files` as attachments, or written
    /// to its workspace on a computer without them (`deliverMessage`), and
    /// `text` as the message's words. It goes with the conversation's own
    /// mode, or with what the person's next session starts on
    /// (`settings`) when it has none yet. Each file's bytes as they go out
    /// are on `board`, by `UploadProgressBoard.fileKey(id, index)`.
    public func share(to agentId: String, id: String, text: String, files: [QueuedFile], settings: [String: JSONValue], board: UploadProgressBoard) async throws {
        let current: AgentWire.Mode? = try? await agentMode(agentId)
        let mode: AgentWire.Mode
        if let current { mode = current } else { mode = try await defaultMode(ModelPreferences(settings)) }
        let message = QueuedMessage(id: id, agentID: agentId, text: text, pictures: [], mode: mode, files: files)
        try await deliverMessage(message, board: board) { _ in }
    }
}
