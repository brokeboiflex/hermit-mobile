import Foundation
import GRDB
import HappyStore
import HappyWire

/// What the agent on this phone keeps: its conversations, their runs and
/// messages, the person's settings as the app writes them through the API,
/// and the agent's own configuration (which model service, which address,
/// which models it listed last). Never a key: those are in the Keychain
/// (`PhoneAgentKeys`).
///
/// One SQLite file of its own, opened on first use. Its migrations are
/// append-only: a registered one is never changed.
public final class PhoneAgentStore: Sendable {
    private let database: DatabaseQueue

    /// `url` nil keeps it in memory, for tests.
    public init(url: URL? = nil) throws {
        ThreadRules.assertOffMain()
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            database = try DatabaseQueue(path: url.path)
        } else {
            database = try DatabaseQueue()
        }
        var migrator = DatabaseMigrator()
        migrator.registerMigration("phone-agent-v1") { db in
            try db.execute(sql: """
                CREATE TABLE chat (agentId TEXT PRIMARY KEY NOT NULL, taskId TEXT NOT NULL UNIQUE, value BLOB NOT NULL);
                CREATE TABLE run (position INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL UNIQUE, agentId TEXT NOT NULL, value BLOB NOT NULL);
                CREATE INDEX run_agent ON run (agentId, position);
                CREATE TABLE message (position INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL UNIQUE, agentId TEXT NOT NULL, runId TEXT, value BLOB NOT NULL);
                CREATE INDEX message_agent ON message (agentId, position);
                CREATE TABLE setting (key TEXT PRIMARY KEY NOT NULL, value BLOB NOT NULL, version TEXT NOT NULL, updatedAt INTEGER NOT NULL);
                CREATE TABLE configuration (name TEXT PRIMARY KEY NOT NULL, value BLOB NOT NULL);
                """)
        }
        try migrator.migrate(database)
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }

    // MARK: Chats

    /// Every conversation, archived ones included, oldest first.
    public func chats() throws -> [PhoneChat] {
        ThreadRules.assertOffMain()
        return try database.read { db in
            try Data.fetchAll(db, sql: "SELECT value FROM chat").map { try Self.decode(PhoneChat.self, $0) }
        }.sorted { ($0.createdAt, $0.agentId) < ($1.createdAt, $1.agentId) }
    }

    public func chat(agentId: String) throws -> PhoneChat? {
        ThreadRules.assertOffMain()
        return try database.read { db in
            try Data.fetchOne(db, sql: "SELECT value FROM chat WHERE agentId = ?", arguments: [agentId]).map { try Self.decode(PhoneChat.self, $0) }
        }
    }

    public func chat(taskId: String) throws -> PhoneChat? {
        ThreadRules.assertOffMain()
        return try database.read { db in
            try Data.fetchOne(db, sql: "SELECT value FROM chat WHERE taskId = ?", arguments: [taskId]).map { try Self.decode(PhoneChat.self, $0) }
        }
    }

    public func save(_ chat: PhoneChat) throws {
        ThreadRules.assertOffMain()
        let value = try Self.encode(chat)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO chat (agentId, taskId, value) VALUES (?, ?, ?)
                ON CONFLICT(agentId) DO UPDATE SET value = excluded.value
                """, arguments: [chat.agentId, chat.taskId, value])
        }
    }

    // MARK: Runs and messages

    /// The agent's runs, oldest first.
    public func runs(agentId: String) throws -> [PhoneRun] {
        ThreadRules.assertOffMain()
        return try database.read { db in
            try Data.fetchAll(db, sql: "SELECT value FROM run WHERE agentId = ? ORDER BY position", arguments: [agentId]).map { try Self.decode(PhoneRun.self, $0) }
        }
    }

    /// Every run still marked running, in any conversation: what a launch
    /// finds of turns the last one never finished.
    public func runningRuns() throws -> [PhoneRun] {
        ThreadRules.assertOffMain()
        return try database.read { db in
            try Data.fetchAll(db, sql: "SELECT value FROM run ORDER BY position").map { try Self.decode(PhoneRun.self, $0) }
        }.filter { $0.status == .running }
    }

    /// A new run takes the next place; one already kept keeps its own.
    public func save(_ run: PhoneRun) throws {
        ThreadRules.assertOffMain()
        let value = try Self.encode(run)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO run (id, agentId, value) VALUES (?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET value = excluded.value
                """, arguments: [run.id, run.agentId, value])
        }
    }

    /// The agent's messages in the order they were made, those not yet
    /// taken up by a run included.
    public func messages(agentId: String) throws -> [PhoneMessage] {
        ThreadRules.assertOffMain()
        return try database.read { db in
            try Data.fetchAll(db, sql: "SELECT value FROM message WHERE agentId = ? ORDER BY position", arguments: [agentId]).map { try Self.decode(PhoneMessage.self, $0) }
        }
    }

    public func message(id: String) throws -> PhoneMessage? {
        ThreadRules.assertOffMain()
        return try database.read { db in
            try Data.fetchOne(db, sql: "SELECT value FROM message WHERE id = ?", arguments: [id]).map { try Self.decode(PhoneMessage.self, $0) }
        }
    }

    /// A new message takes the next place; one already kept keeps its own.
    public func save(_ message: PhoneMessage) throws {
        ThreadRules.assertOffMain()
        let value = try Self.encode(message)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO message (id, agentId, runId, value) VALUES (?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET runId = excluded.runId, value = excluded.value
                """, arguments: [message.id, message.agentId, message.runId, value])
        }
    }

    // MARK: The person's settings

    public struct Setting: Equatable, Sendable {
        public var key: String
        public var value: JSONValue
        public var version: String
        public var updatedAt: Int
    }

    public func settings() throws -> [Setting] {
        ThreadRules.assertOffMain()
        return try database.read { db in
            try GRDB.Row.fetchAll(db, sql: "SELECT key, value, version, updatedAt FROM setting ORDER BY key").map { row in
                Setting(key: row["key"], value: try Self.decode(JSONValue.self, row["value"]), version: row["version"], updatedAt: row["updatedAt"])
            }
        }
    }

    public func setting(_ key: String) throws -> Setting? {
        try settings().first { $0.key == key }
    }

    public func save(_ setting: Setting) throws {
        ThreadRules.assertOffMain()
        let value = try Self.encode(setting.value)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO setting (key, value, version, updatedAt) VALUES (?, ?, ?, ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value, version = excluded.version, updatedAt = excluded.updatedAt
                """, arguments: [setting.key, value, setting.version, setting.updatedAt])
        }
    }

    // MARK: Configuration

    public func configuration<T: Decodable>(_ name: String, as type: T.Type) throws -> T? {
        ThreadRules.assertOffMain()
        return try database.read { db in
            try Data.fetchOne(db, sql: "SELECT value FROM configuration WHERE name = ?", arguments: [name]).map { try Self.decode(type, $0) }
        }
    }

    public func setConfiguration<T: Encodable>(_ name: String, _ value: T) throws {
        ThreadRules.assertOffMain()
        let data = try Self.encode(value)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO configuration (name, value) VALUES (?, ?)
                ON CONFLICT(name) DO UPDATE SET value = excluded.value
                """, arguments: [name, data])
        }
    }
}
