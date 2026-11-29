import Foundation
import XCTest
@testable import HappyCore
import HappyWire

/// What the agent on this phone keeps, and that it is still there when
/// the file is opened again.
final class PhoneAgentStoreTests: XCTestCase {
    private let mode = AgentWire.Mode(providerId: "anthropic", modelId: "anthropic/claude-opus-5-5", effort: "medium", serviceTier: nil, permissionMode: "auto")

    private func chat(_ agentId: String, task: String, created: Int = 1) -> PhoneChat {
        PhoneChat(agentId: agentId, taskId: task, workspaceId: "w" + agentId, name: "New Task", named: false, orderKey: "5", taskVersion: "v1", agentVersion: "v1",
                  createdAt: created, updatedAt: created, lastActivityAt: nil, archivedAt: nil, unreadSince: nil, mode: nil, draft: nil, draftUpdatedAt: created)
    }

    private func run(_ id: String, agent: String, status: PhoneRunStatus = .completed) -> PhoneRun {
        PhoneRun(id: id, agentId: agent, status: status, reason: status == .running ? nil : .completed, startedAt: 1, endedAt: status == .running ? nil : 2,
                 providerId: "anthropic", modelId: "anthropic/claude-opus-5-5", inputTokens: 3, outputTokens: 4)
    }

    func testEverythingKeptIsReadBackAfterTheFileIsReopened() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("phone-agent-\(UUID().uuidString)/store.sqlite")
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var store = try PhoneAgentStore(url: url)
        var first = chat("a1", task: "t1", created: 2)
        first.mode = mode
        first.draft = AgentWire.DraftValue(text: "half", mode: mode)
        try store.save(first)
        try store.save(chat("a2", task: "t2", created: 1))
        try store.save(run("r1", agent: "a1"))
        try store.save(run("r2", agent: "a1", status: .running))
        let user = PhoneMessage(id: "m1", agentId: "a1", runId: nil, createdAt: 1, body: .user(text: "Hi", mode: mode, delivery: "steer", clientMetadata: .object(["composer": .string("mobile")])))
        let call = PhoneToolCall(id: "c1", name: "read_file", arguments: .object(["path": .string("a.txt")]), status: .completed, output: "contents",
                                 presentation: .object(["type": .string("exploration"), "operations": .array([])]))
        let answer = PhoneMessage(id: "m2", agentId: "a1", runId: "r1", createdAt: 2, body: .agent(blocks: [.text("Reading."), .tool(call)], providerId: "anthropic", modelId: "anthropic/claude-opus-5-5"))
        let failure = PhoneMessage(id: "m3", agentId: "a1", runId: "r1", createdAt: 3, body: .failure(PhoneFailure(kind: .rateLimited, message: "Slow down.", vendor: "Anthropic", code: "rate_limit", mode: mode, resolution: .retried(at: 9))))
        for message in [user, answer, failure] { try store.save(message) }
        try store.save(.init(key: "k", value: .object(["a": .array([.number(1), .null])]), version: "v9", updatedAt: 7))
        try store.setConfiguration("settings", PhoneAgentSettings(active: .compatible, compatible: .init(baseURL: "http://gpu.local/v1", models: [ModelDescription(id: "llama", name: "llama")])))

        // Taken up by a run later, a message keeps its place.
        var accepted = user
        accepted.runId = "r1"
        try store.save(accepted)

