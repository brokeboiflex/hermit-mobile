import Foundation
import HappyWire

/// The agent that runs on this phone, as the app holds it: where its
/// conversations and keys are kept, the folder it works in, and the
/// transport an agent connection reaches it by. One for the app's life.
///
/// Nothing is opened until it is first asked something: its database is
/// opened off the main thread then, once.
public final class PhoneAgent: Sendable {
    /// The agent connections it lists the person's computers from, set
    /// once the account controller that owns them exists.
    @MainActor
    public final class Connections {
        public weak var value: AgentConnections?
        nonisolated init() {}
    }

    /// The installation's name: "This iPhone", "This iPad".
    public let name: String
    public let keys: PhoneAgentKeys
    public let workspace: PhoneWorkspace
    public let connections = Connections()
    private let opening: Opening

    /// `directory` nil keeps everything in memory, for tests and harnesses.
    public init(name: String, appVersion: String, directory: URL?, backend: any AccountKeychainBackend, workspace: PhoneWorkspace,
                http: any ModelHTTP = URLSessionModelHTTP()) {
        self.name = name
        self.workspace = workspace
        let keys = PhoneAgentKeys(backend: backend)
        self.keys = keys
        let connections = connections
        opening = Opening {
            let store = try PhoneAgentStore(url: directory?.appendingPathComponent("phone-agent.sqlite"))
            let computers = PairedComputers { connections.value }
            let server = PhoneAgentServer(.init(
                store: store, keys: keys, http: http, workspace: workspace,
                tools: PhoneAgentTools.make(workspace: workspace, http: http, computers: computers),
                name: name, appVersion: appVersion
            ))
            #if DEBUG
            // `HAPPY_PHONE_AGENT_LOG=<file>`: every request this phone's agent
            // answers, a line each in that file: its method, path and status,
            // never a body.
            if let path = ProcessInfo.processInfo.environment["HAPPY_PHONE_AGENT_LOG"], path.hasPrefix("/") {
                let log = RequestLog(path: path)
                await server.setRequestLog { method, path, status in log.add("\(method) \(path) \(status)") }
            }
            #endif
            return server
        }
    }

    /// The server, opened on first use. Throws when its database can't be opened.
    public func server() async throws -> PhoneAgentServer {
        try await opening.value()
    }

    public func transport() -> any AgentTransport {
        PhoneAgentTransport(agent: self)
    }

    /// Opens the server once, off the main thread, for everyone who asks.
    private actor Opening {
        private let make: @Sendable () async throws -> PhoneAgentServer
        private var task: Task<PhoneAgentServer, Error>?

        init(_ make: @escaping @Sendable () async throws -> PhoneAgentServer) {
            self.make = make
        }

        func value() async throws -> PhoneAgentServer {
            if let task { return try await task.value }
            let make = make
            let task = Task.detached(priority: .userInitiated) { try await make() }
            self.task = task
            do {
                return try await task.value
            } catch {
                // A failed open is tried again by the next ask.
                self.task = nil
                throw error
            }
        }
    }
}

#if DEBUG
/// A debug run's request log: lines appended to one file.
private final class RequestLog: Sendable {
    private let path: String
    private let lock = NSLock()

    init(path: String) {
        self.path = path
        FileManager.default.createFile(atPath: path, contents: nil)
    }

    func add(_ line: String) {
        lock.withLock {
            guard let handle = FileHandle(forWritingAtPath: path) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data((line + "\n").utf8))
        }
    }
}
#endif

/// The tools an agent on this phone has. A new one is added here.
public enum PhoneAgentTools {
    public static func make(workspace: PhoneWorkspace, http: any ModelHTTP, computers: any ComputerDirectory) -> [any PhoneTool] {
        var tools: [any PhoneTool] = WorkspaceTools.all(workspace)
        tools.append(FetchTool(http: http))
        #if canImport(JavaScriptCore)
        tools.append(ScriptTool())
        #endif
        tools.append(DelegateTool(directory: computers))
        return tools
    }
}

/// The agent on this phone as an agent connection's transport: each
/// request answered by the server in process, the event stream its own.
/// There is no tunnel to open, keep or close.
struct PhoneAgentTransport: AgentTransport {
    let agent: PhoneAgent

    func request(method: String, path: String, credential: String, body: Data?, headers: [String: String]) async throws -> HTTP1Response {
        try await agent.server().respond(method: method, path: path, body: body, headers: headers)
    }

    func stream(path: String, credential: String, headers: [String: String]) async throws -> HTTP1Stream {
        guard let components = URLComponents(string: "http://phone" + path), components.path == "/v0/events/stream" else {
            return HTTP1Stream(status: 404, body: AsyncThrowingStream { $0.finish() })
        }
        let header = headers.first { $0.key.lowercased() == "last-event-id" }?.value
        let after = header ?? components.queryItems?.first { $0.name == "after" }?.value
        return try await agent.server().events(after: after)
    }

    /// A phone has no browser to bridge to and no workspace to proxy into.
    func browserConnection() async throws -> any BrowserStream { throw PairingError.unavailable }

    func close() async {}
}
