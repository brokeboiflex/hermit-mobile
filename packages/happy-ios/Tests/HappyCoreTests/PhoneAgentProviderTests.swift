import Foundation
import XCTest
@testable import HappyCore
import HappyWire

/// Scripted answers for a provider's requests; records what was asked.
final class ScriptedModelHTTP: ModelHTTP, @unchecked Sendable {
    struct Answer {
        var status = 200
        var headers: [String: String] = [:]
        var chunks: [Data] = []
        /// Left open after its chunks until the reader goes away, or `release`.
        var hangs = false
        var error: Error?
    }

    private let lock = NSLock()
    private var answers: [Answer] = []
    private(set) var requests: [HTTPRequest] = []
    private var held: [AsyncThrowingStream<Data, Error>.Continuation] = []

    /// Ends every answer left open.
    func release() {
        let open = lock.withLock { defer { held = [] }; return held }
        for continuation in open { continuation.finish() }
    }

    func queue(_ answer: Answer) { lock.withLock { answers.append(answer) } }
    func queue(status: Int = 200, headers: [String: String] = [:], body: String) { queue(Answer(status: status, headers: headers, chunks: [Data(body.utf8)])) }

    var asked: [HTTPRequest] { lock.withLock { requests } }

    private func next(_ request: HTTPRequest) throws -> Answer {
        try lock.withLock {
            requests.append(request)
            guard !answers.isEmpty else { throw URLError(.cannotConnectToHost) }
            return answers.removeFirst()
        }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let answer = try next(request)
        if let error = answer.error { throw error }
        return HTTPResponse(status: answer.status, body: answer.chunks.reduce(Data(), +), headers: answer.headers)
    }

    func stream(_ request: HTTPRequest) async throws -> ModelHTTPStream {
        let answer = try next(request)
        if let error = answer.error { throw error }
        let (body, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        for chunk in answer.chunks { continuation.yield(chunk) }
        if answer.hangs { lock.withLock { held.append(continuation) } } else { continuation.finish() }
        return ModelHTTPStream(status: answer.status, headers: answer.headers, body: body)
    }
}

/// Both providers' stream readers, request bodies and model lists, against
/// streams in each service's documented format. The fixtures in
/// `Fixtures/PhoneAgent` were never a real request's answer:
///
/// - `anthropic-basic.sse`, `anthropic-tool-use.sse`: the two responses in
///   Anthropic's "Streaming messages" guide ("Basic streaming request",
///   "Streaming request with tool use"), verbatim as read on 2026-11-29;
///   `anthropic-error.sse` is the first's start and the guide's error event.
/// - `chat-completions-basic.sse`: the "Streaming" example response of
///   OpenAI's `POST /chat/completions` reference, verbatim, comment included.
/// - `chat-completions-tool-calls.sse`: written to that reference's chunk
///   schema and the function-calling guide's account of streamed
///   `tool_calls` (a call's `id`, `type` and name on its first piece only,
///   its arguments in pieces, a last usage chunk with no choices).
final class PhoneAgentProviderTests: XCTestCase {
    private func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "sse", subdirectory: "Fixtures/PhoneAgent"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func collect(_ stream: AsyncThrowingStream<ModelEvent, Error>) async throws -> [ModelEvent] {
        var events: [ModelEvent] = []
        for try await event in stream { events.append(event) }
        return events
    }

    private let request = ModelRequest(
        model: "claude-opus-5-5", instructions: "Be brief.",
        turns: [
            .user("What is the weather in SF?"),
            .assistant(text: "Checking.", calls: [ModelToolCall(id: "c1", name: "get_weather", arguments: .object(["location": .string("San Francisco, CA")]))]),
            .toolResults([ModelToolResult(callId: "c1", output: "15 degrees", isError: false), ModelToolResult(callId: "c2", output: "no such city", isError: true)]),
            .assistant(text: "", calls: []),
            .user("Thanks."),
        ],
        tools: [ModelToolDescription(name: "get_weather", description: "Get the weather", parameters: ToolSchema.object(["location": ToolSchema.string("City")], required: ["location"]))],
        maxOutputTokens: 1024
    )

    // MARK: Anthropic