        store = try PhoneAgentStore(url: url)
        XCTAssertEqual(try store.chats().map(\.agentId), ["a2", "a1"])
        XCTAssertEqual(try store.chat(agentId: "a1"), first)
        XCTAssertEqual(try store.chat(taskId: "t2")?.agentId, "a2")
        XCTAssertNil(try store.chat(agentId: "missing"))
        XCTAssertEqual(try store.runs(agentId: "a1").map(\.id), ["r1", "r2"])
        XCTAssertEqual(try store.runningRuns().map(\.id), ["r2"])
        XCTAssertEqual(try store.messages(agentId: "a1"), [accepted, answer, failure])
        XCTAssertEqual(try store.message(id: "m2"), answer)
        XCTAssertEqual(try store.messages(agentId: "a2"), [])
        XCTAssertEqual(try store.settings(), [.init(key: "k", value: .object(["a": .array([.number(1), .null])]), version: "v9", updatedAt: 7)])
        XCTAssertEqual(try store.configuration("settings", as: PhoneAgentSettings.self)?.compatible.baseURL, "http://gpu.local/v1")
        XCTAssertNil(try store.configuration("absent", as: String.self))
    }

    func testTheConversationAModelReadsIsMadeFromWhatIsKept() {
        let done = PhoneToolCall(id: "c1", name: "read_file", arguments: .object(["path": .string("a.txt")]), status: .completed, output: "contents", presentation: nil)
        let failed = PhoneToolCall(id: "c2", name: "http_fetch", arguments: .object([:]), status: .failed, output: "No answer.", presentation: nil)
        let lost = PhoneToolCall(id: "c3", name: "js_eval", arguments: .object([:]), status: .running, output: nil, presentation: nil)
        let messages = [
            PhoneMessage(id: "m1", agentId: "a", runId: "r1", createdAt: 1, body: .user(text: "Hi", mode: mode, delivery: "steer", clientMetadata: nil)),
            PhoneMessage(id: "m2", agentId: "a", runId: "r1", createdAt: 2, body: .agent(blocks: [.text("Let me "), .text("look."), .tool(done), .tool(failed), .tool(lost)], providerId: "p", modelId: "m")),
            PhoneMessage(id: "m3", agentId: "a", runId: "r1", createdAt: 3, body: .failure(PhoneFailure(kind: .network, message: "Offline.", vendor: "Anthropic", code: "connection", mode: mode))),
            PhoneMessage(id: "m4", agentId: "a", runId: "r2", createdAt: 4, body: .agent(blocks: [], providerId: "p", modelId: "m")),
            PhoneMessage(id: "m5", agentId: "a", runId: "r2", createdAt: 5, body: .user(text: "Again", mode: mode, delivery: "steer", clientMetadata: nil)),
        ]
        XCTAssertEqual(ModelConversation.turns(messages), [
            .user("Hi"),
            .assistant(text: "Let me look.", calls: [
                ModelToolCall(id: "c1", name: "read_file", arguments: .object(["path": .string("a.txt")])),
                ModelToolCall(id: "c2", name: "http_fetch", arguments: .object([:])),
                ModelToolCall(id: "c3", name: "js_eval", arguments: .object([:])),
            ]),
            // Every call has a result, the one that never finished included.
            .toolResults([
                ModelToolResult(callId: "c1", output: "contents", isError: false),
                ModelToolResult(callId: "c2", output: "No answer.", isError: true),
                ModelToolResult(callId: "c3", output: ModelConversation.interrupted, isError: true),
            ]),
            .user("Again"),
        ])
    }

    func testKeysLiveInTheKeychainUnderTheirOwnService() throws {
        let keychain = AccountsKeychain()
        let keys = PhoneAgentKeys(backend: keychain)
        XCTAssertNil(try keys.key(.anthropic))
        XCTAssertFalse(keys.hasKey(.anthropic))
        try keys.save("sk-first", for: .anthropic)
        try keys.save("sk-second", for: .anthropic)
        try keys.save("local", for: .compatible)
        XCTAssertEqual(try keys.key(.anthropic), "sk-second")
        XCTAssertEqual(Set(try keychain.accounts(service: PhoneAgentKeys.service)), ["anthropic", "openai_compatible"])
        // Nothing of another item's: not the app's accounts, not its pairings.
        XCTAssertEqual(try keychain.accounts(service: KeychainAgentConnectionCredentialStore.service), [])
        try keys.remove(.anthropic)
        XCTAssertNil(try keys.key(.anthropic))
        XCTAssertEqual(try keys.key(.compatible), "local")
        // What a service needs before it can be asked anything.
        let http = ScriptedModelHTTP()
        XCTAssertThrowsError(try PhoneAgentProviders.make(.anthropic, settings: PhoneAgentSettings(), keys: keys, http: http)) {
            XCTAssertEqual(($0 as? ModelProviderError)?.code, "not_configured")
        }
        XCTAssertThrowsError(try PhoneAgentProviders.make(.compatible, settings: PhoneAgentSettings(), keys: keys, http: http))
        XCTAssertNoThrow(try PhoneAgentProviders.make(.compatible, settings: PhoneAgentSettings(compatible: .init(baseURL: "http://gpu.local/v1")), keys: keys, http: http))
    }

    func testVersionsOnlyGrow() {
        var clock = VersionClock()
        let fixed = Date(timeIntervalSince1970: 1_800_000_000)
        var made: [String] = []
        for index in 0..<5000 { made.append(clock.next(index < 4500 ? fixed : fixed.addingTimeInterval(-60))) }
        made.append(clock.next(fixed.addingTimeInterval(1)))
        XCTAssertEqual(made, made.sorted())
        XCTAssertEqual(Set(made).count, made.count)
        XCTAssertNotNil(made[0].range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", options: .regularExpression))
    }
}
