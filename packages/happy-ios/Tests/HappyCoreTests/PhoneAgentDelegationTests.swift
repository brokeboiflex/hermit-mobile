import Foundation
import XCTest
@testable import HappyCore
import HappyWire

/// A paired computer's daemon, scripted: it takes a task and a message and
/// answers its history as the turn goes.
private actor ScriptedComputer: AgentTransport {
    var requests: [(method: String, path: String, body: JSONValue?)] = []
    /// What each read of the history answers, in order; the last one repeats.
    var pages: [String] = []
    var refuseSend = false
    private var agentId = ""
    private var messageId = ""

    func script(_ pages: [String]) { self.pages = pages }
    func refuse() { refuseSend = true }

    func request(method: String, path: String, credential: String, body: Data?, headers: [String: String]) async throws -> HTTP1Response {
        let json = body.flatMap { try? JSONValue.decode($0) }
        requests.append((method, path.split(separator: "?").first.map(String.init) ?? path, json))
        func answer(_ text: String, status: Int = 200) -> HTTP1Response { HTTP1Response(status: status, body: Data(text.utf8)) }
        switch (method, path) {
        case ("POST", "/v0/tasks"):
            agentId = json?["agentId"]?.stringValue ?? ""
            return answer(#"{"task":{"id":"t","agent":{"id":"\#(agentId)","workspaceId":"w","status":"idle"}},"membership":null}"#, status: 201)
        case ("GET", "/v0/config"):
            return answer(#"{"config":{"defaults":{"providerId":"codex","modelId":"openai/gpt","effort":"medium","permissionMode":"auto"},"models":{"openai/gpt":{"name":"GPT","efforts":["medium","high"],"defaultEffort":"medium","serviceTiers":[]}},"providers":{"codex":{"type":"codex","enabled":true,"hidden":false,"models":[{"id":"openai/gpt","enabled":true}]}}}}"#)
        case ("GET", "/v0/user-settings"):
            return answer(#"{"settings":[{"key":"happy-desktop.model.effort","value":"high","updatedAt":1,"version":"v"}],"cursor":"c"}"#)
        case ("POST", "/v0/agents/\(agentId)/send"):
            if refuseSend { return answer(#"{"error":"The daemon is draining.","code":"draining"}"#, status: 503) }
            messageId = json?["id"]?.stringValue ?? ""
            return answer(#"{"message":{},"cursor":"c"}"#, status: 202)
        case ("POST", "/v0/agents/\(agentId)/abort"):
            return answer("{}", status: 202)
        default:
            if method == "GET", path.hasPrefix("/v0/agents/\(agentId)/messages?") {
                let page = pages.count > 1 ? pages.removeFirst() : pages.first ?? #"{"runs":[],"hasMore":false}"#
                return answer(page.replacingOccurrences(of: "$MESSAGE", with: messageId))
            }
            return answer(#"{"error":"Not found.","code":"not_found"}"#, status: 404)
        }
    }

    func browserConnection() async throws -> any BrowserStream { throw PairingError.unavailable }
    func close() async {}
}

/// A prompt run on a paired computer through its own API, as the app's
/// client speaks it.
final class PhoneAgentDelegationTests: XCTestCase {
    private static let user = #"{"id":"$MESSAGE","role":"user","createdAt":1,"metadata":{},"status":"accepted","delivery":"steer","runId":"r1","mode":{"providerId":"codex","modelId":"openai/gpt","effort":"high","serviceTier":null,"permissionMode":"auto"},"content":[{"type":"text","text":"Run the tests"}]}"#

    private static func page(status: String, reason: String?, _ messages: [String]) -> String {
        #"{"runs":[{"id":"r0","status":"completed","reason":"completed","startedAt":1,"endedAt":2,"messages":[{"id":"old","role":"agent","createdAt":1,"metadata":{},"content":[{"type":"text","text":"An older answer."}]}]},{"id":"r1","status":"\#(status)","reason":\#(reason.map { "\"\($0)\"" } ?? "null"),"startedAt":1,"endedAt":null,"messages":[\#(([user] + messages).joined(separator: ","))]}],"hasMore":false}"#
    }

    private static let working = #"{"id":"m1","role":"agent","createdAt":2,"metadata":{},"content":[{"type":"text","text":"Running them now."},{"type":"tool_call","id":"t1","name":"exec_command","status":"running","presentation":{"type":"exec_command","command":"swift test"}}]}"#
    private static let final = #"{"id":"m2","role":"agent","createdAt":3,"metadata":{},"content":[{"type":"text","text":"All 42 tests pass."},{"type":"text","text":"Nothing else to do."}]}"#

    func testItMakesATaskSendsThePromptAndWaitsForTheRunThatTookIt() async throws {
        let computer = ScriptedComputer()
        await computer.script([
            #"{"runs":[],"hasMore":false}"#,
            Self.page(status: "running", reason: nil, [Self.working]),
            Self.page(status: "completed", reason: "completed", [Self.working, Self.final]),
        ])
        let answer = try await ComputerTask.run("Run the tests", client: AgentClient(transport: computer, token: "t"), poll: .milliseconds(5))
        XCTAssertEqual(answer, "All 42 tests pass.\n\nNothing else to do.")
        let requests = await computer.requests
        XCTAssertEqual(requests.first.map { "\($0.method) \($0.path)" }, "POST /v0/tasks")
        // Its starting model is read from the computer before anything is sent.
        XCTAssertEqual(Set(requests[1...2].map { "\($0.method) \($0.path)" }), ["GET /v0/config", "GET /v0/user-settings"])
        XCTAssertEqual(requests[3].method, "POST")
        let sent = try XCTUnwrap(requests[3].body)
        XCTAssertTrue(requests[3].path.hasSuffix("/send"))
        XCTAssertEqual(sent["text"], .string("Run the tests"))
        // Under the person's own starting model there: the computer's default, at their effort.
        XCTAssertEqual(sent["mode"], .object(["providerId": .string("codex"), "modelId": .string("openai/gpt"), "effort": .string("high"), "serviceTier": .null, "permissionMode": .string("auto")]))
        XCTAssertEqual(requests.filter { $0.path.hasSuffix("/messages") }.count, 3)
        XCTAssertFalse(requests.contains { $0.path.hasSuffix("/abort") })
    }

    func testAFailedOrStoppedRunIsSaidInItsOwnWords() async throws {
        let failure = #"{"id":"s1","role":"service","createdAt":3,"metadata":{},"content":[{"type":"text","text":"Codex usage limit reached."}],"error":{"code":"usage_limit","mode":null,"credentialSource":null,"recovery":{"steps":[],"actions":[],"commands":[]}}}"#
        for (page, expected) in [
            (Self.page(status: "failed", reason: "error", [failure]), "The computer's agent failed: Codex usage limit reached."),
            (Self.page(status: "aborted", reason: "abort", [Self.working]), "The task was stopped on the computer before it finished. Its last words:\nRunning them now."),
        ] {
            let computer = ScriptedComputer()
            await computer.script([page])
            do {
                _ = try await ComputerTask.run("Run the tests", client: AgentClient(transport: computer, token: "t"), poll: .milliseconds(5))
                XCTFail("the run should not have an answer")
            } catch {
                XCTAssertEqual((error as? PhoneToolFailure)?.message, expected)
            }
        }
        let refusing = ScriptedComputer()
        await refusing.refuse()
        do {
            _ = try await ComputerTask.run("Run the tests", client: AgentClient(transport: refusing, token: "t"), poll: .milliseconds(5))
            XCTFail("a refused send has no answer")
        } catch {
            XCTAssertEqual((error as? PhoneToolFailure)?.message, "The computer could not be reached or refused the task: The daemon is draining.")
        }
    }

    func testStoppingItHereStopsItThereAndALongRunIsLeftRunning() async throws {
        let computer = ScriptedComputer()
        await computer.script([Self.page(status: "running", reason: nil, [Self.working])])
        let client = AgentClient(transport: computer, token: "t")
        let task = Task { try await ComputerTask.run("Run the tests", client: client, poll: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("a cancelled run has no answer")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let aborted = await computer.requests.contains { $0.path.hasSuffix("/abort") }
        XCTAssertTrue(aborted)

        let slow = ScriptedComputer()
        await slow.script([Self.page(status: "running", reason: nil, [Self.working])])
        do {
            _ = try await ComputerTask.run("Run the tests", client: AgentClient(transport: slow, token: "t"), poll: .milliseconds(5), limit: .milliseconds(60))
            XCTFail("a run past its limit has no answer yet")
        } catch {
            XCTAssertTrue((error as? PhoneToolFailure)?.message.contains("still running there") == true)
        }
        // Left to finish: nothing asked the computer to stop.
        let left = await slow.requests.contains { $0.path.hasSuffix("/abort") }
        XCTAssertFalse(left)
    }

    @MainActor
    func testThisDeviceIsOpenedOnceAndIsNeverOneOfItsOwnComputers() async throws {
        let keychain = AccountsKeychain()
        let phone = PhoneAgent(name: "This iPhone", appVersion: "test", directory: nil, backend: keychain,
                               workspace: PhoneWorkspace(root: FileManager.default.temporaryDirectory.appendingPathComponent("phone-agent-\(UUID().uuidString)")), http: ScriptedModelHTTP())
        let store = KeychainAgentConnectionCredentialStore(backend: keychain)
        let connections = AgentConnections(credentials: store, directory: nil, makeTransport: { credentials in
            credentials.onThisDevice == true ? phone.transport() : ScriptedComputer()
        })
        phone.connections.value = connections
        await connections.setForeground(false)
        let first = try await connections.openThisDevice(name: phone.name)
        let again = try await connections.openThisDevice(name: phone.name)
        XCTAssertEqual(first.id, again.id)
        XCTAssertEqual(connections.accounts.count, 1)
        XCTAssertEqual(connections.activeID, first.id)
        XCTAssertTrue(connections.isThisDevice(first.id))
        XCTAssertFalse(connections.isServer(first.id))
        // Kept as what it is: read back from the Keychain, it is still this device's.
        XCTAssertEqual(try store.all()[first.id]?.onThisDevice, true)
        XCTAssertEqual(try JSONDecoder().decode(AgentConnectionCredentials.self, from: Data(#"{"address":"10.0.0.2","port":4000,"deviceID":"d","deviceToken":"t"}"#.utf8)).onThisDevice, nil)
        // Its client is the in-process one.
        let health = try await XCTUnwrap(connections.agentClient(for: first.id)).health()
        XCTAssertTrue(health.ready)
        // The computers it may delegate to are every connection but itself.
        let paired = PairedComputers { connections }
        let none = await paired.computers()
        XCTAssertEqual(none, [])
        let pairing = AgentConnectionCredentials(address: "10.0.0.2", port: 4000, deviceID: "device", deviceToken: CanonicalBase64URL.encode(Data(repeating: 7, count: 32)))
        let mac = try await connections.add(pairing, name: "studio-mac")
        let listed = await paired.computers()
        XCTAssertEqual(listed.map(\.id), [mac.id])
        do {
            _ = try await paired.run("x", on: first.id)
            XCTFail("this device is not a computer to delegate to")
        } catch {
            XCTAssertNotNil(error as? PhoneToolFailure)
        }
    }
}