    func testAnthropicReadsTheDocumentedBasicStream() async throws {
        let http = ScriptedModelHTTP()
        http.queue(body: try fixture("anthropic-basic"))
        let events = try await collect(AnthropicProvider(http: http, key: "test-key").respond(to: request))
        XCTAssertEqual(events, [.usage(input: 25, output: 1), .text("Hello"), .text("!"), .usage(input: 25, output: 15), .finished(.endTurn)])
    }

    func testAnthropicAssemblesAToolCallFromItsJSONPieces() async throws {
        let http = ScriptedModelHTTP()
        http.queue(body: try fixture("anthropic-tool-use"))
        let events = try await collect(AnthropicProvider(http: http, key: "test-key").respond(to: request))
        let text = events.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined()
        XCTAssertEqual(text, "Okay, let's check the weather for San Francisco, CA:")
        let calls = events.compactMap { if case .toolCall(let call) = $0 { call } else { nil } }
        XCTAssertEqual(calls, [ModelToolCall(id: "toolu_01T1x1fJ34qAmk2tNTrN7Up6", name: "get_weather", arguments: .object(["location": .string("San Francisco, CA")]))])
        XCTAssertEqual(events.last, .finished(.toolUse))
        XCTAssertTrue(events.contains(.usage(input: 472, output: 89)))
    }

    /// Whatever the network's chunking, the same events come out.
    func testAnthropicStreamSplitAnywhereReadsTheSame() async throws {
        let whole = Data(try fixture("anthropic-tool-use").utf8)
        let http = ScriptedModelHTTP()
        http.queue(.init(chunks: stride(from: 0, to: whole.count, by: 7).map { whole.subdata(in: $0..<min($0 + 7, whole.count)) }))
        http.queue(.init(chunks: [whole]))
        let provider = AnthropicProvider(http: http, key: "test-key")
        let split = try await collect(provider.respond(to: request))
        let once = try await collect(provider.respond(to: request))
        func joined(_ events: [ModelEvent]) -> [ModelEvent] {
            // Text pieces may be cut differently; what they say may not.
            let text = events.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined()
            return [.text(text)] + events.filter { if case .text = $0 { false } else { true } }
        }
        XCTAssertEqual(joined(split), joined(once))
    }

    func testAnthropicErrorEventEndsTheAnswerAsAFailure() async throws {
        let http = ScriptedModelHTTP()
        http.queue(body: try fixture("anthropic-error"))
        var seen: [ModelEvent] = []
        do {
            for try await event in AnthropicProvider(http: http, key: "test-key").respond(to: request) { seen.append(event) }
            XCTFail("the stream should fail")
        } catch {
            XCTAssertEqual(error as? ModelProviderError, .streamFailed(type: "overloaded_error", message: "Overloaded"))
        }
        XCTAssertEqual(seen, [.usage(input: 25, output: 1), .text("Hello")])
    }

    func testAnthropicStreamCutBeforeMessageStopIsInterrupted() async throws {
        let whole = try fixture("anthropic-basic")
        let cut = try XCTUnwrap(whole.range(of: "event: message_delta")).lowerBound
        let http = ScriptedModelHTTP()
        http.queue(body: String(whole[..<cut]))
        do {
            _ = try await collect(AnthropicProvider(http: http, key: "test-key").respond(to: request))
            XCTFail("the stream should fail")
        } catch {
            XCTAssertEqual(error as? ModelProviderError, .interrupted)
        }
    }

