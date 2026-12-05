import Foundation
import HappyWire
import XCTest
@testable import HappyCore

/// A computer that takes Bible file writes as `PUT /v0/bible/file` does,
/// a name already there refused as `409 hash_mismatch`, and keeps each
/// body it was sent.
private actor InboxComputer: AgentTransport {
    private(set) var bodies: [Data] = []
    private var taken: Set<String> = []
    private var refusal: HTTP1Response?

    func take(_ path: String) { taken.insert(path) }
    func refuse(_ status: Int, _ json: String) { refusal = HTTP1Response(status: status, body: Data(json.utf8)) }

    func request(method: String, path: String, credential: String, body: Data?, headers: [String: String]) async throws -> HTTP1Response {
        guard method == "PUT", path == "/v0/bible/file" else { return HTTP1Response(status: 404) }
        bodies.append(Data(body ?? Data()))
        if let refusal { return refusal }
        let write = try JSONValue.decode(body ?? Data())
        let target = write["path"]?.stringValue ?? ""
        if taken.contains(target), write["expectedHash"] == .null {
            return HTTP1Response(status: 409, body: Data(#"{"error":"The file already exists.","code":"hash_mismatch","hash":"abc"}"#.utf8))
        }
        taken.insert(target)
        return HTTP1Response(status: 200, body: Data(#"{"hash":"0f0f"}"#.utf8))
    }
    func stream(path: String, credential: String, headers: [String: String]) async throws -> HTTP1Stream { throw URLError(.notConnectedToInternet) }
    func reset() async {}
    func close() async {}
}

/// A file saved into the Bible's inbox is sent as the JSON the API takes,
/// its body written to disk a piece at a time (`BibleUploadBody`): the
/// same body a note's save sends, a taken name rewriting only its end.
final class BibleUploadTests: XCTestCase {
    private func file(_ bytes: Data, name: String = "trip-plan.pdf") throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(name)
        try bytes.write(to: url)
        return url
    }

    /// Bytes that are not all alike, across base64's pieces and their ends.
    private static func bytes(_ count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 7) })
    }

    func testAFileIsSentAsTheAPIsJSONAndATakenNameGoesOn() async throws {
        let content = Self.bytes(BibleUploadBody.piece * 2 + 1)
        let computer = InboxComputer()
        await computer.take("inbox/trip-plan.pdf")
        await computer.take("inbox/trip-plan-2.pdf")
        let client = AgentClient(transport: computer, token: "device-token")
        let path = try await client.saveToBibleInbox("trip-plan.pdf", file: try file(content))
        XCTAssertEqual(path, "inbox/trip-plan-3.pdf")
        let bodies = await computer.bodies
        XCTAssertEqual(bodies.count, 3)
        for (body, name) in zip(bodies, ["trip-plan.pdf", "trip-plan-2.pdf", "trip-plan-3.pdf"]) {
            let write = try JSONValue.decode(body)
            XCTAssertEqual(write, .object([
                "path": .string("inbox/\(name)"), "content": .string(content.base64EncodedString()), "expectedHash": .null,
            ]), name)
        }
    }

    /// The streamed body is the bytes a note's save would send, its keys
    /// in another order.
    func testTheStreamedBodyIsTheSameJSONAsANotes() async throws {
        let content = Data("# Groceries\n\nMilk, bread.\n".utf8)
        let notes = InboxComputer()
        _ = try await AgentClient(transport: notes, token: "t").saveToBibleInbox("groceries.md", content: content)
        let files = InboxComputer()
        _ = try await AgentClient(transport: files, token: "t").saveToBibleInbox("groceries.md", file: try file(content, name: "groceries.md"))
        let noteBodies = await notes.bodies, fileBodies = await files.bodies
        let note = try JSONValue.decode(XCTUnwrap(noteBodies.first))
        let streamed = try XCTUnwrap(fileBodies.first)
        XCTAssertEqual(try JSONValue.decode(streamed), note)
        XCTAssertEqual(String(decoding: streamed, as: UTF8.self),
                       #"{"content":"\#(content.base64EncodedString())","expectedHash":null,"path":"inbox/groceries.md"}"#)
    }

    /// An empty file, a name that needs escaping, and the progress heard:
    /// all of the last body tried.
    func testAnEmptyFileAndAnEscapedNameAndItsProgress() async throws {
        let computer = InboxComputer()
        let client = AgentClient(transport: computer, token: "t")
        let heard = Heard()
        let path = try await client.saveToBibleInbox(#"say "hi".txt"#, file: try file(Data(), name: "empty.txt")) { sent, total in heard.add(sent, total) }
        XCTAssertEqual(path, #"inbox/say "hi".txt"#)
        let bodies = await computer.bodies
        let body = try XCTUnwrap(bodies.first)
        XCTAssertEqual(String(decoding: body, as: UTF8.self), #"{"content":"","expectedHash":null,"path":"inbox/say \"hi\".txt"}"#)
        XCTAssertEqual(heard.last?.sent, body.count)
        XCTAssertEqual(heard.last?.total, body.count)
    }

    /// Over 50 MB is refused before a byte goes; what the computer refuses
    /// is said in its own words (`BibleInbox.Problem`).
    func testRefusals() async throws {
        let computer = InboxComputer()
        let client = AgentClient(transport: computer, token: "t")
        let big = try file(Data(), name: "take-3.mov")
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(BibleInbox.largest) + 1)
        try handle.close()
        do {
            _ = try await client.saveToBibleInbox("take-3.mov", file: big)
            XCTFail("over 50 MB was sent")
        } catch {
            XCTAssertEqual(BibleInbox.Problem(error), .tooLarge)
        }
        let sent = await computer.bodies
        XCTAssertTrue(sent.isEmpty)
        await computer.refuse(409, #"{"error":"No Bible is connected on this computer.","code":"conflict"}"#)
        do {
            _ = try await client.saveToBibleInbox("note.txt", file: try file(Data("x".utf8), name: "note.txt"))
            XCTFail("a refused write saved")
        } catch {
            XCTAssertEqual(BibleInbox.Problem(error), .words("No Bible is connected on this computer."))
        }
        XCTAssertEqual(BibleInbox.Problem(AgentClientError.status(409, code: "conflict", message: nil)), .notReady)
        XCTAssertEqual(BibleInbox.Problem(AgentClientError.status(413, code: "too_large", message: nil)), .tooLarge)
        XCTAssertEqual(BibleInbox.Problem(AgentClientError.status(403, code: "forbidden", message: nil)), .forbidden)
        XCTAssertEqual(BibleInbox.Problem(AgentClientError.status(500, code: nil, message: nil)), .refused)
        XCTAssertEqual(BibleInbox.Problem(AgentClientError.revoked), .revoked)
        XCTAssertEqual(BibleInbox.Problem(URLError(.timedOut)), .unreachable)
    }

    /// The body's folder goes once the save is done, saved or not.
    func testTheBodyIsRemovedAfter() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BibleUpload", isDirectory: true)
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        let client = AgentClient(transport: InboxComputer(), token: "t")
        _ = try await client.saveToBibleInbox("a.bin", file: try file(Self.bytes(1000), name: "a.bin"))
        let after = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        XCTAssertTrue(after.isSubset(of: before), "left \(after.subtracting(before))")
    }
}

private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(sent: Int, total: Int)] = []
    func add(_ sent: Int, _ total: Int) { lock.withLock { values.append((sent, total)) } }
    var last: (sent: Int, total: Int)? { lock.withLock { values.last } }
}
