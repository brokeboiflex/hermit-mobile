import Foundation
import HappyWire

/// Any endpoint that speaks OpenAI's Chat Completions: OpenAI itself, a
/// gateway, or a model server on the person's own computer reached over
/// their private network. As OpenAI's reference documents it
/// (`POST /chat/completions`, `GET /models`; read 2026-11-29):
///
/// - `stream: true` answers server-sent events whose `data` is a chunk:
///   `choices[0].delta.content` grows the text, `delta.tool_calls[]` grows
///   each call by its `index` (`id`, `type` and `function.name` only on a
///   call's first piece, `function.arguments` in pieces), and
///   `finish_reason` says how it ended. The last frame is the literal
///   `data: [DONE]`. A frame holding an `error` object is a failure after
///   the stream began. With `stream_options.include_usage` a last chunk
///   with no choices carries `usage`.
/// - A tool's result goes back as a `tool` message naming `tool_call_id`.
/// - The key, when there is one, goes in `Authorization: Bearer`.
///
/// `baseURL` is the API's root, version included, as OpenAI's own clients
/// take it: `https://api.openai.com/v1`, `http://192.168.1.20:8000/v1`.
public struct ChatCompletionsProvider: ModelProvider {
    let http: any ModelHTTP
    let baseURL: String
    /// Nil for a server that asks for none.
    let key: String?

    public init(http: any ModelHTTP, baseURL: String, key: String?) {
        self.http = http
        self.baseURL = baseURL
        self.key = key
    }

    private func headers(accept: String) -> [String: String] {
        var headers = ["content-type": "application/json", "accept": accept]
        if let key, !key.isEmpty { headers["Authorization"] = "Bearer \(key)" }
        return headers
    }

    public func models() async throws -> [ModelDescription] {
        guard let url = ProviderURL.join(baseURL, "models") else { throw ModelProviderError.notConfigured("Set the server's address in This iPhone's settings.") }
        let response = try await http.send(HTTPRequest(method: "GET", url: url, headers: headers(accept: "application/json")))
        guard response.status == 200 else { throw Self.rejection(status: response.status, body: response.body) }
        guard let list = try? JSONValue.decode(response.body), let data = list["data"]?.arrayValue else {
            throw ModelProviderError.malformed("the model list has no data")
        }
        return data.compactMap { model in
            model["id"]?.stringValue.map { ModelDescription(id: $0, name: $0) }
        }
    }

