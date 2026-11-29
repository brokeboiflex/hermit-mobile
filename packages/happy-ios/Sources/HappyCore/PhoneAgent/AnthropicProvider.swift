import Foundation
import HappyWire

/// Anthropic's Messages API with streaming and tool use, as documented at
/// platform.claude.com ("Streaming messages", "Handle tool calls",
/// "List Models", "API overview"; read 2026-11-29):
///
/// - `POST {base}/v1/messages` with `stream: true` answers server-sent
///   events: `message_start`, then per content block `content_block_start`,
///   `content_block_delta` (`text_delta`, `input_json_delta`) and
///   `content_block_stop`, then `message_delta` (the `stop_reason`, usage)
///   and `message_stop`; `ping` and unknown events are skipped, `error`
///   ends the answer.
/// - The key goes in `Authorization: Bearer`, the version in
///   `anthropic-version`. Version 2026-10-21 refuses `temperature`,
///   `top_p` and `top_k`, so none is sent.
/// - `GET {base}/v1/models` pages with `after_id` while `has_more`.
public struct AnthropicProvider: ModelProvider {
    public static let defaultBaseURL = "https://api.anthropic.com"
    public static let version = "2026-10-21"

    let http: any ModelHTTP
    let baseURL: String
    let key: String

    public init(http: any ModelHTTP, baseURL: String = AnthropicProvider.defaultBaseURL, key: String) {
        self.http = http
        self.baseURL = baseURL
        self.key = key
    }

    private func headers(accept: String) -> [String: String] {
        ["Authorization": "Bearer \(key)", "anthropic-version": Self.version, "content-type": "application/json", "accept": accept]
    }

    public func models() async throws -> [ModelDescription] {
        var found: [ModelDescription] = []
        var after: String?
        // A catalog that never ends is not read forever.
        for _ in 0..<20 {
            var query = "limit=1000"
            if let after { query += "&after_id=\(ProviderURL.escape(after))" }
            guard let url = ProviderURL.join(baseURL, "v1/models", query: query) else { throw ModelProviderError.notConfigured("The Anthropic address is not a web address.") }
            let response = try await http.send(HTTPRequest(method: "GET", url: url, headers: headers(accept: "application/json")))
            guard response.status == 200 else { throw Self.rejection(status: response.status, body: response.body) }
            guard let page = try? JSONValue.decode(response.body), let data = page["data"]?.arrayValue else {
                throw ModelProviderError.malformed("the model list has no data")
            }
            for model in data {
                guard let id = model["id"]?.stringValue else { continue }
                // One no longer served can't be chosen.
                if model["lifecycle"]?.stringValue == "retired" { continue }
                found.append(ModelDescription(id: id, name: model["display_name"]?.stringValue ?? id,
                                              contextWindow: model["max_input_tokens"]?.numberValue.flatMap { $0 > 0 ? Int($0) : nil }))
            }
            guard page["has_more"]?.boolValue == true, let last = page["last_id"]?.stringValue else { break }
            after = last
        }
        return found
    }

