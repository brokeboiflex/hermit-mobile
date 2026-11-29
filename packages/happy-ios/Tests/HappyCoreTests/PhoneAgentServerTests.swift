import Foundation
import XCTest
@testable import HappyCore
import HappyWire

/// Anthropic stream text in the documented format, for scripted answers.
enum AnthropicScript {
    private static func event(_ type: String, _ json: String) -> String { "event: \(type)\ndata: \(json)\n\n" }

    private static func quoted(_ text: String) -> String {
        String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
    }

    static func start(input: Int = 12) -> String {
        event("message_start", #"{"type":"message_start","message":{"id":"msg_1","type":"message","role":"assistant","content":[],"model":"claude-opus-5-5","stop_reason":null,"stop_sequence":null,"usage":{"input_tokens":\#(input),"output_tokens":1}}}"#)
    }

    static func textBlock(_ pieces: [String], index: Int = 0) -> String {
        event("content_block_start", #"{"type":"content_block_start","index":\#(index),"content_block":{"type":"text","text":""}}"#)
            + pieces.map { event("content_block_delta", #"{"type":"content_block_delta","index":\#(index),"delta":{"type":"text_delta","text":\#(quoted($0))}}"#) }.joined()
            + event("content_block_stop", #"{"type":"content_block_stop","index":\#(index)}"#)
    }

    static func toolBlock(_ name: String, _ arguments: JSONValue, id: String, index: Int) -> String {
        let json = String(decoding: try! JSONEncoder().encode(arguments), as: UTF8.self)
        let half = json.index(json.startIndex, offsetBy: json.count / 2)
        return event("content_block_start", #"{"type":"content_block_start","index":\#(index),"content_block":{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":{}}}"#)
            + [String(json[..<half]), String(json[half...])].map { event("content_block_delta", #"{"type":"content_block_delta","index":\#(index),"delta":{"type":"input_json_delta","partial_json":\#(quoted($0))}}"#) }.joined()
            + event("content_block_stop", #"{"type":"content_block_stop","index":\#(index)}"#)
    }

    static func end(_ reason: String, output: Int = 7) -> String {
        event("message_delta", #"{"type":"message_delta","delta":{"stop_reason":"\#(reason)","stop_sequence":null},"usage":{"output_tokens":\#(output)}}"#)
            + event("message_stop", #"{"type":"message_stop"}"#)
    }

    static func text(_ pieces: [String]) -> String { start() + textBlock(pieces) + end("end_turn") }

    static func tool(_ name: String, _ arguments: JSONValue, id: String = "toolu_01", saying: String? = nil) -> String {
        start() + (saying.map { textBlock([$0]) } ?? "") + toolBlock(name, arguments, id: id, index: saying == nil ? 0 : 1) + end("tool_use")
    }
}

/// The agent on this phone, end to end with no network: the app's own
/// `AgentClient` over the in-process transport, the server, the turn loop,
/// the Anthropic provider reading scripted streams, the real tools in a
/// temporary workspace, and the store.
final class PhoneAgentServerTests: XCTestCase {
    private var http: ScriptedModelHTTP!
    private var keychain: AccountsKeychain!
    private var base: URL!
    private var agent: PhoneAgent!
    private var client: AgentClient!

    override func setUp() async throws {
        http = ScriptedModelHTTP()
        keychain = AccountsKeychain()
        base = FileManager.default.temporaryDirectory.appendingPathComponent("phone-agent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let base = base!
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        open()
    }

    /// Opens the agent over what is on disk, as a launch does.
    private func open() {
        agent = PhoneAgent(name: "This iPhone", appVersion: "test", directory: base.appendingPathComponent("store", isDirectory: true), backend: keychain,
                           workspace: PhoneWorkspace(root: base.appendingPathComponent("Workspace", isDirectory: true)), http: http)
        client = AgentClient(transport: agent.transport(), token: "")
    }

    private func saveKey() throws { try agent.keys.save("sk-test-key-123", for: .anthropic) }

    private let mode = AgentWire.Mode(providerId: "anthropic", modelId: "anthropic/claude-opus-5-5", effort: "medium", serviceTier: nil, permissionMode: "auto")

    private func chat() async throws -> String {
        try await client.createTask(Identity.make(), mutationId: ClientID.make())
    }

    @discardableResult
    private func say(_ agentId: String, _ text: String, mode: AgentWire.Mode? = nil) async throws -> String {
        let id = ClientID.make()
        try await client.sendMessage(agentId, id: id, text: text, images: [], mode: mode ?? self.mode)
        return id
    }

    private func settled(_ agentId: String) async throws {
        try await agent.server().idle(agentId)
    }

    /// The journal since `cursor`, as the app's stream reader gets it.
    private func events(since cursor: String) async throws -> [JSONValue] {
        let stream = try await agent.server().events(after: cursor)
        var parser = ServerSentEventParser()
        var events: [JSONValue] = []
        let reading = Task { () -> [JSONValue] in
            for try await bytes in stream.body {
                for frame in parser.append(bytes) where frame.event != "hello" { events.append(try JSONValue.decode(Data(frame.data.utf8))) }
            }
            return events
        }
        // Everything recorded so far is replayed at once; nothing more is waited for.
        try await Task.sleep(for: .milliseconds(150))
        reading.cancel()
        return (try? await reading.value) ?? []
    }

    private func cursor() async throws -> String {
        try await client.decode(JSONValue.self, "GET", "/v0/user-settings")["cursor"]?.stringValue ?? ""
    }

    private func history(_ agentId: String, query: String = "limit=100&omitToolData=false") async throws -> [JSONValue] {
        try await client.decode(JSONValue.self, "GET", "/v0/agents/\(agentId)/messages?\(query)")["runs"]?.arrayValue ?? []
    }

    /// Every message object reads as the app's schema asks: no placeholder.
    private func assertReadable(_ message: JSONValue?, file: StaticString = #filePath, line: UInt = #line) throws -> AgentWire.Message {
        let decoded = try JSONDecoder().decode(AgentWire.Message.self, from: JSONEncoder().encode(try XCTUnwrap(message, file: file, line: line)))
        XCTAssertNil(decoded.unreadable, file: file, line: line)
        return decoded
    }

    private func waitUntil(_ what: String, _ condition: () async throws -> Bool) async throws {
        for _ in 0..<400 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("never happened: \(what)")
    }

    // MARK: Opening

    func testItReadsAsADaemonToTheAppsOwnClient() async throws {
        let health = try await client.health()
        XCTAssertTrue(health.ready)
        // The identity check every connection runs.
        let identified = try await AgentIdentity.refresh(AgentConnection(id: "x", name: "?"), transport: agent.transport(), token: "")
        XCTAssertEqual(identified.name, "This iPhone")
        XCTAssertEqual(identified.status, .connected)
        XCTAssertNotNil(identified.instanceId)
        // Home's bootstrap, as home decodes it.
        let value = try await client.decode(JSONValue.self, "GET", "/v0/bootstrap/desktop")
        let desktop = try JSONDecoder().decode(DesktopSnapshot.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(desktop.tasks, [])
        XCTAssertEqual(desktop.bots, [])
        XCTAssertEqual(desktop.userSettings, [])
        XCTAssertEqual(value["profile"]?["userId"], .null)
        XCTAssertEqual(value["health"]?["version"]?["protocol"], .number(36))
        XCTAssertEqual(value["config"]?["node"]?["name"], .string("This iPhone"))
        // The model catalog, as the composer reads it: Anthropic's fallback list until its own is read.
        let catalog = try await client.modelCatalog()
        XCTAssertEqual(catalog.defaultProviderId, "anthropic")
        XCTAssertEqual(catalog.defaultModelId, "anthropic/claude-opus-5-5")
        XCTAssertEqual(catalog.providers.map(\.id), ["anthropic", "openai_compatible"])
        XCTAssertEqual(catalog.providers[0].models.map(\.id), ["anthropic/claude-opus-5-5", "anthropic/claude-sonnet-5-5", "anthropic/claude-haiku-5-5"])
        XCTAssertFalse(catalog.providers[0].isDisabled)
        // A server with no address offers nothing.
        XCTAssertTrue(catalog.providers[1].isDisabled)
        XCTAssertEqual(catalog.startMode(ModelPreferences([:])), mode)
        // What a phone's daemon doesn't have answers as one without the feature.
        for path in ["/v0/surfaces", "/v0/skills?limit=100", "/v0/feed?limit=1", "/v0/usage", "/v0/spaces/sidebar", "/v0/plugins"] {
            do {
                _ = try await client.decode(JSONValue.self, "GET", path)
                XCTFail("\(path) should be a 404")
            } catch {
                XCTAssertEqual((error as? AgentClientError)?.status, 404, path)
            }
        }
        let bots = try await client.bots()
        XCTAssertEqual(bots, [])
        let surfaces = try await client.surfaces()
        XCTAssertNil(surfaces)
    }

    func testModelsAreReadFromTheServiceAndChosen() async throws {
        try saveKey()
        http.queue(body: #"{"data":[{"type":"model","id":"claude-fable-5-2","display_name":"Claude Fable 5.2","lifecycle":"active","max_input_tokens":1000000},{"type":"model","id":"claude-haiku-5-5","display_name":"Claude Haiku 5.5","lifecycle":"active","max_input_tokens":200000}],"has_more":false,"first_id":"a","last_id":"b"}"#)
        let server = try await agent.server()
        let before = try await cursor()
        let models = try await server.refreshModels(.anthropic)
        XCTAssertEqual(models.map(\.id), ["claude-fable-5-2", "claude-haiku-5-5"])
        try await server.update { $0.anthropic.chosenModel = "claude-haiku-5-5" }
        let catalog = try await client.modelCatalog()
        XCTAssertEqual(catalog.providers[0].models.map(\.name), ["Claude Fable 5.2", "Claude Haiku 5.5"])
        XCTAssertEqual(catalog.defaultModelId, "anthropic/claude-haiku-5-5")
        XCTAssertEqual(catalog.providers[0].models[1].contextWindow, 200_000)
        // The app is told its catalog changed.
        let types = try await events(since: before).compactMap { $0["type"]?.stringValue }
        XCTAssertEqual(types, ["config.updated", "config.updated"])
        // The key never reaches the store or an answer.
        let config = try await client.send("GET", "/v0/config").body
        XCTAssertFalse(String(decoding: config, as: UTF8.self).contains("sk-test-key-123"))
    }

    // MARK: A turn

    func testAMessageIsAnsweredInTheDaemonsEventsAndHistory() async throws {
        try saveKey()
        http.queue(body: AnthropicScript.text(["Hello", " there", "!"]))
        let before = try await cursor()
        let agentId = try await chat()
        let messageId = try await say(agentId, "Say hello to the reader, please")
        try await settled(agentId)

        let events = try await events(since: before)
        let types = events.compactMap { $0["type"]?.stringValue }
        XCTAssertEqual(types, [
            "task.created", "task.joined", "agent.created",
            "message.created", "agent.updated",
            "run.started", "task.updated", "agent.updated",
            "agent.updated", "agent.updated", "message.created", "message.delta", "message.delta",
            "agent.context.updated", "agent.updated", "run.finished",
        ])
        func payload(_ index: Int) -> JSONValue { events[index]["payload"] ?? .null }
        // The person's message is pending until the run takes it.
        XCTAssertEqual(payload(3)["runId"], .null)
        let pending = try assertReadable(payload(3)["message"])
        XCTAssertEqual(pending.status, "pending")
        let runId = try XCTUnwrap(payload(5)["run"]?["id"]?.stringValue)
        XCTAssertEqual(payload(5)["acceptedMessageIds"], .array([.string(messageId)]))
        XCTAssertEqual(payload(5)["run"]?["status"], .string("running"))
        // Named by its first words; the agent's title follows.
        XCTAssertEqual(payload(6)["changes"]?["name"], .string("Say hello to the reader, please"))
        XCTAssertEqual(payload(7)["changes"]?["title"], .string("Say hello to the reader, please"))
        XCTAssertEqual(payload(8)["changes"]?["status"], .string("thinking"))
        XCTAssertEqual(payload(9)["changes"]?["status"], .string("working"))
        // The answer: made with its first word, grown by deltas that name where they append.
        let first = try assertReadable(payload(10)["message"])
        XCTAssertEqual(first.role, "agent")
        XCTAssertEqual(first.content, [.text("Hello")])
        XCTAssertEqual(payload(10)["runId"], .string(runId))
        XCTAssertEqual(payload(11), .object(["agentId": .string(agentId), "runId": .string(runId), "messageId": .string(first.id), "blockIndex": .number(0), "offset": .number(5), "append": .string(" there")]))
        XCTAssertEqual(payload(12)["offset"], .number(11))
        XCTAssertEqual(payload(13)["context"]?["contextTokens"], .number(19))
        XCTAssertEqual(payload(14)["changes"]?["status"], .string("idle"))
        XCTAssertEqual(payload(15)["run"]?["status"], .string("completed"))
        XCTAssertEqual(payload(15)["run"]?["reason"], .string("completed"))
        XCTAssertEqual(payload(15)["run"]?["usage"]?["anthropic"]?["anthropic/claude-opus-5-5"]?["output"], .number(7))
        // Every agent event chains from the version before it.
        var version: String?
        for event in events where event["type"] == .string("agent.updated") {
            if let version { XCTAssertEqual(event["payload"]?["previousVersion"]?.stringValue, version) }
            version = event["payload"]?["version"]?.stringValue
        }
        // Cursors only grow.
        let cursors = events.compactMap { $0["cursor"]?.stringValue }
        XCTAssertEqual(cursors, cursors.sorted())
        XCTAssertEqual(Set(cursors).count, cursors.count)

        // History, as the app's client pages it.
        let page = try await client.messages(agentId)
        XCTAssertEqual(page.runs.count, 1)
        XCTAssertEqual(page.runs[0].id, runId)
        XCTAssertEqual(page.runs[0].status, "completed")
        let messages = try XCTUnwrap(page.runs[0].messages)
        XCTAssertEqual(messages.map(\.role), ["user", "agent"])
        XCTAssertEqual(messages.map(\.unreadable), [nil, nil])
        XCTAssertEqual(messages[0].status, "accepted")
        XCTAssertEqual(messages[1].content, [.text("Hello there!")])
        XCTAssertEqual(messages[1].id, first.id)
        // The conversation's bootstrap, as the chat opens it.
        let bootstrap = try await client.bootstrap(agentId)
        XCTAssertEqual(bootstrap.agent.title, "Say hello to the reader, please")
        XCTAssertEqual(bootstrap.agent.status, "idle")
        XCTAssertEqual(bootstrap.mode, mode)
        XCTAssertEqual(bootstrap.pending, [])
        XCTAssertNotNil(bootstrap.agent.unread)
        try await client.markRead(agentId)
        let read = try await client.agent(agentId)
        XCTAssertNil(read.unread)
        // Home lists it, named.
        let value = try await client.decode(JSONValue.self, "GET", "/v0/bootstrap/desktop")
        let desktop = try JSONDecoder().decode(DesktopSnapshot.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(desktop.tasks?.map(\.name), ["Say hello to the reader, please"])
        XCTAssertEqual(desktop.tasks?.first?.agent?.id, agentId)
        XCTAssertEqual(desktop.taskMemberships?.count, 1)

        // What the service was sent: the key in its header, and nowhere in the body.
        let sent = try XCTUnwrap(http.asked.first)
        XCTAssertEqual(sent.headers["Authorization"], "Bearer sk-test-key-123")
        let body = try JSONValue.decode(try XCTUnwrap(sent.body))
        XCTAssertEqual(body["model"], .string("claude-opus-5-5"))
        XCTAssertEqual(body["messages"]?.arrayValue?.count, 1)
        XCTAssertEqual(Set(body["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []).subtracting(["js_eval"]),
                       ["list_files", "read_file", "write_file", "edit_file", "search_files", "http_fetch", "delegate_to_computer"])
        XCTAssertFalse(String(decoding: try XCTUnwrap(sent.body), as: UTF8.self).contains("sk-test-key-123"))
    }

    func testToolCallsRunAndShowAsTheDaemonsToolActivity() async throws {
        try saveKey()
        http.queue(body: AnthropicScript.tool("write_file", .object(["path": .string("notes/hello.txt"), "content": .string("hi\n")]), id: "toolu_A", saying: "Writing it."))
        http.queue(body: AnthropicScript.tool("read_file", .object(["path": .string("../outside.txt")]), id: "toolu_B"))
        http.queue(body: AnthropicScript.text(["Done."]))
        let before = try await cursor()
        let agentId = try await chat()
        try await say(agentId, "Write a note")
        try await settled(agentId)

        // The tool ran, inside the workspace.
        XCTAssertEqual(try String(contentsOf: agent.workspace.root.appendingPathComponent("notes/hello.txt"), encoding: .utf8), "hi\n")
        let runs = try await history(agentId)
        let messages = try XCTUnwrap(runs.first?["messages"]?.arrayValue)
        XCTAssertEqual(messages.count, 4)
        for message in messages { _ = try assertReadable(message) }
        let wrote = try XCTUnwrap(messages[1]["content"]?.arrayValue)
        XCTAssertEqual(wrote[0], .object(["type": .string("text"), "text": .string("Writing it.")]))
        XCTAssertEqual(wrote[1]["type"], .string("tool_call"))
        XCTAssertEqual(wrote[1]["name"], .string("write_file"))
        XCTAssertEqual(wrote[1]["status"], .string("completed"))
        XCTAssertEqual(wrote[1]["arguments"]?["path"], .string("notes/hello.txt"))
        XCTAssertEqual(wrote[1]["result"], .object(["output": .string("Created `notes/hello.txt` (3 bytes).")]))
        XCTAssertEqual(wrote[1]["presentation"]?["type"], .string("file_diff"))
        // The call the workspace refused failed, in words, and the turn went on.
        let refused = try XCTUnwrap(messages[2]["content"]?.arrayValue?.first)
        XCTAssertEqual(refused["status"], .string("failed"))
        XCTAssertTrue(refused["result"]?["output"]?.stringValue?.contains("leaves the workspace") == true)
        XCTAssertNil(refused["presentation"])
        XCTAssertEqual(messages[3]["content"], .array([.object(["type": .string("text"), "text": .string("Done.")])]))
        // The public ID is this phone's own, never the service's.
        let callId = try XCTUnwrap(wrote[1]["id"]?.stringValue)
        XCTAssertNotEqual(callId, "toolu_A")
        XCTAssertNotNil(callId.range(of: "^[a-z][a-z0-9]+$", options: .regularExpression))

        // The call was shown running, then settled, on the same block.
        let updates = try await events(since: before).filter { $0["type"] == .string("message.updated") || $0["type"] == .string("message.created") }
            .compactMap { $0["payload"]?["message"] }.filter { $0["id"] == messages[1]["id"] }
        XCTAssertEqual(updates.compactMap { $0["content"]?.arrayValue?.last?["status"]?.stringValue }, ["running", "completed"])
        XCTAssertEqual(updates.first?["content"]?.arrayValue?.first?["text"], .string("Writing it."))
        let statuses = try await events(since: before).compactMap { $0["payload"]?["changes"]?["status"]?.stringValue }
        XCTAssertEqual(statuses, ["thinking", "working", "generating_tools", "running_tools", "thinking", "generating_tools", "running_tools", "thinking", "working", "idle"])

        // What the model was told next: each call answered by its own ID, the failure marked.
        let second = try JSONValue.decode(try XCTUnwrap(http.asked[1].body))["messages"]?.arrayValue ?? []
        XCTAssertEqual(second.map { $0["role"]?.stringValue }, ["user", "assistant", "user"])
        XCTAssertEqual(second[1]["content"]?.arrayValue?.last?["id"], .string(callId))
        XCTAssertEqual(second[2]["content"], .array([.object(["type": .string("tool_result"), "tool_use_id": .string(callId), "content": .string("Created `notes/hello.txt` (3 bytes).")])]))
        let third = try JSONValue.decode(try XCTUnwrap(http.asked[2].body))["messages"]?.arrayValue ?? []
        XCTAssertEqual(third.count, 5)
        XCTAssertEqual(third[4]["content"]?.arrayValue?.first?["is_error"], .bool(true))

        // History without tool data: a call its presentation shows keeps none; one without keeps its own.
        let compact = try await history(agentId, query: "limit=100&omitToolData=true")
        let compactMessages = try XCTUnwrap(compact.first?["messages"]?.arrayValue)
        XCTAssertNil(compactMessages[1]["content"]?.arrayValue?.last?["arguments"])
        XCTAssertNil(compactMessages[1]["content"]?.arrayValue?.last?["result"])
        XCTAssertNotNil(compactMessages[2]["content"]?.arrayValue?.first?["arguments"])
    }

    func testAReadOnlyMessageIsOfferedNoToolThatChangesThings() async throws {
        try saveKey()
        http.queue(body: AnthropicScript.text(["Ok."]))
        let agentId = try await chat()
        var readOnly = mode
        readOnly.permissionMode = "read_only"
        try await say(agentId, "Look around", mode: readOnly)
        try await settled(agentId)
        let body = try JSONValue.decode(try XCTUnwrap(http.asked.first?.body))
        XCTAssertEqual(Set(body["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []).subtracting(["js_eval"]), ["list_files", "read_file", "search_files"])
        XCTAssertTrue(body["system"]?.stringValue?.contains("read-only") == true)
    }

    // MARK: Failures

    func testWithoutAKeyTheTurnFailsPlainlyAndAsksNoOne() async throws {
        let agentId = try await chat()
        try await say(agentId, "Hello")
        try await settled(agentId)
        XCTAssertTrue(http.asked.isEmpty)
        let page = try await client.messages(agentId)
        XCTAssertEqual(page.runs.first?.status, "failed")
        XCTAssertEqual(page.runs.first?.reason, "error")
        let service = try XCTUnwrap(page.runs.first?.messages?.last)
        XCTAssertEqual(service.role, "service")
        XCTAssertNil(service.unreadable)
        let failure = try XCTUnwrap(Failure.of(service))
        XCTAssertEqual(failure.kind, "signin_missing")
        XCTAssertEqual(failure.providerId, "anthropic")
        XCTAssertEqual(failure.modelId, "anthropic/claude-opus-5-5")
        XCTAssertTrue(failure.retryable)
        XCTAssertEqual(service.error?["code"], .string("not_configured"))
        XCTAssertEqual(service.failure?["provider"]?["vendorName"], .string("Anthropic"))
    }

    func testAServiceRefusalIsAFailureAndRetryAnswers() async throws {
        try saveKey()
        // A service that quotes the key back in its refusal: the transcript never holds it.
        http.queue(status: 429, body: #"{"type":"error","error":{"type":"rate_limit_error","message":"Key sk-test-key-123 has exceeded your per-minute rate limit"},"request_id":"req_1"}"#)
        http.queue(body: AnthropicScript.text(["Here now."]))
        let agentId = try await chat()
        try await say(agentId, "Hello")
        try await settled(agentId)
        var page = try await client.messages(agentId)
        let failed = try XCTUnwrap(page.runs.first?.messages?.last)
        XCTAssertEqual(Failure.of(failed)?.kind, "rate_limited")
        XCTAssertEqual(failed.error?["code"], .string("rate_limit"))
        XCTAssertFalse(String(describing: failed).contains("sk-test-key-123"))
        XCTAssertTrue(Failure.of(failed)?.reason.isEmpty == false)
        XCTAssertTrue(failed.content.contains { if case .text(let text) = $0 { text.contains("Key [key] has exceeded") } else { false } })

        let resolved = try await client.resolveFailure(agentId, messageId: failed.id, switchTo: nil, mutationId: ClientID.make())
        XCTAssertEqual(Failure.of(resolved)?.resolution, .retried)
        try await settled(agentId)
        page = try await client.messages(agentId)
        XCTAssertEqual(page.runs.map(\.status), ["failed", "completed"])
        XCTAssertEqual(page.runs.last?.messages?.map(\.role), ["agent"])
        XCTAssertEqual(page.runs.last?.messages?.first?.content, [.text("Here now.")])
        // The retry answered the same request: one user message, no failure text in the model's conversation.
        let again = try JSONValue.decode(try XCTUnwrap(http.asked.last?.body))["messages"]?.arrayValue ?? []
        XCTAssertEqual(again.map { $0["role"]?.stringValue }, ["user"])
        // Asked twice, it starts nothing more.
        _ = try await client.resolveFailure(agentId, messageId: failed.id, switchTo: nil, mutationId: ClientID.make())
        try await settled(agentId)
        XCTAssertEqual(http.asked.count, 2)
    }

    func testAStreamThatFailsOrBreaksIsAFailureWithItsPartialAnswerKept() async throws {
        try saveKey()
        http.queue(body: AnthropicScript.start() + AnthropicScript.textBlock(["Half an"]) + "event: error\ndata: {\"type\": \"error\", \"error\": {\"type\": \"overloaded_error\", \"message\": \"Overloaded\"}}\n\n")
        http.queue(.init(error: URLError(.notConnectedToInternet)))
        let agentId = try await chat()
        try await say(agentId, "Hello")
        try await settled(agentId)
        var runs = try await client.messages(agentId).runs
        XCTAssertEqual(runs.first?.messages?.map(\.role), ["user", "agent", "service"])
        XCTAssertEqual(runs.first?.messages?[1].content, [.text("Half an")])
        XCTAssertEqual(Failure.of(try XCTUnwrap(runs.first?.messages?.last))?.kind, "provider_unavailable")
        try await say(agentId, "Again")
        try await settled(agentId)
        runs = try await client.messages(agentId).runs
        XCTAssertEqual(runs.last?.status, "failed")
        XCTAssertEqual(Failure.of(try XCTUnwrap(runs.last?.messages?.last))?.kind, "network")
    }

    func testARunThatNeverStopsCallingToolsEndsAtTheStepLimit() async throws {
        try saveKey()
        for index in 0..<(PhoneAgentServer.maxSteps + 3) { http.queue(body: AnthropicScript.tool("list_files", .object([:]), id: "toolu_\(index)")) }
        let agentId = try await chat()
        try await say(agentId, "Loop forever")
        try await settled(agentId)
        XCTAssertEqual(http.asked.count, PhoneAgentServer.maxSteps)
        let page = try await client.messages(agentId)
        let run = try XCTUnwrap(page.runs.first)
        XCTAssertEqual(run.status, "failed")
        let last = try XCTUnwrap(run.messages?.last)
        XCTAssertEqual(last.error?["code"], .string("step_limit"))
        XCTAssertEqual(Failure.of(last)?.kind, "internal")
        XCTAssertEqual(run.messages?.filter { $0.role == "agent" }.count, PhoneAgentServer.maxSteps)
    }

    // MARK: Stopping and steering

    func testAbortStopsAnAnswerMidStream() async throws {
        try saveKey()
        http.queue(.init(chunks: [Data((AnthropicScript.start() + "event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\nevent: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Thinking about\"}}\n\n").utf8)], hangs: true))
        let agentId = try await chat()
        try await say(agentId, "A long question")
        try await waitUntil("the first words") { try await self.client.messages(agentId).runs.first?.messages?.count == 2 }
        let working = try await client.agent(agentId)
        XCTAssertEqual(working.status, "working")
        let started = ContinuousClock.now
        try await client.abort(agentId)
        try await settled(agentId)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(2))
        let page = try await client.messages(agentId)
        let run = try XCTUnwrap(page.runs.first)
        XCTAssertEqual(run.status, "aborted")
        XCTAssertEqual(run.reason, "abort")
        // What it had said stays; a stop is not a failure.
        XCTAssertEqual(run.messages?.map(\.role), ["user", "agent"])
        XCTAssertEqual(run.messages?.last?.content, [.text("Thinking about")])
        let idle = try await client.agent(agentId)
        XCTAssertEqual(idle.status, "idle")
        // The next message is answered with the stopped one's words in the conversation.
        http.queue(body: AnthropicScript.text(["Sure."]))
        try await say(agentId, "Go on")
        try await settled(agentId)
        let turns = try JSONValue.decode(try XCTUnwrap(http.asked.last?.body))["messages"]?.arrayValue ?? []
        XCTAssertEqual(turns.map { $0["role"]?.stringValue }, ["user", "assistant", "user"])
    }

    #if canImport(JavaScriptCore)
    func testAbortStopsATurnMidTool() async throws {
        try saveKey()
        http.queue(body: AnthropicScript.tool("js_eval", .object(["code": .string("while (true) {}"), "timeout_seconds": .number(10)])))
        let agentId = try await chat()
        try await say(agentId, "Spin")
        try await waitUntil("the tool running") { try await self.client.agent(agentId).status == "running_tools" }
        let started = ContinuousClock.now
        try await client.abort(agentId)
        try await settled(agentId)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(3))
        let pages = try await history(agentId)
        let run = try XCTUnwrap(pages.first)
        XCTAssertEqual(run["status"], .string("aborted"))
        let call = try XCTUnwrap(run["messages"]?.arrayValue?.last?["content"]?.arrayValue?.first)
        XCTAssertEqual(call["status"], .string("failed"))
        XCTAssertEqual(http.asked.count, 1)
        // The conversation the model reads next still answers the call it made.
        http.queue(body: AnthropicScript.text(["Stopped."]))
        try await say(agentId, "What happened?")
        try await settled(agentId)
        let turns = try JSONValue.decode(try XCTUnwrap(http.asked.last?.body))["messages"]?.arrayValue ?? []
        XCTAssertEqual(turns.map { $0["role"]?.stringValue }, ["user", "assistant", "user", "user"])
        XCTAssertEqual(turns[2]["content"]?.arrayValue?.first?["type"], .string("tool_result"))
        XCTAssertEqual(turns[2]["content"]?.arrayValue?.first?["is_error"], .bool(true))
    }
    #endif

    func testAMessageSentMidRunSteersAtTheNextStep() async throws {
        try saveKey()
        let first = AnthropicScript.tool("list_files", .object([:]))
        http.queue(.init(chunks: [Data(first.utf8)], hangs: true))
        http.queue(body: AnthropicScript.text(["On the new thing."]))
        let before = try await cursor()
        let agentId = try await chat()
        let one = try await say(agentId, "Do the first thing")
        try await waitUntil("the call") { try await self.client.agent(agentId).status == "generating_tools" }
        let two = try await say(agentId, "Actually, do this instead")
        let waiting = try await client.bootstrap(agentId)
        XCTAssertEqual(waiting.pending?.map(\.id), [two])
        http.release()
        try await settled(agentId)

        let runs = try await client.messages(agentId).runs
        XCTAssertEqual(runs.map(\.status), ["aborted", "completed"])
        XCTAssertEqual(runs.map(\.reason), ["steering", "completed"])
        XCTAssertEqual(runs[0].messages?.map(\.id).first, one)
        XCTAssertEqual(runs[1].messages?.map(\.id).first, two)
        let events = try await events(since: before)
        let boundary = try XCTUnwrap(events.first { $0["type"] == .string("run.boundary") }?["payload"])
        XCTAssertEqual(boundary["finishedRun"]?["id"], .string(runs[0].id))
        XCTAssertEqual(boundary["finishedRun"]?["reason"], .string("steering"))
        XCTAssertEqual(boundary["startedRun"]?["id"], .string(runs[1].id))
        XCTAssertEqual(boundary["acceptedMessageIds"], .array([.string(two)]))
        // One turn's end, not two: the agent never went idle between.
        XCTAssertEqual(events.filter { $0["type"] == .string("run.finished") }.count, 1)
        XCTAssertEqual(events.compactMap { $0["payload"]?["changes"]?["status"]?.stringValue }.filter { $0 == "idle" }.count, 1)
        // The second answer saw the first run whole: its call and that call's result.
        let turns = try JSONValue.decode(try XCTUnwrap(http.asked.last?.body))["messages"]?.arrayValue ?? []
        XCTAssertEqual(turns.map { $0["role"]?.stringValue }, ["user", "assistant", "user", "user"])
    }

    // MARK: What is kept

    func testConversationsSurviveARelaunch() async throws {
        try saveKey()
        http.queue(body: AnthropicScript.tool("write_file", .object(["path": .string("a.txt"), "content": .string("a")]), saying: "One moment."))
        http.queue(body: AnthropicScript.text(["Written."]))
        let agentId = try await chat()
        try await say(agentId, "Write a file")
        try await settled(agentId)
        let before = try await history(agentId)
        try await agent.server().update { $0.compatible.baseURL = "http://gpu.local:8000/v1" }
        _ = try await client.setUserSetting("happy-desktop.model.effort", .string("high"))
        // A run the last launch never finished, its call still running.
        let store = try PhoneAgentStore(url: base.appendingPathComponent("store/phone-agent.sqlite"))
        let lost = PhoneRun(id: "lostrun", agentId: agentId, status: .running, reason: nil, startedAt: 5, endedAt: nil, providerId: "anthropic", modelId: "anthropic/claude-opus-5-5", inputTokens: 0, outputTokens: 0)
        try store.save(lost)
        try store.save(PhoneMessage(id: "lostmessage", agentId: agentId, runId: "lostrun", createdAt: 6, body: .agent(blocks: [.tool(PhoneToolCall(id: "lostcall", name: "http_fetch", arguments: .object([:]), status: .running, output: nil, presentation: nil))], providerId: "anthropic", modelId: "anthropic/claude-opus-5-5")))

        // A new launch: a new process's server over the same files and Keychain.
        open()
        let health = try await client.health()
        XCTAssertTrue(health.ready)
        let after = try await history(agentId)
        XCTAssertEqual(Array(after.prefix(1)), before)
        XCTAssertEqual(after.last?["id"], .string("lostrun"))
        XCTAssertEqual(after.last?["status"], .string("aborted"))
        XCTAssertEqual(after.last?["messages"]?.arrayValue?.first?["content"]?.arrayValue?.first?["status"], .string("failed"))
        let value = try await client.decode(JSONValue.self, "GET", "/v0/bootstrap/desktop")
        let desktop = try JSONDecoder().decode(DesktopSnapshot.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(desktop.tasks?.map(\.name), ["Write a file"])
        XCTAssertEqual(desktop.tasks?.first?.agent?.status, "idle")
        XCTAssertEqual(desktop.userSettings?.map(\.key), ["happy-desktop.model.effort"])
        let settings = try await agent.server().settings()
        XCTAssertEqual(settings.compatible.baseURL, "http://gpu.local:8000/v1")
        XCTAssertTrue(agent.keys.hasKey(.anthropic))
        // And it goes on from there, with everything said before in the conversation.
        http.queue(body: AnthropicScript.text(["Still here."]))
        try await say(agentId, "Are you there?")
        try await settled(agentId)
        let turns = try JSONValue.decode(try XCTUnwrap(http.asked.last?.body))["messages"]?.arrayValue ?? []
        XCTAssertEqual(turns.map { $0["role"]?.stringValue }, ["user", "assistant", "user", "assistant", "assistant", "user", "user"])
        // A cursor from the launch before is a gap, never a silent resume.
        let stream = try await agent.server().events(after: "01991f3a-5c1e-7000-8000-2f9a1b3c4d5e")
        var parser = ServerSentEventParser()
        var hello: JSONValue?
        for try await bytes in stream.body {
            if let frame = parser.append(bytes).first { hello = try JSONValue.decode(Data(frame.data.utf8)); break }
        }
        XCTAssertEqual(hello?["gap"], .bool(true))
        XCTAssertEqual(hello?["resumed"], .bool(false))
    }

    func testTheEventStreamSaysHelloAndResumes() async throws {
        let server = try await agent.server()
        func hello(_ after: String?) async throws -> (hello: JSONValue, rest: [ServerSentEvent]) {
            let stream = await server.events(after: after)
            var parser = ServerSentEventParser()
            var frames: [ServerSentEvent] = []
            let reading = Task { () -> [ServerSentEvent] in
                for try await bytes in stream.body { frames += parser.append(bytes) }
                return frames
            }
            try await Task.sleep(for: .milliseconds(100))
            reading.cancel()
            let all = (try? await reading.value) ?? []
            return (try JSONValue.decode(Data(try XCTUnwrap(all.first).data.utf8)), Array(all.dropFirst()))
        }
        let fresh = try await hello(nil)
        XCTAssertEqual(fresh.hello["resumed"], .bool(false))
        XCTAssertEqual(fresh.hello["gap"], .bool(false))
        XCTAssertNotNil(fresh.hello["daemonId"]?.stringValue)
        let start = try XCTUnwrap(fresh.hello["cursor"]?.stringValue)
        _ = try await chat()
        let resumed = try await hello(start)
        XCTAssertEqual(resumed.hello["resumed"], .bool(true))
        XCTAssertEqual(resumed.rest.map(\.event), ["task.created", "task.joined", "agent.created"])
        XCTAssertEqual(resumed.rest.compactMap(\.id).count, 3)
        let middle = try XCTUnwrap(resumed.rest.first?.id)
        let later = try await hello(middle)
        XCTAssertEqual(later.rest.map(\.event), ["task.joined", "agent.created"])
        let now = try await hello(nil)
        XCTAssertEqual(now.hello["cursor"]?.stringValue, resumed.rest.last?.id)
        XCTAssertEqual(now.hello["daemonId"], fresh.hello["daemonId"])
        // The journal is a bounded window: once events have left it, a cursor
        // from before them is a gap, said so, never a replay with a hole in it.
        for index in 0..<(PhoneAgentServer.journalLimit + 10) {
            _ = try await client.send("PUT", "/v0/user-settings/k", json: .object(["value": .number(Double(index))]))
        }
        let lost = try await hello(start)
        XCTAssertEqual(lost.hello["gap"], .bool(true))
        XCTAssertEqual(lost.hello["resumed"], .bool(false))
        XCTAssertEqual(lost.rest.count, 0)
        let old = try await hello(middle)
        XCTAssertEqual(old.hello["gap"], .bool(true))
    }

    func testRequestsRepeatedOrOutOfOrderAnswerAsTheContractSays() async throws {
        try saveKey()
        // The same task ID again answers the same task and makes nothing.
        let identity = Identity.make()
        let agentId = try await client.createTask(identity, mutationId: "m1", name: "Shopping")
        let again = try await client.createTask(identity, mutationId: "m2", name: "Other")
        XCTAssertEqual(again, agentId)
        var tasks = try await client.tasks()
        XCTAssertEqual(tasks.map { $0["name"]?.stringValue }, ["Shopping"])
        // A given name is never replaced by the first message's words.
        http.queue(body: AnthropicScript.text(["Ok."]))
        let id = ClientID.make()
        try await client.sendMessage(agentId, id: id, text: "Buy milk and eggs today", images: [], mode: mode)
        // The same message ID again makes nothing and starts nothing.
        try await client.sendMessage(agentId, id: id, text: "Buy milk and eggs today", images: [], mode: mode)
        try await settled(agentId)
        XCTAssertEqual(http.asked.count, 1)
        tasks = try await client.tasks()
        XCTAssertEqual(tasks.map { $0["name"]?.stringValue }, ["Shopping"])
        // Rename names the version it renames; archive leaves the person's list.
        try await client.renameTask(identity.taskId, name: "Groceries")
        let renamed = try await client.agent(agentId)
        XCTAssertEqual(renamed.title, "Groceries")
        let second = try await client.createTask(Identity.make(), mutationId: "m3")
        let ordered = try await client.decode(JSONValue.self, "GET", "/v0/tasks?scope=joined")
        // The newest is first in the person's own order.
        XCTAssertEqual(ordered["tasks"]?.arrayValue?.compactMap { $0["agent"]?["id"]?.stringValue }, [second, agentId])
        try await client.archiveTask(identity.taskId)
        let left = try await client.decode(JSONValue.self, "GET", "/v0/tasks?scope=joined")
        XCTAssertEqual(left["tasks"]?.arrayValue?.count, 1)
        do {
            try await client.sendMessage(agentId, id: ClientID.make(), text: "Hello?", images: [], mode: mode)
            XCTFail("an archived conversation takes no message")
        } catch {
            XCTAssertEqual((error as? AgentClientError)?.status, 409)
        }
        // A mode this phone doesn't offer, and an attachment, are refused before anything is kept.
        for (text, bad) in [("Hi", AgentWire.Mode(providerId: "codex", modelId: "openai/gpt-5.6-sol", effort: "medium", serviceTier: nil, permissionMode: "auto"))] {
            do {
                try await client.sendMessage(second, id: ClientID.make(), text: text, images: [], mode: bad)
                XCTFail("an unknown model is refused")
            } catch {
                XCTAssertEqual((error as? AgentClientError)?.status, 400)
            }
        }
        do {
            try await client.sendMessage(second, id: ClientID.make(), text: "See this", images: [(mimeType: "image/png", data: Data([1, 2, 3]))], mode: mode)
            XCTFail("a picture is refused")
        } catch {
            XCTAssertEqual((error as? AgentClientError)?.status, 400)
        }
        let untouched = try await client.messages(second)
        XCTAssertEqual(untouched.runs, [])
        // Settings: last write wins by its own time; a draft round-trips and an older write is ignored.
        try await client.setUserSetting("k", .string("new"))
        _ = try await client.send("PUT", "/v0/user-settings/k", json: .object(["value": .string("stale"), "updatedAt": .number(1)]))
        let kept = try await client.userSetting("k")
        XCTAssertEqual(kept, .string("new"))
        let absent = try await client.userSetting("never-set")
        XCTAssertNil(absent)
        let saved = try await client.saveDraft(second, value: AgentWire.DraftValue(text: "half a thought", mode: mode), updatedAt: 2_000_000_000_000, mutationId: "d1")
        XCTAssertEqual(saved.value?.text, "half a thought")
        let stale = try await client.saveDraft(second, value: nil, updatedAt: 5, mutationId: "d2")
        XCTAssertEqual(stale.value?.text, "half a thought")
        let draft = try await client.draft(second)
        XCTAssertEqual(draft.value?.mode, mode)
    }

    func testHistoryPagesByWholeRuns() async throws {
        try saveKey()
        let agentId = try await chat()
        for index in 0..<4 {
            http.queue(body: AnthropicScript.text(["Answer \(index)."]))
            try await say(agentId, "Question \(index)")
            try await settled(agentId)
        }
        let newest = try await client.messages(agentId, limit: 3)
        XCTAssertEqual(newest.runs.count, 2)
        XCTAssertTrue(newest.hasMore)
        XCTAssertEqual(newest.runs.last?.messages?.last?.content, [.text("Answer 3.")])
        let older = try await client.messages(agentId, before: newest.runs[0].id, limit: 100)
        XCTAssertEqual(older.runs.count, 2)
        XCTAssertFalse(older.hasMore)
        XCTAssertEqual(older.runs.first?.messages?.last?.content, [.text("Answer 0.")])
        let userOfThird = try XCTUnwrap(newest.runs[0].messages?.first?.id)
        let after = try await client.messages(agentId, after: userOfThird)
        XCTAssertEqual(after.runs.map { $0.messages?.count }, [1, 2])
        XCTAssertEqual(after.runs.first?.messages?.first?.role, "agent")
    }
}