    public func respond(to request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error> {
        let http = http, baseURL = baseURL, headers = headers(accept: "text/event-stream")
        return AsyncThrowingStream { continuation in
            let work = Task {
                do {
                    guard let url = ProviderURL.join(baseURL, "chat/completions") else { throw ModelProviderError.notConfigured("Set the server's address in This iPhone's settings.") }
                    let body = try ProviderJSON.encode(Self.body(for: request))
                    let response = try await http.stream(HTTPRequest(method: "POST", url: url, headers: headers, body: body))
                    guard response.status == 200 else { throw Self.rejection(status: response.status, body: await response.collected()) }
                    var parser = ServerSentEventParser()
                    var reader = ChatCompletionsStreamReader()
                    for try await bytes in response.body {
                        for frame in parser.append(bytes) {
                            for event in try reader.take(frame.data) { continuation.yield(event) }
                        }
                    }
                    for frame in ProviderJSON.lastFrames(&parser) {
                        for event in (try? reader.take(frame.data)) ?? [] { continuation.yield(event) }
                    }
                    for event in try reader.end() { continuation.yield(event) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Task.isCancelled ? CancellationError() : error)
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    /// The request body. No output limit is sent: `max_tokens` and
    /// `max_completion_tokens` are each refused by some servers, and every
    /// server has its own default.
    static func body(for request: ModelRequest) -> JSONValue {
        var messages: [JSONValue] = []
        if !request.instructions.isEmpty {
            messages.append(.object(["role": .string("system"), "content": .string(request.instructions)]))
        }
        for turn in request.turns {
            switch turn {
            case .user(let text):
                messages.append(.object(["role": .string("user"), "content": .string(text)]))
            case .assistant(let text, let calls):
                // An answer that said nothing and called nothing is no message.
                guard !text.isEmpty || !calls.isEmpty else { continue }
                var message: [String: JSONValue] = ["role": .string("assistant")]
                if !text.isEmpty { message["content"] = .string(text) }
                if !calls.isEmpty {
                    message["tool_calls"] = .array(calls.map { call in
                        .object([
                            "id": .string(call.id), "type": .string("function"),
                            // Arguments travel as a JSON-encoded string.
                            "function": .object(["name": .string(call.name), "arguments": .string(Self.text(call.arguments))]),
                        ])
                    })
                }
                messages.append(.object(message))
            case .toolResults(let results):
                for result in results {
                    messages.append(.object(["role": .string("tool"), "tool_call_id": .string(result.callId), "content": .string(result.output)]))
                }
            }
        }
        var body: [String: JSONValue] = [
            "model": .string(request.model),
            "messages": .array(messages),
            "stream": .bool(true),
            "stream_options": .object(["include_usage": .bool(true)]),
        ]
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map { tool in
                .object(["type": .string("function"), "function": .object([
                    "name": .string(tool.name), "description": .string(tool.description), "parameters": tool.parameters,
                ])])
            })
        }
        return .object(body)
    }

    private static func text(_ arguments: JSONValue) -> String {
        (try? ProviderJSON.encode(arguments)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// `{"error":{"message","type","code"}}`, or whatever came instead.
    static func rejection(status: Int, body: Data) -> ModelProviderError {
        let error = (try? JSONValue.decode(body))?["error"]
        let message = error?["message"]?.stringValue ?? error?.stringValue ?? ProviderJSON.excerpt(body)
        return .rejected(status: status, type: error?["type"]?.stringValue ?? error?["code"]?.stringValue, message: message)
    }
}

/// Reads a Chat Completions stream, one frame's `data` at a time.
struct ChatCompletionsStreamReader {
    private struct Call {
        var id: String?
        var name = ""
        var arguments = ""
    }

    private var calls: [Int: Call] = [:]
    private var finish: String?
    private var done = false

    /// The events one frame's `data` makes. Throws for an `error` frame
    /// and for a frame that isn't a chunk.
    mutating func take(_ data: String) throws -> [ModelEvent] {
        guard !done else { return [] }
        // The completion marker: literal text, not JSON.
        if data.trimmingCharacters(in: .whitespaces) == "[DONE]" {
            done = true
            return []
        }
        guard let chunk = try? JSONValue.decode(Data(data.utf8)), chunk.objectValue != nil else {
            throw ModelProviderError.malformed("a stream frame is not a JSON object")
        }
        if let error = chunk["error"], error != .null {
            throw ModelProviderError.streamFailed(type: error["type"]?.stringValue ?? error["code"]?.stringValue,
                                                  message: error["message"]?.stringValue ?? error.stringValue ?? "")
        }
        var events: [ModelEvent] = []
        if let usage = chunk["usage"], let input = usage["prompt_tokens"]?.numberValue, let output = usage["completion_tokens"]?.numberValue {
            events.append(.usage(input: Int(input), output: Int(output)))
        }
        // One answer is asked for; a gateway's chunk may have no choices.
        guard let choice = chunk["choices"]?.arrayValue?.first(where: { ($0["index"]?.numberValue ?? 0) == 0 }) else { return events }
        if let text = choice["delta"]?["content"]?.stringValue, !text.isEmpty { events.append(.text(text)) }
        for update in choice["delta"]?["tool_calls"]?.arrayValue ?? [] {
            guard let index = update["index"]?.numberValue.flatMap(Int.init(exactly:)) else {
                throw ModelProviderError.malformed("a tool call piece has no index")
            }
            var call = calls[index] ?? Call()
            if let id = update["id"]?.stringValue, !id.isEmpty { call.id = id }
            // The name comes on a call's first piece only.
            if call.name.isEmpty, let name = update["function"]?["name"]?.stringValue { call.name = name }
            if let piece = update["function"]?["arguments"]?.stringValue { call.arguments += piece }
            calls[index] = call
        }
        if let reason = choice["finish_reason"]?.stringValue { finish = reason }
        return events
    }

    /// The stream closed: the calls, whole, then how it ended. Throws when
    /// it closed before any `finish_reason` came.
    mutating func end() throws -> [ModelEvent] {
        guard let finish else { throw ModelProviderError.interrupted }
        var events: [ModelEvent] = []
        for index in calls.keys.sorted() {
            guard let call = calls[index] else { continue }
            guard let id = call.id, !call.name.isEmpty else {
                throw ModelProviderError.malformed("a tool call has no id or name")
            }
            let arguments = call.arguments.isEmpty ? JSONValue.object([:]) : try? JSONValue.decode(Data(call.arguments.utf8))
            guard let arguments, arguments.objectValue != nil else {
                // Cut off by the output limit mid-call: the call is dropped and the limit reported.
                if finish == "length" { continue }
                throw ModelProviderError.malformed("the arguments of \(call.name) are not a JSON object")
            }
            events.append(.toolCall(ModelToolCall(id: id, name: call.name, arguments: arguments)))
        }
        calls = [:]
        events.append(.finished(Self.stop(finish)))
        return events
    }

    static func stop(_ reason: String) -> ModelStop {
        switch reason {
        case "stop": .endTurn
        case "tool_calls": .toolUse
        case "length": .maxTokens
        case "content_filter": .refusal
        default: .other(reason)
        }
    }
}
