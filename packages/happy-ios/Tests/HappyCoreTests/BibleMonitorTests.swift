import Foundation
import HappyWire
import XCTest
@testable import HappyCore

/// A computer's health, Bible status, folders and file writes as
/// happy-agent `API.md`'s "Bible" and Files have them, answered from what a
/// test sets; the event stream is the store's, fed by the test.
private actor BibleComputer: AgentTransport {
    private(set) var requests: [String] = []
    private(set) var writes: [JSONValue] = []
    private var health = #"{"ready":true,"capabilities":{"bible":true}}"#
    private var status: HTTP1Response?
    /// Each folder's listing, by its path (`""` the Bible's own).
    private var folders: [String: HTTP1Response] = [:]
    /// Paths already in the Bible: a create there is refused.
    private var taken: Set<String> = []
    private var refusal: HTTP1Response?

    func serve(bible: Bool) { health = bible ? #"{"ready":true,"capabilities":{"bible":true}}"# : #"{"ready":true,"capabilities":{"mesh":true}}"# }
    func answerStatus(_ json: String?, status code: Int = 200) { status = json.map { HTTP1Response(status: code, body: Data($0.utf8)) } }
    func list(_ folder: String, _ json: String, status: Int = 200) { folders[folder] = HTTP1Response(status: status, body: Data(json.utf8)) }
    func take(_ path: String) { taken.insert(path) }
    func refuseWrites(_ status: Int, _ json: String) { refusal = HTTP1Response(status: status, body: Data(json.utf8)) }

    func request(method: String, path: String, credential: String, body: Data?, headers: [String: String]) async throws -> HTTP1Response {
        requests.append("\(method) \(path)")
        let route = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? path
        switch (method, route) {
        case ("GET", "/v0/health"):
            return HTTP1Response(status: 200, body: Data(health.utf8))
        case ("GET", "/v0/bible"):
            guard let status else { throw URLError(.notConnectedToInternet) }
            return status
        case ("GET", "/v0/bible/file-tree"):
            let folder = URLComponents(string: "http://computer" + path)?.queryItems?.first { $0.name == "path" }?.value ?? ""
            return folders[folder] ?? HTTP1Response(status: 404, body: Data(#"{"error":"No such folder.","code":"not_found"}"#.utf8))
        case ("PUT", "/v0/bible/file"):
            let write = try JSONValue.decode(body ?? Data())
            writes.append(write)
            if let refusal { return refusal }
            let target = write["path"]?.stringValue ?? ""
            if taken.contains(target), write["expectedHash"] == .null {
                return HTTP1Response(status: 409, body: Data(#"{"error":"The file already exists.","code":"hash_mismatch","hash":"abc"}"#.utf8))
            }
            taken.insert(target)
            return HTTP1Response(status: 200, body: Data(#"{"hash":"0f0f"}"#.utf8))
        default:
            return HTTP1Response(status: 404)
        }
    }
    func stream(path: String, credential: String, headers: [String: String]) async throws -> HTTP1Stream { throw URLError(.notConnectedToInternet) }
    func reset() async {}
    func close() async {}
}

/// What the page was handed, in order.
private final class Handed: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bible] = []
    func add(_ value: Bible) { lock.withLock { values.append(value) } }
    var all: [Bible] { lock.withLock { values } }
    var last: Bible? { all.last }
}

/// `BibleMonitor`: the status and one folder read when a page follows
/// them, the status replaced by each `bible.updated` whose `updatedAt` is
/// greater, the folder read again when the Bible's `files.updated` names
/// something in it; and `saveToBibleInbox`, which never writes over a file.
final class BibleMonitorTests: XCTestCase {
    /// The status as `GET /v0/bible` answers it.
    private static func status(state: String = "synced", remote: String? = "git@github.com:steve/bible.git", updatedAt: Int = 1_755_400_000_000, error: String? = nil) -> String {
        let remote = remote.map { #""\#($0)""# } ?? "null"
        let error = error.map { #""\#($0)""# } ?? "null"
        return #"{"remote":\#(remote),"path":"/Users/steve/Happy/Bible","state":"\#(state)","head":"9c2f1e7","syncedAt":1755400000000,"error":\#(error),"mergeTaskId":null,"skipped":[{"path":"files/raw/take-3.mov","size":734003200}],"updatedAt":\#(updatedAt)}"#
    }

    private static func listing(_ names: [String], in folder: String = "") -> String {
        let entries = names.map { name in
            let path = folder.isEmpty ? name : "\(folder)/\(name)"
            let type = name.contains(".") ? "file" : "directory"
            return #"{"name":"\#(name)","path":"\#(path)","type":"\#(type)","size":\#(type == "file" ? 120 : 0),"modified":1755400000000}"#
        }
        return #"{"entries":[\#(entries.joined(separator: ","))],"nextCursor":null}"#
    }

    private static func event(_ type: String, _ payload: String) throws -> JSONValue {
        .object(["cursor": .string("c"), "type": .string(type), "occurredAt": .number(1), "payload": try JSONValue.decode(Data(payload.utf8))])
    }

    private struct Rig {
        let computer: BibleComputer
        let store: Store
        let monitor: BibleMonitor
        let handed: Handed
    }

    private func rig(_ computer: BibleComputer, folder: String = "") async -> Rig {
        let client = AgentClient(transport: computer, token: "device-token")
        let store = Store(client: client)
        let monitor = BibleMonitor(client: client, store: store, path: folder)
        let handed = Handed()
        let stream = await monitor.follow()
        let following = Task { for await next in stream { handed.add(next) } }
        addTeardownBlock { following.cancel() }
        return Rig(computer: computer, store: store, monitor: monitor, handed: handed)
    }

    private func until(_ what: String, _ condition: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("never: \(what)", file: file, line: line)
    }

    private func state(_ bible: Bible?) -> String? {
        if case .ready(let status)? = bible?.status { return status.state }
        return nil
    }

    private func names(_ bible: Bible?) -> [String]? {
        if case .ready(let entries, _)? = bible?.folder { return entries.map(\.name) }
        return nil
    }

    func testTheStatusAndTheFolderAreReadWhenAPageFollows() async throws {
        let computer = BibleComputer()
        await computer.answerStatus(#"{"bible":\#(Self.status())}"#)
        await computer.list("", Self.listing(["inbox", "notes", "RULES.md"]))
        let rig = await rig(computer)
        try await until("the folder") { self.names(rig.handed.last) != nil }
        XCTAssertEqual(state(rig.handed.last), "synced")
        XCTAssertEqual(names(rig.handed.last), ["inbox", "notes", "RULES.md"])
        if case .ready(let status)? = rig.handed.last?.status {
            XCTAssertEqual(status.skipped, [BibleSkippedFile(path: "files/raw/take-3.mov", size: 734_003_200)])
            XCTAssertEqual(BibleSyncState(status.state), .synced)
        }
        let requests = await computer.requests
        XCTAssertEqual(requests, ["GET /v0/health", "GET /v0/bible", "GET /v0/bible/file-tree?limit=500"], "health first; nothing is polled")
    }

    /// Without `capabilities.bible` the routes are never asked.
    func testAComputerThatKeepsNoBibleIsNotAsked() async throws {
        let computer = BibleComputer()
        await computer.serve(bible: false)
        let rig = await rig(computer)
        try await until("unavailable") { rig.handed.last?.status == .unavailable }
        let requests = await computer.requests
        XCTAssertEqual(requests, ["GET /v0/health"])
    }

    /// A status a newer computer names comes out as syncing.
    func testAStateTheAppDoesNotKnowIsSyncing() {
        XCTAssertEqual(BibleSyncState("pruning"), .syncing)
        XCTAssertEqual(BibleSyncState("merging"), .merging)
        XCTAssertEqual(BibleSyncState("disconnected"), .disconnected)
    }

    /// Each event is the whole status: the greater `updatedAt` replaces the
    /// one held, an older one is a late arrival.
    func testAnEventReplacesTheStatusOnlyWhenItIsNewer() async throws {
        let computer = BibleComputer()
        await computer.answerStatus(#"{"bible":\#(Self.status(updatedAt: 5))}"#)
        await computer.list("", Self.listing(["notes"]))
        let rig = await rig(computer)
        try await until("the folder") { self.names(rig.handed.last) != nil }
        await rig.store.externalEvent(try Self.event("bible.updated", #"{"bible":\#(Self.status(state: "syncing", updatedAt: 7))}"#))
        try await until("syncing") { self.state(rig.handed.last) == "syncing" }
        await rig.store.externalEvent(try Self.event("bible.updated", #"{"bible":\#(Self.status(state: "failed", updatedAt: 6, error: "Couldn't push."))}"#))
        await rig.store.externalEvent(try Self.event("bible.updated", #"{"bible":{"state":"failed"}}"#))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(state(rig.handed.last), "syncing", "an older status, or one that isn't a status, changes nothing")
        let requests = await computer.requests
        XCTAssertEqual(requests.filter { $0 == "GET /v0/bible" }.count, 1, "events carry the status: nothing is read again")
    }

    /// The Bible's `files.updated` naming something in the folder reads it
    /// again; another workspace's, or another folder's, doesn't.
    func testTheFolderIsReadAgainWhenItsFilesChange() async throws {
        let computer = BibleComputer()
        await computer.answerStatus(#"{"bible":\#(Self.status())}"#)
        await computer.list("inbox", Self.listing(["call.md"], in: "inbox"))
        let rig = await rig(computer, folder: "inbox")
        try await until("the folder") { self.names(rig.handed.last) == ["call.md"] }
        await computer.list("inbox", Self.listing(["call.md", "written-on-the-computer.md"], in: "inbox"))
        await rig.store.externalEvent(try Self.event("files.updated", #"{"workspaceId":"k2h4j5l6","paths":["inbox/written-on-the-computer.md"]}"#))
        await rig.store.externalEvent(try Self.event("files.updated", #"{"workspaceId":"bible","paths":["notes/plan.md"]}"#))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(names(rig.handed.last), ["call.md"])
        await rig.store.externalEvent(try Self.event("files.updated", #"{"workspaceId":"bible","paths":["inbox/written-on-the-computer.md"]}"#))
        try await until("the new file") { self.names(rig.handed.last) == ["call.md", "written-on-the-computer.md"] }
        // No paths: the computer couldn't say which, so any may have changed.
        await computer.list("inbox", Self.listing(["call.md"], in: "inbox"))
        await rig.store.externalEvent(try Self.event("files.updated", #"{"workspaceId":"bible","paths":null}"#))
        try await until("read again") { self.names(rig.handed.last) == ["call.md"] }
    }

    /// Before the first copy the folder is not there yet (`409`); the copy
    /// made, the status says so and the folder is read.
    func testTheFolderIsReadOnceTheFirstCopyIsMade() async throws {
        let computer = BibleComputer()
        await computer.answerStatus(#"{"bible":\#(Self.status(state: "cloning", updatedAt: 1))}"#)
        await computer.list("", #"{"error":"The Bible has not been cloned yet.","code":"conflict"}"#, status: 409)
        let rig = await rig(computer)
        try await until("not ready") { rig.handed.last?.folder == .notReady }
        await computer.list("", Self.listing(["RULES.md"]))
        await rig.store.externalEvent(try Self.event("bible.updated", #"{"bible":\#(Self.status(updatedAt: 2))}"#))
        try await until("the folder") { self.names(rig.handed.last) == ["RULES.md"] }
    }

    /// A first read that fails says so in the computer's words.
    func testAFailedReadKeepsTheComputersWords() async throws {
        let computer = BibleComputer()
        await computer.answerStatus(#"{"error":"The Bible folder is not readable.","code":"internal"}"#, status: 500)
        let rig = await rig(computer)
        try await until("failed") { rig.handed.last?.status == .failed("The Bible folder is not readable.") }
    }

    // MARK: Saving into the inbox

    func testANoteIsNamedAfterItsTitle() {
        XCTAssertEqual(BibleInbox.noteName("Groceries for Sunday"), "groceries-for-sunday.md")
        XCTAssertEqual(BibleInbox.noteName("  Café — plans, 2027!  "), "cafe-plans-2027.md")
        XCTAssertEqual(BibleInbox.noteName("…"), "note.md")
        XCTAssertEqual(BibleInbox.noteText(title: " Groceries ", body: "- Bread\n"), "# Groceries\n\n- Bread\n")
        XCTAssertEqual(BibleInbox.noteText(title: "Empty", body: "  "), "# Empty\n")
        XCTAssertEqual(BibleInbox.name("photo.jpg", attempt: 3), "photo-3.jpg")
        XCTAssertEqual(BibleInbox.name("README", attempt: 2), "README-2")
        XCTAssertEqual(BibleInbox.fileName("a/b:c"), "a-b-c")
    }

    /// Every save asks that the file not exist yet (`expectedHash: null`);
    /// a name taken goes on to `-2`, `-3`.
    func testASaveNeverWritesOverAFile() async throws {
        let computer = BibleComputer()
        await computer.take("inbox/groceries.md")
        await computer.take("inbox/groceries-2.md")
        let client = AgentClient(transport: computer, token: "device-token")
        let path = try await client.saveToBibleInbox("groceries.md", content: Data("# Groceries\n".utf8))
        XCTAssertEqual(path, "inbox/groceries-3.md")
        let writes = await computer.writes
        XCTAssertEqual(writes.map { $0["path"]?.stringValue }, ["inbox/groceries.md", "inbox/groceries-2.md", "inbox/groceries-3.md"])
        XCTAssertTrue(writes.allSatisfy { $0["expectedHash"] == .null }, "every write asks for a new file")
        XCTAssertEqual(writes.last?["content"]?.stringValue, Data("# Groceries\n".utf8).base64EncodedString())
    }

    /// Over 50 MB is refused on the phone; what the computer refuses comes
    /// back with its own words.
    func testARefusalIsTheComputers() async throws {
        let computer = BibleComputer()
        let client = AgentClient(transport: computer, token: "device-token")
        do {
            _ = try await client.saveToBibleInbox("big.mov", content: Data(count: Int(BibleInbox.largest) + 1))
            XCTFail("over 50 MB was sent")
        } catch {
            XCTAssertEqual(error as? BibleInbox.Refusal, .tooLarge)
        }
        let sent = await computer.writes
        XCTAssertTrue(sent.isEmpty)
        await computer.refuseWrites(409, #"{"error":"No Bible is connected on this computer.","code":"conflict"}"#)
        do {
            _ = try await client.saveToBibleInbox("note.md", content: Data("x".utf8))
            XCTFail("a refused write saved")
        } catch {
            XCTAssertEqual(Store.describe(error), "No Bible is connected on this computer.")
        }
    }
}
