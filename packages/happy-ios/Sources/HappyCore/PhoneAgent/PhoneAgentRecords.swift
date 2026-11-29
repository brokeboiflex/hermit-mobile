import Foundation
import HappyWire

/// A conversation with the agent on this phone: one task with its one
/// agent, as the daemon pairs them. The three IDs are the ones the app
/// named when it made it (`POST /v0/tasks`).
public struct PhoneChat: Codable, Equatable, Sendable {
    public var agentId: String
    public var taskId: String
    public var workspaceId: String
    /// "New Task" until the person names it or its first message does.
    public var name: String
    /// Whether it has a name of its own yet: the person's, or the one its
    /// first message gave it. Once named it is renamed only by the person.
    public var named: Bool
    /// Where it stands in the person's list.
    public var orderKey: String
    /// The task's and the agent's versions (UUIDv7), each moving with its own changes.
    public var taskVersion: String
    public var agentVersion: String
    public var createdAt: Int
    public var updatedAt: Int
    public var lastActivityAt: Int?
    public var archivedAt: Int?
    /// When an answer finished that the person has not opened yet.
    public var unreadSince: Int?
    /// The mode its last accepted message carried.
    public var mode: AgentWire.Mode?
    public var draft: AgentWire.DraftValue?
    public var draftUpdatedAt: Int
}

public enum PhoneRunStatus: String, Codable, Sendable {
    case running, completed, aborted, failed
}

/// Why a run ended, as the daemon names it.
public enum PhoneRunReason: String, Codable, Sendable {
    case completed, steering, abort, error
}

public struct PhoneRun: Codable, Equatable, Sendable {
    public var id: String
    public var agentId: String
    public var status: PhoneRunStatus
    public var reason: PhoneRunReason?
    public var startedAt: Int
    public var endedAt: Int?
    public var providerId: String
    public var modelId: String
    public var inputTokens: Int
    public var outputTokens: Int
}

/// One tool invocation in an agent's message. `id` is the one this phone
/// gave it when it started, as the daemon gives its own: the transcript
/// knows the call by it, and so does the model when the conversation is
/// sent again. The model service's own call ID is never kept.
public struct PhoneToolCall: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case running, completed, failed
    }

    public var id: String
    public var name: String
    public var arguments: JSONValue
    public var status: Status
    /// What the model was told came of it; nil while it runs.
    public var output: String?
    /// The daemon's typed rendering of what the call did, where it has one.
    public var presentation: JSONValue?
}

public enum PhoneBlock: Codable, Equatable, Sendable {
    case text(String)
    case tool(PhoneToolCall)
}

/// Why a turn failed: the daemon's typed failure kinds this phone can tell apart.
public struct PhoneFailure: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case signinMissing = "signin_missing"
        case rateLimited = "rate_limited"
        case providerUnavailable = "provider_unavailable"
        case network
        case `internal`
    }

    public enum Resolution: Codable, Equatable, Sendable {
        case retried(at: Int)
        case switched(at: Int, providerId: String, modelId: String)
    }

    public var kind: Kind
    /// One user-safe sentence.
    public var message: String
    /// The service that failed, as a sentence names it: "Anthropic", or a
    /// model server's host.
    public var vendor: String
    /// A stable machine-readable word (`error.code`).
    public var code: String
    /// The mode the failed attempt ran on.
    public var mode: AgentWire.Mode
    public var resolution: Resolution?
}

/// A message as this phone keeps it: one of the three it makes. The wire's
/// message object is written from it (`PhoneAgentWire.message`).
public struct PhoneMessage: Codable, Equatable, Sendable {
    public enum Body: Codable, Equatable, Sendable {
        /// What the person wrote, the mode it was sent with and what the
        /// sending client attached to it.
        case user(text: String, mode: AgentWire.Mode, delivery: String, clientMetadata: JSONValue?)
        /// One inference's output, its blocks in order.
        case agent(blocks: [PhoneBlock], providerId: String, modelId: String)
        /// A turn's failure.
        case failure(PhoneFailure)
    }

    public var id: String
    public var agentId: String
    /// Nil while a person's message waits to be taken up.
    public var runId: String?
    public var createdAt: Int
    public var body: Body
}

extension PhoneMessage {
    var tools: [PhoneToolCall] {
        guard case .agent(let blocks, _, _) = body else { return [] }
        return blocks.compactMap { if case .tool(let call) = $0 { call } else { nil } }
    }

    var text: String {
        switch body {
        case .user(let text, _, _, _): return text
        case .agent(let blocks, _, _): return blocks.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined()
        case .failure(let failure): return failure.message
        }
    }
}

/// The conversation as a model reads it, made from what the transcript
/// keeps: a person's message is a user turn, an agent's message is its
/// text and calls followed by those calls' results. Failures are the
/// person's to read, not the model's. A call that never got a result (the
/// app was closed mid-tool) is answered as interrupted, so every call the
/// model made is followed by a result, as both APIs require.
enum ModelConversation {
    static let interrupted = "The call was interrupted before it finished."

    static func turns(_ messages: [PhoneMessage]) -> [ModelTurn] {
        var turns: [ModelTurn] = []
        for message in messages {
            switch message.body {
            case .user(let text, _, _, _):
                turns.append(.user(text))
            case .agent(let blocks, _, _):
                let text = blocks.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined()
                let calls = message.tools
                guard !text.isEmpty || !calls.isEmpty else { continue }
                // Named by this phone's ID: the service's own means nothing
                // to another service, or to this one after a model change.
                turns.append(.assistant(text: text, calls: calls.map { ModelToolCall(id: $0.id, name: $0.name, arguments: $0.arguments) }))
                if !calls.isEmpty {
                    turns.append(.toolResults(calls.map { call in
                        ModelToolResult(callId: call.id, output: call.output ?? interrupted, isError: call.status != .completed)
                    }))
                }
            case .failure:
                continue
            }
        }
        return turns
    }
}
