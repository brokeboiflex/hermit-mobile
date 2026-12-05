import Foundation
import HappyWire

// The person's Bible on the computer the phone is connected to (happy-agent
// `API.md`, "Bible"), field for field as
// `happy-agent-client/sources/protocol/bible.ts` has it, and its files
// through the routes the API's Files section describes. A field the daemon
// may send as `null` is required here too: only `null` is nil, and a
// missing one is an answer this app does not read.

/// A file over 50 MB that stays out of the repository.
public struct BibleSkippedFile: Decodable, Equatable, Sendable {
    /// Relative to the Bible folder, `/`-separated.
    public var path: String
    public var size: Int64

    public init(path: String, size: Int64) { self.path = path; self.size = size }
}

/// Where the Bible stands on the computer: `GET /v0/bible`, and a
/// `bible.updated` event's payload.
public struct BibleStatus: Decodable, Equatable, Sendable {
    /// The repository's URL; nil when this computer has no Bible.
    public var remote: String?
    /// The Bible folder on the computer, whether or not it exists yet.
    public var path: String
    /// `disconnected`, `cloning`, `syncing`, `synced`, `merging` or
    /// `failed`; a newer computer may name more (`BibleSyncState`).
    public var state: String
    /// The commit the computer's copy is at; nil before it has one.
    public var head: String?
    /// Epoch milliseconds when the copy last came to match the repository.
    public var syncedAt: Int64?
    /// One sentence a person can act on, while `failed`.
    public var error: String?
    /// The task whose agent merges a conflict, while `merging`.
    public var mergeTaskId: String?
    public var skipped: [BibleSkippedFile]
    /// Epoch milliseconds of the last change to any other field: greater is newer.
    public var updatedAt: Int64

    enum CodingKeys: String, CodingKey { case remote, path, state, head, syncedAt, error, mergeTaskId, skipped, updatedAt }

    public init(remote: String?, path: String, state: String, head: String?, syncedAt: Int64?, error: String?, mergeTaskId: String?,
                skipped: [BibleSkippedFile], updatedAt: Int64) {
        self.remote = remote; self.path = path; self.state = state; self.head = head; self.syncedAt = syncedAt
        self.error = error; self.mergeTaskId = mergeTaskId; self.skipped = skipped; self.updatedAt = updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        remote = try values.decode(String?.self, forKey: .remote)
        path = try values.decode(String.self, forKey: .path)
        state = try values.decode(String.self, forKey: .state)
        head = try values.decode(String?.self, forKey: .head)
        syncedAt = try values.decode(Int64?.self, forKey: .syncedAt)
        error = try values.decode(String?.self, forKey: .error)
        mergeTaskId = try values.decode(String?.self, forKey: .mergeTaskId)
        skipped = try values.decode([BibleSkippedFile].self, forKey: .skipped)
        updatedAt = try values.decode(Int64.self, forKey: .updatedAt)
    }
}

/// `{ "bible": <status> }`, the answer of `GET /v0/bible` and the payload
/// of `bible.updated`.
public struct BibleStatusResponse: Decodable, Equatable, Sendable {
    public var bible: BibleStatus
}

/// What a status's `state` means to the phone. A state a newer computer
/// names is shown as `syncing`, as the API asks.
public enum BibleSyncState: Equatable, Sendable {
    case disconnected, cloning, syncing, synced, merging, failed

    public init(_ state: String) {
        switch state {
        case "disconnected": self = .disconnected
        case "cloning": self = .cloning
        case "synced": self = .synced
        case "merging": self = .merging
        case "failed": self = .failed
        default: self = .syncing
        }
    }
}

/// One entry of a Bible folder, as `GET /v0/bible/file-tree` lists it.
public struct BibleTreeEntry: Decodable, Equatable, Sendable {
    public var name: String
    /// Relative to the Bible folder, `/`-separated.
    public var path: String
    /// `file`, `directory`, `symlink` or `other`.
    public var type: String
    /// Bytes; 0 for a folder.
    public var size: Int64
    /// Epoch milliseconds.
    public var modified: Int64

    public init(name: String, path: String, type: String, size: Int64, modified: Int64) {
        self.name = name; self.path = path; self.type = type; self.size = size; self.modified = modified
    }

    public var isFolder: Bool { type == "directory" }
}

/// One page of a folder: sorted by name, and where the next one starts.
public struct BibleTreePage: Decodable, Equatable, Sendable {
    public var entries: [BibleTreeEntry]
    public var nextCursor: String?

    enum CodingKeys: String, CodingKey { case entries, nextCursor }

    public init(entries: [BibleTreeEntry], nextCursor: String?) { self.entries = entries; self.nextCursor = nextCursor }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        entries = try values.decode([BibleTreeEntry].self, forKey: .entries)
        nextCursor = try values.decode(String?.self, forKey: .nextCursor)
    }
}

/// `PUT /v0/bible/file`'s body. `expectedHash` is always sent: `null`
/// asks that the file not exist yet.
private struct BibleFileWrite: Encodable {
    var path: String
    var content: String
    var expectedHash: String?

    enum CodingKeys: String, CodingKey { case path, content, expectedHash }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(path, forKey: .path)
        try values.encode(content, forKey: .content)
        try values.encode(expectedHash, forKey: .expectedHash)
    }
}

extension AgentClient {
    /// Whether the computer keeps a Bible (`capabilities.bible`): the
    /// routes below are asked only then.
    public func servesBible() async throws -> Bool {
        try await served()["capabilities"]?["bible"]?.boolValue == true
    }

    public func bible() async throws -> BibleStatus {
        try await decode(BibleStatusResponse.self, "GET", "/v0/bible").bible
    }

    /// One page of the folder at `path` (`""`: the Bible's own).
    public func bibleTree(_ path: String, cursor: String? = nil, limit: Int) async throws -> BibleTreePage {
        var query = ["limit=\(limit)"]
        if !path.isEmpty { query.append("path=\(Self.escape(path))") }
        if let cursor { query.append("cursor=\(Self.escape(cursor))") }
        return try await decode(BibleTreePage.self, "GET", "/v0/bible/file-tree?" + query.joined(separator: "&"))
    }

    /// The file at `path`, its bytes and the sha256 a write compares against.
    public func bibleFile(_ path: String) async throws -> (content: Data, hash: String) {
        struct Response: Decodable { var content: String; var hash: String }
        let response = try await send("GET", "/v0/bible/file?path=\(Self.escape(path))", category: .file)
        guard let read = try? JSONDecoder().decode(Response.self, from: response.body),
              let content = Data(base64Encoded: read.content) else { throw AgentClientError.invalidResponse }
        return (content, read.hash)
    }

    /// Writes `content` to `path`; `expectedHash` nil creates it, and a
    /// file already there answers `409 hash_mismatch`. The new sha256.
    public func writeBibleFile(_ path: String, content: Data, expectedHash: String?) async throws -> String {
        struct Response: Decodable { var hash: String }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let body = try encoder.encode(BibleFileWrite(path: path, content: content.base64EncodedString(), expectedHash: expectedHash))
        let response = try await send("PUT", "/v0/bible/file", raw: body, headers: ["Content-Type": "application/json"], category: .file)
        guard let written = try? JSONDecoder().decode(Response.self, from: response.body) else { throw AgentClientError.invalidResponse }
        return written.hash
    }
}