    public func respond(to request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error> {
        let http = http, baseURL = baseURL, headers = headers(accept: "text/event-stream")
        return AsyncThrowingStream { continuation in
            let work = Task {
                do {
                    guard let url = ProviderURL.join(baseURL, "v1/messages") else { throw ModelProviderError.notConfigured("The Anthropic address is not a web address.") }
                    let body = try ProviderJSON.encode(Self.body(for: request))
                    let response = try await http.stream(HTTPRequest(method: "POST", url: url, headers: headers, body: body))
                    guard response.status == 200 else { throw Self.rejection(status: response.status, body: await response.collected()) }
                    var parser = ServerSentEventParser()
                    var reader = AnthropicStreamReader()
                    for try await bytes in response.body {
                        for frame in parser.append(bytes) {
                            for event in try reader.take(frame.data) { continuation.yield(event) }
                        }
                    }
                    for frame in ProviderJSON.lastFrames(&parser) {
                        // A last event cut mid-line is a stream cut off, which `end` says.
                        for event in (try? reader.take(frame.data)) ?? [] { continuation.yield(event) }
                    }
                    try reader.end()
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Task.isCancelled ? CancellationError() : error)
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    /// The request body: the instructions as `system`, each turn as a
    /// message of content blocks, each tool with its `input_schema`.
    static func body(for request: ModelRequest) -> JSONValue {
        var body: [String: JSONValue] = [
            "model": .string(request.model),
            "max_tokens": .number(Double(request.maxOutputTokens)),
            "stream": .bool(true),
            "messages": .array(request.turns.compactMap(message)),
        ]
        if !request.instructions.isEmpty { body["system"] = .string(request.instructions) }
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map { tool in
                .object(["name": .string(tool.name), "description": .string(tool.description), "input_schema": tool.parameters])
            })
        }
        return .object(body)
    }

    /// One turn as a message; nil for an answer that said nothing and
    /// called nothing, which the API would refuse as an empty message.
    private static func message(_ turn: ModelTurn) -> JSONValue? {
        switch turn {
        case .user(let text):
            return .object(["role": .string("user"), "content": .array([.object(["type": .string("text"), "text": .string(text)])])])
        case .assistant(let text, let calls):
            var content: [JSONValue] = []
            // An empty text block is refused.
            if !text.isEmpty { content.append(.object(["type": .string("text"), "text": .string(text)])) }
            for call in calls {
                content.append(.object(["type": .string("tool_use"), "id": .string(call.id), "name": .string(call.name), "input": call.arguments]))
            }
            guard !content.isEmpty else { return nil }
            return .object(["role": .string("assistant"), "content": .array(content)])
        case .toolResults(let results):
            guard !results.isEmpty else { return nil }
            return .object(["role": .string("user"), "content": .array(results.map { result in
                var block: [String: JSONValue] = ["type": .string("tool_result"), "tool_use_id": .string(result.callId), "content": .string(result.output)]
                if result.isError { block["is_error"] = .bool(true) }
                return .object(block)
            })])
        }
    }

    /// `{"type":"error","error":{"type","message"}}`, or whatever came instead.
    static func rejection(status: Int, body: Data) -> ModelProviderError {
        let value = try? JSONValue.decode(body)
        let error = value?["error"]
        let message = error?["message"]?.stringValue ?? ProviderJSON.excerpt(body)
        return .rejected(status: status, type: error?["type"]?.stringValue, message: message)
    }
}

/// Reads the Messages API's stream, one event's `data` at a time.
struct AnthropicStreamReader {
    private enum Block {
        case text
        case tool(id: String, name: String, json: String)
        /// Thinking, server tools and kinds this client doesn't know.
        case other
    }

    private var blocks: [Int: Block] = [:]
    private var input = 0
    private var output = 0
    private var stop: ModelStop?
    private var ended = false

    /// The events one frame's `data` makes. Throws for the service's own
    /// `error` event and for a frame that isn't in the documented form.
    mutating func take(_ data: String) throws -> [ModelEvent] {
        guard !ended else { return [] }
        guard let value = try? JSONValue.decode(Data(data.utf8)), let type = value["type"]?.stringValue else {
            throw ModelProviderError.malformed("a stream event is not a JSON object with a type")
        }
        switch type {
        case "message_start":
            if let tokens = value["message"]?["usage"]?["input_tokens"]?.numberValue { input = Int(tokens) }
            if let tokens = value["message"]?["usage"]?["output_tokens"]?.numberValue { output = Int(tokens) }
            return [.usage(input: input, output: output)]
        case "content_block_start":
            guard let index = value["index"]?.numberValue.flatMap(Int.init(exactly:)), let block = value["content_block"] else {
                throw ModelProviderError.malformed("content_block_start has no index or block")
            }
            switch block["type"]?.stringValue {
            case "text":
                blocks[index] = .text
                if let text = block["text"]?.stringValue, !text.isEmpty { return [.text(text)] }
            case "tool_use":
                guard let id = block["id"]?.stringValue, let name = block["name"]?.stringValue else {
                    throw ModelProviderError.malformed("a tool_use block has no id or name")
                }
                blocks[index] = .tool(id: id, name: name, json: "")
            default:
                blocks[index] = .other
            }
            return []
        case "content_block_delta":
            guard let index = value["index"]?.numberValue.flatMap(Int.init(exactly:)), let delta = value["delta"] else {
                throw ModelProviderError.malformed("content_block_delta has no index or delta")
            }
            switch delta["type"]?.stringValue {
            case "text_delta":
                guard case .text? = blocks[index], let text = delta["text"]?.stringValue else { return [] }
                return text.isEmpty ? [] : [.text(text)]
            case "input_json_delta":
                guard case .tool(let id, let name, let json)? = blocks[index], let piece = delta["partial_json"]?.stringValue else { return [] }
                blocks[index] = .tool(id: id, name: name, json: json + piece)
                return []
            default:
                return []
            }
        case "content_block_stop":
            guard let index = value["index"]?.numberValue.flatMap(Int.init(exactly:)) else {
                throw ModelProviderError.malformed("content_block_stop has no index")
            }
            guard case .tool(let id, let name, let json)? = blocks.removeValue(forKey: index) else { return [] }
            // A call with no arguments streams no JSON at all.
            let arguments = json.isEmpty ? JSONValue.object([:]) : try? JSONValue.decode(Data(json.utf8))
            guard let arguments, arguments.objectValue != nil else {
                throw ModelProviderError.malformed("the arguments of \(name) are not a JSON object")
            }
            return [.toolCall(ModelToolCall(id: id, name: name, arguments: arguments))]
        case "message_delta":
            if let reason = value["delta"]?["stop_reason"]?.stringValue { stop = Self.stop(reason) }
            if let tokens = value["usage"]?["input_tokens"]?.numberValue { input = Int(tokens) }
            guard let tokens = value["usage"]?["output_tokens"]?.numberValue else { return [] }
            output = Int(tokens)
            return [.usage(input: input, output: output)]
        case "message_stop":
            ended = true
            return [.finished(stop ?? .other("none"))]
        case "error":
            throw ModelProviderError.streamFailed(type: value["error"]?["type"]?.stringValue, message: value["error"]?["message"]?.stringValue ?? "")
        default:
            // `ping`, and event types added since: skipped, as the versioning policy asks.
            return []
        }
    }

    /// The stream closed: an answer that never reached `message_stop` was cut off.
    func end() throws {
        if !ended { throw ModelProviderError.interrupted }
    }

    static func stop(_ reason: String) -> ModelStop {
        switch reason {
        case "end_turn", "stop_sequence": .endTurn
        case "tool_use": .toolUse
        case "max_tokens": .maxTokens
        case "refusal": .refusal
        default: .other(reason)
        }
    }
}

/// What both providers do with addresses and JSON.
enum ProviderURL {
    /// `base` and `path` as one address, whatever slashes `base` ends in.
    /// Nil unless the result is http or https with a host.
    static func join(_ base: String, _ path: String, query: String? = nil) -> URL? {
        var text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty else { return nil }
        text += "/" + path
        if let query { text += "?" + query }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func escape(_ component: String) -> String {
        component.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? component
    }
}

enum ProviderJSON {
    static func encode(_ value: JSONValue) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        return try encoder.encode(value)
    }

    /// The stream closed: the event it was in the middle of, when the
    /// blank line that ends an event never came (a gateway may close
    /// straight after the last one).
    static func lastFrames(_ parser: inout ServerSentEventParser) -> [ServerSentEvent] {
        parser.append(Data("\n\n".utf8))
    }

    /// The start of a body that wasn't the JSON expected, for an error's text.
    static func excerpt(_ body: Data, limit: Int = 200) -> String {
        let text = String(decoding: body.prefix(limit), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "no details" : text
    }
}
