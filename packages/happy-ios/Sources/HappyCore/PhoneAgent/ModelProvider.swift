import Foundation
import HappyWire

/// One model service an agent on this phone can think with: a hosted API
/// reached over HTTPS, or (later) a model that runs on the device. The
/// agent loop knows only this protocol; each service's wire format stays
/// inside its own provider.
///
/// A new provider (Apple's on-device model, say) conforms to this and is
/// registered in `PhoneAgentProviders.make`; nothing else changes.
public protocol ModelProvider: Sendable {
    /// The models the service offers now, asked of the service itself.
    func models() async throws -> [ModelDescription]
    /// One inference over `request`: text as it is written, each tool call
    /// once it is whole, then how it ended. Cancelling the consumer's task
    /// closes the connection.
    func respond(to request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error>
}

/// A model as its service lists it.
public struct ModelDescription: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// The input window in tokens, where the service says.
    public var contextWindow: Int?

    public init(id: String, name: String, contextWindow: Int? = nil) {
        self.id = id
        self.name = name
        self.contextWindow = contextWindow
    }
}

/// A tool as a model is told of it: its name, what it does, and the JSON
/// Schema of its arguments.
public struct ModelToolDescription: Equatable, Sendable {
    public var name: String
    public var description: String
    public var parameters: JSONValue

    public init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

/// A tool call as the model made it. `id` is the service's own call ID,
/// which its result must name; it never leaves the provider's conversation.
public struct ModelToolCall: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// The arguments, a JSON object.
    public var arguments: JSONValue

    public init(id: String, name: String, arguments: JSONValue) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// What a tool call came to, as the model is told.
public struct ModelToolResult: Codable, Equatable, Sendable {
    public var callId: String
    public var output: String
    public var isError: Bool

    public init(callId: String, output: String, isError: Bool) {
        self.callId = callId
        self.output = output
        self.isError = isError
    }
}

/// One step of the conversation as a model reads it, in order: what the
/// person wrote, what the model answered (its text and the tools it
/// called), and what those tools returned.
public enum ModelTurn: Codable, Equatable, Sendable {
    case user(String)
    case assistant(text: String, calls: [ModelToolCall])
    case toolResults([ModelToolResult])
}

public struct ModelRequest: Equatable, Sendable {
    public var model: String
    public var instructions: String
    public var turns: [ModelTurn]
    public var tools: [ModelToolDescription]
    public var maxOutputTokens: Int

    public init(model: String, instructions: String, turns: [ModelTurn], tools: [ModelToolDescription], maxOutputTokens: Int) {
        self.model = model
        self.instructions = instructions
        self.turns = turns
        self.tools = tools
        self.maxOutputTokens = maxOutputTokens
    }
}

/// Why an inference stopped.
public enum ModelStop: Equatable, Sendable {
    /// The model finished what it had to say.
    case endTurn
    /// It called tools and waits for their results.
    case toolUse
    /// It ran into the output limit.
    case maxTokens
    /// It declined to answer.
    case refusal
    /// A reason this client doesn't know, as the service named it.
    case other(String)
}

public enum ModelEvent: Equatable, Sendable {
    /// More of the answer's text.
    case text(String)
    /// A tool call, whole, its arguments parsed.
    case toolCall(ModelToolCall)
    /// Tokens read and written by this inference so far (cumulative).
    case usage(input: Int, output: Int)
    /// The last event of a stream that ended as the service meant it to.
    case finished(ModelStop)
}

/// A provider's failure, in words a person can read in the transcript.
/// Never carries a credential: `message` is the service's own text or a
/// description made here.
public enum ModelProviderError: Error, Equatable, Sendable {
    /// No key is saved, or no address for a provider that needs one.
    case notConfigured(String)
    /// The service refused the request: its HTTP status, its error type
    /// and its message.
    case rejected(status: Int, type: String?, message: String)
    /// The service reported an error after the stream had begun.
    case streamFailed(type: String?, message: String)
    /// The answer wasn't in the documented format.
    case malformed(String)
    /// The connection ended before the service said the answer was done.
    case interrupted

    /// What the transcript shows.
    public var text: String {
        switch self {
        case .notConfigured(let message): message
        case .rejected(let status, let type, let message):
            switch status {
            case 401: "The model service did not accept the API key. Check it in This iPhone's settings. (\(Self.detail(type, message)))"
            case 403: "The API key is not allowed to use this model. (\(Self.detail(type, message)))"
            case 404: "The model service does not know this model or address. (\(Self.detail(type, message)))"
            case 429: "The model service is rate limiting this key. Try again in a moment. (\(Self.detail(type, message)))"
            case 500...: "The model service had a problem (HTTP \(status)). Try again in a moment. (\(Self.detail(type, message)))"
            default: "The model service refused the request (HTTP \(status)): \(Self.detail(type, message))"
            }
        case .streamFailed(let type, let message): "The model service stopped answering: \(Self.detail(type, message))"
        case .malformed(let message): "The model service answered in a form this app can't read: \(message)"
        case .interrupted: "The connection to the model service ended before the answer was complete."
        }
    }

    /// A stable word for the failure's kind (the transcript's `error.code`).
    public var code: String {
        switch self {
        case .notConfigured: "not_configured"
        case .rejected(let status, _, _):
            switch status {
            case 401, 403: "authentication"
            case 429: "rate_limit"
            case 500...: "provider_unavailable"
            default: "invalid_request"
            }
        case .streamFailed: "provider_unavailable"
        case .malformed: "invalid_response"
        case .interrupted: "connection"
        }
    }

    private static func detail(_ type: String?, _ message: String) -> String {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let type, !type.isEmpty else { return message.isEmpty ? "no details" : message }
        return message.isEmpty ? type : "\(type): \(message)"
    }
}