    func testAnthropicUnknownEventsAndBlocksAreSkipped() throws {
        var reader = AnthropicStreamReader()
        XCTAssertEqual(try reader.take(#"{"type":"ping"}"#), [])
        XCTAssertEqual(try reader.take(#"{"type":"some_future_event","x":1}"#), [])
        XCTAssertEqual(try reader.take(#"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#), [])
        XCTAssertEqual(try reader.take(#"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hm"}}"#), [])
        XCTAssertEqual(try reader.take(#"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"abc"}}"#), [])
        XCTAssertEqual(try reader.take(#"{"type":"content_block_stop","index":0}"#), [])
        // A call with no arguments streams no JSON.
        XCTAssertEqual(try reader.take(#"{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"t1","name":"list_files","input":{}}}"#), [])
        XCTAssertEqual(try reader.take(#"{"type":"content_block_stop","index":1}"#), [.toolCall(ModelToolCall(id: "t1", name: "list_files", arguments: .object([:])))])
        XCTAssertEqual(try reader.take(#"{"type":"message_delta","delta":{"stop_reason":"refusal","stop_sequence":null},"usage":{"output_tokens":3}}"#), [.usage(input: 0, output: 3)])
        XCTAssertEqual(try reader.take(#"{"type":"message_stop"}"#), [.finished(.refusal)])
        XCTAssertNoThrow(try reader.end())
        var unread = AnthropicStreamReader()
        XCTAssertThrowsError(try unread.take("not json")) { XCTAssertNotNil($0 as? ModelProviderError) }
        XCTAssertThrowsError(try unread.end()) { XCTAssertEqual($0 as? ModelProviderError, .interrupted) }
    }

    func testAnthropicRequestIsTheDocumentedShape() async throws {
        let http = ScriptedModelHTTP()
        http.queue(body: try fixture("anthropic-basic"))
        _ = try await collect(AnthropicProvider(http: http, baseURL: "http://127.0.0.1:8765/", key: "test-key").respond(to: request))
        let sent = try XCTUnwrap(http.asked.first)
        XCTAssertEqual(sent.method, "POST")
        XCTAssertEqual(sent.url.absoluteString, "http://127.0.0.1:8765/v1/messages")
        XCTAssertEqual(sent.headers["Authorization"], "Bearer test-key")
        XCTAssertEqual(sent.headers["anthropic-version"], "2026-10-21")
        XCTAssertEqual(sent.headers["content-type"], "application/json")
        let body = try JSONValue.decode(try XCTUnwrap(sent.body))
        XCTAssertEqual(body["model"], .string("claude-opus-5-5"))
        XCTAssertEqual(body["max_tokens"], .number(1024))
        XCTAssertEqual(body["stream"], .bool(true))
        XCTAssertEqual(body["system"], .string("Be brief."))
        // Version 2026-10-21 refuses sampling parameters.
        for key in ["temperature", "top_p", "top_k"] { XCTAssertNil(body[key]) }
        XCTAssertEqual(body["tools"]?.arrayValue?.first?["name"], .string("get_weather"))
        XCTAssertEqual(body["tools"]?.arrayValue?.first?["input_schema"]?["type"], .string("object"))
        let messages = try XCTUnwrap(body["messages"]?.arrayValue)
        // The empty answer is no message.
        XCTAssertEqual(messages.map { $0["role"]?.stringValue }, ["user", "assistant", "user", "user"])
        XCTAssertEqual(messages[1]["content"], .array([
            .object(["type": .string("text"), "text": .string("Checking.")]),
            .object(["type": .string("tool_use"), "id": .string("c1"), "name": .string("get_weather"), "input": .object(["location": .string("San Francisco, CA")])]),
        ]))
        XCTAssertEqual(messages[2]["content"], .array([
            .object(["type": .string("tool_result"), "tool_use_id": .string("c1"), "content": .string("15 degrees")]),
            .object(["type": .string("tool_result"), "tool_use_id": .string("c2"), "content": .string("no such city"), "is_error": .bool(true)]),
        ]))
    }

    func testAnthropicRefusalIsItsTypeAndMessageNeverTheKey() async throws {
        let http = ScriptedModelHTTP()
        http.queue(status: 401, body: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"},"request_id":"req_011CSHoEeqs5C35K2UUqR7Fy"}"#)
        do {
            _ = try await collect(AnthropicProvider(http: http, key: "sk-secret-value").respond(to: request))
            XCTFail("the request should fail")
        } catch let error as ModelProviderError {
            XCTAssertEqual(error, .rejected(status: 401, type: "authentication_error", message: "invalid x-api-key"))
            XCTAssertEqual(error.code, "authentication")
            XCTAssertFalse(error.text.contains("sk-secret-value"))
        }
    }

    func testAnthropicModelsFollowPagesAndLeaveRetiredOut() async throws {
        let http = ScriptedModelHTTP()
        http.queue(body: #"{"data":[{"type":"model","id":"claude-opus-5-5","display_name":"Claude Opus 5.5","lifecycle":"active","max_input_tokens":1000000,"max_tokens":128000,"created_at":"2026-09-21T00:00:00Z"}],"first_id":"claude-opus-5-5","has_more":true,"last_id":"claude-opus-5-5"}"#)
        http.queue(body: #"{"data":[{"type":"model","id":"claude-old","display_name":"Claude Old","lifecycle":"retired","max_input_tokens":0},{"type":"model","id":"claude-haiku-5-5","display_name":"Claude Haiku 5.5","lifecycle":"deprecated","max_input_tokens":0}],"first_id":"claude-old","has_more":false,"last_id":"claude-haiku-5-5"}"#)
        let models = try await AnthropicProvider(http: http, key: "test-key").models()
        XCTAssertEqual(models, [
            ModelDescription(id: "claude-opus-5-5", name: "Claude Opus 5.5", contextWindow: 1_000_000),
            ModelDescription(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", contextWindow: nil),
        ])
        XCTAssertEqual(http.asked.map(\.url.absoluteString), ["https://api.anthropic.com/v1/models?limit=1000", "https://api.anthropic.com/v1/models?limit=1000&after_id=claude-opus-5-5"])
        XCTAssertEqual(http.asked.first?.method, "GET")
    }

    // MARK: Chat Completions

    func testChatCompletionsReadsTheDocumentedBasicStream() async throws {
        let http = ScriptedModelHTTP()
        http.queue(body: try fixture("chat-completions-basic"))
        let events = try await collect(ChatCompletionsProvider(http: http, baseURL: "http://gpu.local:8000/v1", key: nil).respond(to: request))
        XCTAssertEqual(events, [.text("Hello"), .finished(.endTurn)])
    }

    func testChatCompletionsAssemblesParallelToolCallsByIndex() async throws {
        let http = ScriptedModelHTTP()
        http.queue(body: try fixture("chat-completions-tool-calls"))
        let events = try await collect(ChatCompletionsProvider(http: http, baseURL: "http://gpu.local:8000/v1", key: nil).respond(to: request))
        XCTAssertEqual(events, [
            .text("Checking."),
            .usage(input: 82, output: 17),
            .toolCall(ModelToolCall(id: "call_abc123", name: "get_current_weather", arguments: .object(["location": .string("Boston, MA")]))),
            .toolCall(ModelToolCall(id: "call_def456", name: "get_time", arguments: .object([:]))),
            .finished(.toolUse),
        ])
    }

    func testChatCompletionsStreamWithoutDoneStillEndsAndOneWithoutFinishIsInterrupted() throws {
        var reader = ChatCompletionsStreamReader()
        XCTAssertEqual(try reader.take(#"{"choices":[{"index":0,"delta":{"content":"Hi"},"finish_reason":null}]}"#), [.text("Hi")])
        XCTAssertThrowsError(try reader.end()) { XCTAssertEqual($0 as? ModelProviderError, .interrupted) }
        // A gateway's chunk may have no choices or no delta.
        XCTAssertEqual(try reader.take(#"{"object":"chat.completion.chunk"}"#), [])
        XCTAssertEqual(try reader.take(#"{"choices":[{"index":0,"finish_reason":"length"}]}"#), [])
        XCTAssertEqual(try reader.end(), [.finished(.maxTokens)])
    }

    func testChatCompletionsErrorFrameAndCutArguments() throws {
        var failing = ChatCompletionsStreamReader()
        XCTAssertThrowsError(try failing.take(#"{"error":{"message":"The server had an error","type":"server_error","code":null}}"#)) {
            XCTAssertEqual($0 as? ModelProviderError, .streamFailed(type: "server_error", message: "The server had an error"))
        }
        // Arguments cut off by the output limit: the call is dropped, the limit reported.
        var cut = ChatCompletionsStreamReader()
        _ = try cut.take(#"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"write_file","arguments":"{\"path\":\"a"}}]},"finish_reason":"length"}]}"#)
        XCTAssertEqual(try cut.end(), [.finished(.maxTokens)])
        // Cut off any other way, they are malformed.
        var broken = ChatCompletionsStreamReader()
        _ = try broken.take(#"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"write_file","arguments":"{\"path\":\"a"}}]},"finish_reason":"tool_calls"}]}"#)
        XCTAssertThrowsError(try broken.end())
    }

    func testChatCompletionsRequestIsTheDocumentedShape() async throws {
        let http = ScriptedModelHTTP()
        http.queue(body: try fixture("chat-completions-basic"))
        http.queue(body: try fixture("chat-completions-basic"))
        _ = try await collect(ChatCompletionsProvider(http: http, baseURL: "http://gpu.local:8000/v1/", key: "local-key").respond(to: request))
        _ = try await collect(ChatCompletionsProvider(http: http, baseURL: "http://gpu.local:8000/v1", key: nil).respond(to: request))
        let sent = try XCTUnwrap(http.asked.first)
        XCTAssertEqual(sent.url.absoluteString, "http://gpu.local:8000/v1/chat/completions")
        XCTAssertEqual(sent.headers["Authorization"], "Bearer local-key")
        // A server that asks for no key is sent none.
        XCTAssertNil(http.asked[1].headers["Authorization"])
        let body = try JSONValue.decode(try XCTUnwrap(sent.body))
        XCTAssertEqual(body["stream"], .bool(true))
        XCTAssertEqual(body["stream_options"], .object(["include_usage": .bool(true)]))
        XCTAssertEqual(body["tools"]?.arrayValue?.first?["type"], .string("function"))
        XCTAssertEqual(body["tools"]?.arrayValue?.first?["function"]?["name"], .string("get_weather"))
        let messages = try XCTUnwrap(body["messages"]?.arrayValue)
        XCTAssertEqual(messages.map { $0["role"]?.stringValue }, ["system", "user", "assistant", "tool", "tool", "user"])
        XCTAssertEqual(messages[2]["content"], .string("Checking."))
        let call = try XCTUnwrap(messages[2]["tool_calls"]?.arrayValue?.first)
        XCTAssertEqual(call["id"], .string("c1"))
        XCTAssertEqual(call["type"], .string("function"))
        // Arguments travel as a JSON-encoded string.
        XCTAssertEqual(call["function"]?["arguments"], .string(#"{"location":"San Francisco, CA"}"#))
        XCTAssertEqual(messages[3], .object(["role": .string("tool"), "tool_call_id": .string("c1"), "content": .string("15 degrees")]))
    }

    func testChatCompletionsModelsAndRefusal() async throws {
        let http = ScriptedModelHTTP()
        http.queue(body: #"{"object":"list","data":[{"id":"model-id-0","object":"model","created":1686935002,"owned_by":"organization-owner"},{"id":"model-id-1","object":"model","created":1686935002,"owned_by":"openai"}]}"#)
        http.queue(status: 404, body: #"{"error":{"message":"The model `x` does not exist","type":"invalid_request_error","param":null,"code":"model_not_found"}}"#)
        let provider = ChatCompletionsProvider(http: http, baseURL: "http://gpu.local:8000/v1", key: nil)
        let models = try await provider.models()
        XCTAssertEqual(models, [ModelDescription(id: "model-id-0", name: "model-id-0"), ModelDescription(id: "model-id-1", name: "model-id-1")])
        XCTAssertEqual(http.asked.first?.url.absoluteString, "http://gpu.local:8000/v1/models")
        do {
            _ = try await collect(provider.respond(to: request))
            XCTFail("the request should fail")
        } catch {
            XCTAssertEqual(error as? ModelProviderError, .rejected(status: 404, type: "invalid_request_error", message: "The model `x` does not exist"))
        }
    }

    func testAnAddressThatIsNotOneIsNotConfigured() async throws {
        let provider = ChatCompletionsProvider(http: ScriptedModelHTTP(), baseURL: "ftp://example.com", key: nil)
        do {
            _ = try await provider.models()
            XCTFail("the address should be refused")
        } catch let error as ModelProviderError {
            XCTAssertEqual(error.code, "not_configured")
        }
        XCTAssertNil(ProviderURL.join("", "v1/messages"))
        XCTAssertNil(ProviderURL.join("file:///etc", "passwd"))
        XCTAssertEqual(ProviderURL.join("https://api.anthropic.com//", "v1/messages")?.absoluteString, "https://api.anthropic.com/v1/messages")
    }
}
