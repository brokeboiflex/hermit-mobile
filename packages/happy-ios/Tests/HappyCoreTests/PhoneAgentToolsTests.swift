import Foundation
import XCTest
@testable import HappyCore
import HappyWire

/// A scripted set of paired computers.
final class ScriptedComputers: ComputerDirectory, @unchecked Sendable {
    var list: [PairedComputer] = []
    var answer: Result<String, PhoneToolFailure> = .success("done")
    private(set) var ran: [(prompt: String, computer: String)] = []

    func computers() async -> [PairedComputer] { list }

    func run(_ prompt: String, on computerId: String) async throws -> String {
        ran.append((prompt, computerId))
        return try answer.get()
    }
}

/// The tools an agent on this phone has: each one's work, and each one's
/// refusal to leave where it belongs.
final class PhoneAgentToolsTests: XCTestCase {
    private var root: URL!
    private var outside: URL!
    private var workspace: PhoneWorkspace!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("phone-agent-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("Workspace", isDirectory: true)
        outside = base.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appendingPathComponent("secret.txt"))
        workspace = PhoneWorkspace(root: root)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
    }

    private func run(_ tool: any PhoneTool, _ arguments: [String: JSONValue]) async throws -> PhoneToolOutput {
        try await tool.run(.object(arguments))
    }

    private func refusal(_ tool: any PhoneTool, _ arguments: [String: JSONValue], file: StaticString = #filePath, line: UInt = #line) async -> String {
        do {
            let output = try await tool.run(.object(arguments))
            XCTFail("expected a refusal, got: \(output.text)", file: file, line: line)
            return ""
        } catch let failure as PhoneToolFailure {
            return failure.message
        } catch {
            XCTFail("expected a PhoneToolFailure, got \(error)", file: file, line: line)
            return ""
        }
    }

    /// A tool call block carrying `presentation` reads as the app's schema asks.
    private func assertReadable(_ presentation: JSONValue?, file: StaticString = #filePath, line: UInt = #line) throws {
        let presentation = try XCTUnwrap(presentation, file: file, line: line)
        let message: JSONValue = .object([
            "id": .string("m1"), "role": .string("agent"), "createdAt": .number(1), "metadata": .object([:]),
            "content": .array([.object(["type": .string("tool_call"), "id": .string("t1"), "name": .string("x"), "status": .string("completed"), "presentation": presentation])]),
        ])
        let decoded = try JSONDecoder().decode(AgentWire.Message.self, from: JSONEncoder().encode(message))
        XCTAssertNil(decoded.unreadable, file: file, line: line)
        guard case .toolCall(_, _, _, let read, _, _, _, _)? = decoded.content.first else { return XCTFail("no tool call", file: file, line: line) }
        XCTAssertEqual(read?.type, presentation["type"]?.stringValue, file: file, line: line)
    }

    // MARK: The workspace's edge

    func testAPathStaysInsideTheWorkspace() throws {
        let real = try workspace.realRoot()
        XCTAssertEqual(try workspace.place("notes/a.txt").url.path, real + "/notes/a.txt")
        XCTAssertEqual(try workspace.place("notes/a.txt").path, "notes/a.txt")
        // A leading slash means the workspace, never the device's root.
        XCTAssertEqual(try workspace.place("/etc/passwd").url.path, real + "/etc/passwd")
        XCTAssertEqual(try workspace.place("./a//b/./c.txt").path, "a/b/c.txt")
        XCTAssertEqual(try workspace.place("").path, ".")
        XCTAssertEqual(try workspace.place("").url.path, real)
        XCTAssertFalse(try workspace.place("nowhere/yet.txt").exists)
    }

    func testDotDotIsRefusedWhereverItStands() {
        for path in ["..", "../Outside/secret.txt", "a/../../Outside/secret.txt", "a/..", "/../etc/passwd", "a/b/../../../x"] {
            XCTAssertThrowsError(try workspace.place(path), path) { error in
                XCTAssertTrue((error as? PhoneToolFailure)?.message.contains("leaves the workspace") == true, path)
            }
        }
        XCTAssertThrowsError(try workspace.place("a\u{0}b"))
        XCTAssertThrowsError(try workspace.place(String(repeating: "a/", count: 40) + "x"))
        XCTAssertThrowsError(try workspace.place(String(repeating: "a", count: 2000)))
    }

    func testLinksOutOfTheWorkspaceAreRefused() throws {
        let manager = FileManager.default
        // A file link, a folder link, a link that leads nowhere, and a link inside a folder.
        try manager.createSymbolicLink(at: root.appendingPathComponent("leak.txt"), withDestinationURL: outside.appendingPathComponent("secret.txt"))
        try manager.createSymbolicLink(at: root.appendingPathComponent("door"), withDestinationURL: outside)
        try manager.createSymbolicLink(at: root.appendingPathComponent("dangling"), withDestinationURL: outside.appendingPathComponent("not-there.txt"))
        try manager.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: root.appendingPathComponent("sub/up"), withDestinationURL: root.deletingLastPathComponent())
        for path in ["leak.txt", "door", "door/secret.txt", "door/new.txt", "dangling", "dangling/x", "sub/up/Outside/secret.txt", "sub/up"] {
            XCTAssertThrowsError(try workspace.place(path), path) { error in
                XCTAssertNotNil(error as? PhoneToolFailure, path)
            }
        }
        // A link that stays inside is followed to where it really is.
        try Data("inside".utf8).write(to: root.appendingPathComponent("sub/real.txt"))
        try manager.createSymbolicLink(at: root.appendingPathComponent("alias.txt"), withDestinationURL: root.appendingPathComponent("sub/real.txt"))
        XCTAssertEqual(try workspace.place("alias.txt").url.path, try workspace.realRoot() + "/sub/real.txt")
    }

    func testNoFileToolReachesThroughALink() async throws {
        let manager = FileManager.default
        try manager.createSymbolicLink(at: root.appendingPathComponent("leak.txt"), withDestinationURL: outside.appendingPathComponent("secret.txt"))
        try manager.createSymbolicLink(at: root.appendingPathComponent("door"), withDestinationURL: outside)
        let read = await refusal(ReadFile(workspace: workspace), ["path": .string("leak.txt")])
        XCTAssertTrue(read.contains("leaves the workspace"), read)
        _ = await refusal(ReadFile(workspace: workspace), ["path": .string("../Outside/secret.txt")])
        _ = await refusal(WriteFile(workspace: workspace), ["path": .string("door/planted.txt"), "content": .string("x")])
        _ = await refusal(WriteFile(workspace: workspace), ["path": .string("leak.txt"), "content": .string("overwritten")])
        _ = await refusal(EditFile(workspace: workspace), ["path": .string("leak.txt"), "old_text": .string("secret"), "new_text": .string("x")])
        _ = await refusal(ListFiles(workspace: workspace), ["path": .string("door")])
        _ = await refusal(SearchFiles(workspace: workspace), ["query": .string("secret"), "path": .string("door")])
        // Nothing outside was made or changed.
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: outside.path), ["secret.txt"])
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("secret.txt"), encoding: .utf8), "secret")
        // A search of the whole workspace never reads what a link points at.
        let found = try await run(SearchFiles(workspace: workspace), ["query": .string("secret")])
        XCTAssertTrue(found.text.hasPrefix("No matches"), found.text)
    }

    // MARK: Files

    func testWriteReadEditListAndSearch() async throws {
        let written = try await run(WriteFile(workspace: workspace), ["path": .string("notes/todo.md"), "content": .string("# Todo\n- milk\n- eggs\n")])
        XCTAssertEqual(written.text, "Created `notes/todo.md` (21 bytes).")
        try assertReadable(written.presentation)
        XCTAssertEqual(written.presentation?["files"]?.arrayValue?.first?["kind"], .string("add"))
        XCTAssertEqual(written.presentation?["files"]?.arrayValue?.first?["added"], .number(3))

        let read = try await run(ReadFile(workspace: workspace), ["path": .string("/notes/todo.md")])
        XCTAssertEqual(read.text, "# Todo\n- milk\n- eggs\n")
        try assertReadable(read.presentation)
        XCTAssertEqual(read.presentation?["operations"]?.arrayValue?.first, .object(["kind": .string("read"), "name": .string("notes/todo.md")]))
        let lines = try await run(ReadFile(workspace: workspace), ["path": .string("notes/todo.md"), "start_line": .number(2), "line_count": .number(1)])
        XCTAssertEqual(lines.text, "- milk")

        let edited = try await run(EditFile(workspace: workspace), ["path": .string("notes/todo.md"), "old_text": .string("- milk"), "new_text": .string("- oat milk\n- bread")])
        XCTAssertEqual(edited.text, "Edited `notes/todo.md`: 1 replacement.")
        try assertReadable(edited.presentation)
        let file = try XCTUnwrap(edited.presentation?["files"]?.arrayValue?.first)
        XCTAssertEqual(file["kind"], .string("update"))
        XCTAssertEqual(file["added"], .number(2))
        XCTAssertEqual(file["deleted"], .number(1))
        let hunk = try XCTUnwrap(file["hunks"]?.arrayValue?.first)
        XCTAssertEqual(hunk["oldStart"], .number(1))
        XCTAssertEqual(hunk["lines"]?.arrayValue?.map { $0["kind"]?.stringValue }, ["context", "delete", "add", "add", "context"])
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("notes/todo.md"), encoding: .utf8), "# Todo\n- oat milk\n- bread\n- eggs\n")

        let replaced = try await run(WriteFile(workspace: workspace), ["path": .string("notes/todo.md"), "content": .string("# Todo\n- eggs\n")])
        XCTAssertTrue(replaced.text.hasPrefix("Replaced"))
        XCTAssertEqual(replaced.presentation?["files"]?.arrayValue?.first?["deleted"], .number(2))

        try Data([0xFF, 0xFE, 0x00]).write(to: root.appendingPathComponent("blob.bin"))
        let listed = try await run(ListFiles(workspace: workspace), [:])
        XCTAssertEqual(listed.text, "blob.bin (3 bytes)\nnotes/")
        try assertReadable(listed.presentation)
        let inner = try await run(ListFiles(workspace: workspace), ["path": .string("notes")])
        XCTAssertEqual(inner.text, "todo.md (14 bytes)")

        let found = try await run(SearchFiles(workspace: workspace), ["query": .string("EGGS")])
        XCTAssertEqual(found.text, "notes/todo.md:2: - eggs")
        try assertReadable(found.presentation)
        let pattern = try await run(SearchFiles(workspace: workspace), ["query": .string("^# \\w+$"), "regex": .bool(true)])
        XCTAssertEqual(pattern.text, "notes/todo.md:1: # Todo")
    }

    func testFileToolsSayWhatIsWrong() async throws {
        try Data("one two one".utf8).write(to: root.appendingPathComponent("a.txt"))
        try Data([0xFF, 0xFE, 0x00]).write(to: root.appendingPathComponent("blob.bin"))
        let missing = await refusal(ReadFile(workspace: workspace), ["path": .string("nope.txt")])
        XCTAssertEqual(missing, "No file at `nope.txt`.")
        let binary = await refusal(ReadFile(workspace: workspace), ["path": .string("blob.bin")])
        XCTAssertTrue(binary.contains("not UTF-8"), binary)
        let twice = await refusal(EditFile(workspace: workspace), ["path": .string("a.txt"), "old_text": .string("one"), "new_text": .string("1")])
        XCTAssertTrue(twice.contains("occurs 2 times"), twice)
        let all = try await run(EditFile(workspace: workspace), ["path": .string("a.txt"), "old_text": .string("one"), "new_text": .string("1"), "replace_all": .bool(true)])
        XCTAssertTrue(all.text.contains("2 replacements"))
        let absent = await refusal(EditFile(workspace: workspace), ["path": .string("a.txt"), "old_text": .string("three"), "new_text": .string("3")])
        XCTAssertTrue(absent.contains("was not found"), absent)
        let noPath = await refusal(WriteFile(workspace: workspace), ["content": .string("x")])
        XCTAssertEqual(noPath, "Missing required string argument `path`.")
        let big = await refusal(WriteFile(workspace: workspace), ["path": .string("big.txt"), "content": .string(String(repeating: "x", count: WorkspaceTools.maxWriteBytes + 1))])
        XCTAssertTrue(big.contains("byte limit"), big)
        let folder = await refusal(WriteFile(workspace: workspace), ["path": .string(""), "content": .string("x")])
        XCTAssertTrue(folder.contains("Name a file"), folder)
    }

    // MARK: http_fetch

    func testFetchReturnsAPagesReadableText() async throws {
        let http = ScriptedModelHTTP()
        http.queue(headers: ["content-type": "text/html; charset=utf-8"], body: "<html><head><title>T</title><script>alert(1)</script></head><body><h1>Hello</h1><p>World &amp; all</p></body></html>")
        let output = try await run(FetchTool(http: http), ["url": .string("https://example.com/page")])
        XCTAssertEqual(output.text, "HTTP 200 from https://example.com/page (text/html; charset=utf-8)\n\nHello\n\nWorld & all")
        XCTAssertNil(output.presentation)
        let sent = try XCTUnwrap(http.asked.first)
        XCTAssertEqual(sent.method, "GET")
        // Nothing of the app goes with it.
        XCTAssertEqual(Set(sent.headers.keys), ["Accept", "User-Agent"])
    }

    func testFetchRefusesWhatIsNotTheWeb() async throws {
        let tool = FetchTool(http: ScriptedModelHTTP())
        for url in ["file:///etc/passwd", "ftp://example.com/a", "data:text/plain,hi", "javascript:alert(1)", "example.com", ""] {
            let message = await refusal(tool, ["url": .string(url)])
            XCTAssertTrue(message.contains("not an http or https address"), url)
        }
        _ = await refusal(tool, ["url": .string("https://example.com"), "method": .string("DELETE")])
        _ = await refusal(tool, ["url": .string("https://example.com"), "body": .string("x")])
    }

    func testFetchFollowsRedirectsWithoutCarryingHeadersToAnotherHost() async throws {
        let http = ScriptedModelHTTP()
        http.queue(status: 302, headers: ["location": "/next"], body: "")
        http.queue(status: 307, headers: ["location": "https://other.example/landing"], body: "")
        http.queue(headers: ["content-type": "application/json"], body: #"{"ok":true}"#)
        let output = try await run(FetchTool(http: http), [
            "url": .string("https://example.com/start"), "method": .string("POST"), "body": .string("payload"),
            "headers": .object(["X-Token": .string("abc")]),
        ])
        XCTAssertTrue(output.text.hasSuffix(#"{"ok":true}"#), output.text)
        XCTAssertEqual(http.asked.map(\.url.absoluteString), ["https://example.com/start", "https://example.com/next", "https://other.example/landing"])
        // 302 fetches the new address; 307 would repeat, but there is nothing left to repeat.
        XCTAssertEqual(http.asked.map(\.method), ["POST", "GET", "GET"])
        XCTAssertEqual(http.asked[1].headers["X-Token"], "abc")
        XCTAssertNil(http.asked[2].headers["X-Token"])
        XCTAssertNil(http.asked[1].body)

        let loop = ScriptedModelHTTP()
        for _ in 0..<10 { loop.queue(status: 301, headers: ["location": "https://example.com/again"], body: "") }
        let message = await refusal(FetchTool(http: loop), ["url": .string("https://example.com/again")])
        XCTAssertTrue(message.contains("redirected more than"), message)
        let escape = ScriptedModelHTTP()
        escape.queue(status: 302, headers: ["location": "file:///etc/passwd"], body: "")
        _ = await refusal(FetchTool(http: escape), ["url": .string("https://example.com/")])
    }

    func testFetchIsBoundedInSizeAndTime() async throws {
        let http = ScriptedModelHTTP()
        http.queue(headers: ["content-type": "text/plain"], body: String(repeating: "a", count: 5000))
        var tool = FetchTool(http: http)
        tool.maxBytes = 1000
        let output = try await run(tool, ["url": .string("https://example.com/big")])
        XCTAssertTrue(output.text.contains(String(repeating: "a", count: 1000) + "\n[cut: the answer was longer]"), String(output.text.suffix(60)))
        XCTAssertFalse(output.text.contains(String(repeating: "a", count: 1001)))

        let slow = ScriptedModelHTTP()
        slow.queue(.init(chunks: [Data("partial".utf8)], hangs: true))
        var hurried = FetchTool(http: slow)
        hurried.maxSeconds = 0.2
        let started = ContinuousClock.now
        let message = await refusal(hurried, ["url": .string("https://example.com/slow")])
        XCTAssertTrue(message.contains("No answer within"), message)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(3))

        let image = ScriptedModelHTTP()
        image.queue(headers: ["content-type": "image/png"], body: "PNGDATA")
        let binary = try await run(FetchTool(http: image), ["url": .string("https://example.com/a.png")])
        XCTAssertTrue(binary.text.hasSuffix("[7 bytes of binary content not shown]"), binary.text)
    }

    // MARK: js_eval

    #if canImport(JavaScriptCore)
    func testScriptRunsAndPrints() async throws {
        let output = try await run(ScriptTool(), ["code": .string("console.log('sum', {a: 1}); [1, 2, 3].reduce((a, b) => a + b, 0)")])
        XCTAssertEqual(output.text, "sum {\"a\":1}\n=> 6")
        let object = try await run(ScriptTool(), ["code": .string("({ok: true, n: [1, 2]})")])
        XCTAssertEqual(object.text, "=> {\"ok\":true,\"n\":[1,2]}")
        let nothing = try await run(ScriptTool(), ["code": .string("var x = 1;")])
        XCTAssertEqual(nothing.text, "=> undefined")
        let thrown = await refusal(ScriptTool(), ["code": .string("console.log('before'); throw new Error('boom')")])
        XCTAssertEqual(thrown, "Error: boom\nIt printed:\nbefore")
        let syntax = await refusal(ScriptTool(), ["code": .string("let = ;")])
        XCTAssertTrue(syntax.contains("SyntaxError"), syntax)
    }

    func testScriptHasNothingOfTheAppOrTheDevice() async throws {
        let names = ["fetch", "XMLHttpRequest", "require", "process", "setTimeout", "setInterval", "importScripts", "WebSocket", "__print", "window", "document", "navigator", "localStorage"]
        let code = "JSON.stringify([" + names.map { "typeof \($0)" }.joined(separator: ",") + "])"
        let output = try await run(ScriptTool(), ["code": .string(code)])
        XCTAssertEqual(output.text, "=> [" + names.map { _ in "\"undefined\"" }.joined(separator: ",") + "]")
        // Nothing on its global object is the app's: no bridge function is left there.
        let globals = try await run(ScriptTool(), ["code": .string("Object.getOwnPropertyNames(globalThis).filter(function (n) { return /print|swift|objc|happy|agent|keychain/i.test(n); }).join(',')")])
        XCTAssertEqual(globals.text, "=> ")
        // What a script can call of `console` is a plain function, not a native object's method.
        let log = try await run(ScriptTool(), ["code": .string("Object.keys(console).sort().join(',')")])
        XCTAssertEqual(log.text, "=> debug,error,info,log,warn")
    }

    func testScriptIsStoppedAtItsTimeLimit() async throws {
        let started = ContinuousClock.now
        let message = await refusal(ScriptTool(), ["code": .string("console.log('spinning'); while (true) {}"), "timeout_seconds": .number(1)])
        let took = ContinuousClock.now - started
        XCTAssertEqual(message, "The script was stopped after 1 second.\nIt printed:\nspinning")
        XCTAssertGreaterThan(took, .milliseconds(800))
        XCTAssertLessThan(took, .seconds(4))
        // Catching can't keep it alive.
        let caught = await refusal(ScriptTool(), ["code": .string("while (true) { try { while (true) {} } catch (e) {} }"), "timeout_seconds": .number(1)])
        XCTAssertTrue(caught.hasPrefix("The script was stopped"), caught)
    }

    func testScriptStopsWhenItsCallIsCancelled() async throws {
        let started = ContinuousClock.now
        let task = Task { try await ScriptTool().run(.object(["code": .string("while (true) {}"), "timeout_seconds": .number(10)])) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("a cancelled script has no answer")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(3))
    }
    #endif

    // MARK: delegate_to_computer

    func testDelegateSaysPlainlyWhenNoComputerIsPaired() async throws {
        let computers = ScriptedComputers()
        let tool = DelegateTool(directory: computers)
        let listed = try await run(tool, [:])
        XCTAssertEqual(listed.text, DelegateTool.nonePaired)
        let message = await refusal(tool, ["prompt": .string("run the tests")])
        XCTAssertEqual(message, DelegateTool.nonePaired)
        XCTAssertTrue(message.contains("No computer is paired"))
        XCTAssertTrue(computers.ran.isEmpty)
    }

    func testDelegateListsChoosesAndBringsTheAnswerBack() async throws {
        let computers = ScriptedComputers()
        computers.list = [PairedComputer(id: "direct-1", name: "Studio Mac"), PairedComputer(id: "direct-2", name: "GPU PC"), PairedComputer(id: "direct-3", name: "Old Mac", usable: false)]
        computers.answer = .success("42 tests passed.")
        let tool = DelegateTool(directory: computers)
        let listed = try await run(tool, [:])
        XCTAssertEqual(listed.text, "Paired computers:\n- Studio Mac (id: direct-1)\n- GPU PC (id: direct-2)\n- Old Mac (id: direct-3) [needs pairing again]")
        let unsaid = await refusal(tool, ["prompt": .string("run the tests")])
        XCTAssertTrue(unsaid.hasPrefix("More than one computer is paired."), unsaid)
        let output = try await run(tool, ["computer": .string("gpu"), "prompt": .string("  run the tests  ")])
        XCTAssertEqual(output.text, "GPU PC answered:\n\n42 tests passed.")
        XCTAssertEqual(computers.ran.map(\.computer), ["direct-2"])
        XCTAssertEqual(computers.ran.map(\.prompt), ["run the tests"])
        _ = try await run(tool, ["computer": .string("direct-1"), "prompt": .string("x")])
        XCTAssertEqual(computers.ran.last?.computer, "direct-1")
        let twoMacs = await refusal(tool, ["computer": .string("mac"), "prompt": .string("x")])
        XCTAssertTrue(twoMacs.hasPrefix("More than one paired computer matches"), twoMacs)
        let unknown = await refusal(tool, ["computer": .string("Laptop"), "prompt": .string("x")])
        XCTAssertTrue(unknown.hasPrefix("No paired computer is called `Laptop`."), unknown)
        let revoked = await refusal(tool, ["computer": .string("Old Mac"), "prompt": .string("x")])
        XCTAssertTrue(revoked.contains("no longer paired"), revoked)
        computers.answer = .failure(PhoneToolFailure("The computer's agent failed: out of usage"))
        let failed = await refusal(tool, ["computer": .string("Studio Mac"), "prompt": .string("x")])
        XCTAssertEqual(failed, "The computer's agent failed: out of usage")
    }
}
