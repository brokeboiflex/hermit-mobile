import Foundation
import HappyStore
import HappyWire

/// The agent that runs on this phone, as the app meets it: the subset of
/// the daemon's `/v0` API a phone uses, served in process.
///
/// The app's notion of an agent is a daemon reached through an
/// `AgentTransport`. This is that daemon for "This iPhone": the same
/// routes and events, with the same objects in them (`PhoneAgentWire`), so
/// home, the chat and the composer are the ones every computer gets.
/// Behind it are the conversations kept here (`PhoneAgentStore`) and the
/// turns run here (`PhoneAgentServer+Turns`): a model service called over
/// HTTPS, and tools that stay inside the app.
///
/// What it serves in full: health, configuration (the model catalog),
/// home's bootstrap, the person's settings, tasks (a conversation each),
/// an agent's bootstrap, history, send, abort, read, draft and mode, a
/// failed turn's retry, and the event stream. Everything else the app may
/// ask (bots, Surfaces, the Feed, artifacts, vaults, skills, plugins) is
/// answered as a daemon without that feature answers: `404`.
public actor PhoneAgentServer {
    public struct Environment: Sendable {
        public var store: PhoneAgentStore
        public var keys: PhoneAgentKeys
        public var http: any ModelHTTP
        public var workspace: PhoneWorkspace
        public var tools: [any PhoneTool]
        /// The installation's name, as home's header and the account menu show it.
        public var name: String
        public var appVersion: String
        public var now: @Sendable () -> Date
        /// The provider for a service as it is set up now; tests script it.
        public var provider: @Sendable (PhoneProviderKind, PhoneAgentSettings) throws -> any ModelProvider

        public init(store: PhoneAgentStore, keys: PhoneAgentKeys, http: any ModelHTTP, workspace: PhoneWorkspace, tools: [any PhoneTool],
                    name: String, appVersion: String, now: @escaping @Sendable () -> Date = { Date() },
                    provider: (@Sendable (PhoneProviderKind, PhoneAgentSettings) throws -> any ModelProvider)? = nil) {
            self.store = store
            self.keys = keys
            self.http = http
            self.workspace = workspace
            self.tools = tools
            self.name = name
            self.appVersion = appVersion
            self.now = now
            self.provider = provider ?? { kind, settings in try PhoneAgentProviders.make(kind, settings: settings, keys: keys, http: http) }
        }
    }

    let environment: Environment
    var store: PhoneAgentStore { environment.store }

    // MARK: State

    /// This process's identity, as a daemon's: a stream that names another
    /// was opened to a process that has since ended.
    let daemonId = ClientID.make()
    let startedAt: Int
    var clock: VersionClock
    /// The newest events, oldest first, each as its stream frame: a bounded
    /// window, by count and by size (a message's update carries its tools'
    /// results). A cursor that fell out of it is answered with a gap.
    var journal: [(cursor: String, frame: Data)] = []
    private var journalBytes = 0
    /// Whether any event has left the journal: its start is then no place to resume from.
    private var journalCut = false
    /// Where the journal began: the cursor a read made before any event names.
    let firstCursor: String
    static let journalLimit = 4000
    static let journalByteLimit = 8 * 1024 * 1024
    var subscribers: [UUID: AsyncThrowingStream<Data, Error>.Continuation] = [:]
    var heartbeat: Task<Void, Never>?
    /// What each agent is doing now; one not here is idle.
    var statuses: [String: String] = [:]
    /// The turn running for an agent, and the run it is on.
    var turns: [String: (task: Task<Void, Never>, runId: String?)] = [:]
    /// Messages still growing, as they stand now: what the store has of
    /// them may be a moment behind.
    var live: [String: PhoneMessage] = [:]
    /// A failed turn asked to run again, by agent: the mode to run it on.
    var retries: [String: AgentWire.Mode] = [:]
    private var recovered = false
    /// Each request as it was answered, for a debug build's log: the
    /// method, the path and the status, never a body.
    public var onRequest: (@Sendable (_ method: String, _ path: String, _ status: Int) -> Void)?

    public init(_ environment: Environment) {
        self.environment = environment
        var clock = VersionClock()
        let now = environment.now()
        startedAt = Int(now.timeIntervalSince1970 * 1000)
        firstCursor = clock.next(now)
        self.clock = clock
    }

    public func setRequestLog(_ log: (@Sendable (_ method: String, _ path: String, _ status: Int) -> Void)?) {
        onRequest = log
    }

    var nowMs: Int { Int(environment.now().timeIntervalSince1970 * 1000) }

    func version() -> String { clock.next(environment.now()) }

    var cursor: String { journal.last?.cursor ?? firstCursor }

    func status(_ agentId: String) -> String { statuses[agentId] ?? "idle" }

    // MARK: Settings

    static let settingsName = "settings"

    public func settings() -> PhoneAgentSettings {
        (try? store.configuration(Self.settingsName, as: PhoneAgentSettings.self)) ?? PhoneAgentSettings()
    }

    /// Saves how the agent is set up and tells the app its model catalog changed.
    public func update(_ change: @Sendable (inout PhoneAgentSettings) -> Void) throws {
        var next = settings()
        change(&next)
        try store.setConfiguration(Self.settingsName, next)
        emit("config.updated", .object([:]))
    }

    /// A key was saved or removed: the catalog's switched-on accounts changed.
    public func keysChanged() {
        emit("config.updated", .object([:]))
    }

    /// Asks `kind`'s service for its models and keeps the answer. Throws
    /// the provider's own error when it can't be asked or refuses.
    @discardableResult
    public func refreshModels(_ kind: PhoneProviderKind) async throws -> [ModelDescription] {
        let provider = try environment.provider(kind, settings())
        let models = try await provider.models()
        try update { $0[kind].models = models }
        return models
    }

    /// Whether `kind` has what it needs to be asked anything.
    func ready(_ kind: PhoneProviderKind, _ settings: PhoneAgentSettings) -> Bool {
        switch kind {
        case .anthropic: environment.keys.hasKey(kind)
        case .compatible: !(settings[kind].baseURL ?? "").isEmpty
        }
    }

    /// The installation's own ID (`health.instanceId`), made once.
    func instanceId() -> String {
        if let kept = try? store.configuration("instanceId", as: String.self) { return kept }
        let made = ClientID.make()
        try? store.setConfiguration("instanceId", made)
        return made
    }

    func profileVersion() -> String {
        if let kept = try? store.configuration("profileVersion", as: String.self) { return kept }
        let made = version()
        try? store.setConfiguration("profileVersion", made)
        return made
    }

    // MARK: Events

    /// Records an event and sends it to every open stream. Its cursor.
    @discardableResult
    func emit(_ type: String, _ payload: JSONValue) -> String {
        let cursor = version()
        let envelope: JSONValue = .object(["cursor": .string(cursor), "type": .string(type), "occurredAt": PhoneAgentWire.number(nowMs), "payload": payload])
        let json = (try? ProviderJSON.encode(envelope)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let frame = Data("id: \(cursor)\nevent: \(type)\ndata: \(json)\n\n".utf8)
        journal.append((cursor, frame))
        journalBytes += frame.count
        // The newest event always stays, whatever its size.
        while journal.count > 1, journal.count > Self.journalLimit || journalBytes > Self.journalByteLimit {
            journalBytes -= journal.removeFirst().frame.count
            journalCut = true
        }
        for subscriber in subscribers.values { subscriber.yield(frame) }
        return cursor
    }

    /// `GET /v0/events/stream`: `hello`, what came after `after` when the
    /// journal still has it, then every event as it happens, with a
    /// heartbeat comment every 15 seconds.
    public func events(after: String?) -> HTTP1Stream {
        recover()
        let id = UUID()
        let (body, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        var replay: [Data] = []
        var resumed = false, gap = false
        if let after {
            if after == firstCursor, !journalCut {
                // Nothing has left the journal yet: all of it follows.
                resumed = true
                replay = journal.map(\.frame)
            } else if let index = journal.firstIndex(where: { $0.cursor == after }) {
                resumed = true
                replay = journal[(index + 1)...].map(\.frame)
            } else {
                // Another process's cursor, or one the journal let go of.
                gap = true
            }
        }
        let hello: JSONValue = .object([
            "cursor": .string(resumed ? after ?? cursor : cursor), "gap": .bool(gap), "resumed": .bool(resumed),
            "connectedAt": PhoneAgentWire.number(nowMs), "daemonId": .string(daemonId), "daemonStartedAt": PhoneAgentWire.number(startedAt),
            "draining": .bool(false), "drain": .null, "streamId": .string(ClientID.make()),
        ])
        let text = (try? ProviderJSON.encode(hello)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        continuation.yield(Data("event: hello\ndata: \(text)\n\n".utf8))
        for frame in replay { continuation.yield(frame) }
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        beat()
        onRequest?("GET", "/v0/events/stream", 200)
        return HTTP1Stream(status: 200, headers: ["content-type": "text/event-stream"], body: body)
    }

    private func unsubscribe(_ id: UUID) {
        subscribers[id] = nil
        if subscribers.isEmpty {
            heartbeat?.cancel()
            heartbeat = nil
        }
    }

    private func beat() {
        guard heartbeat == nil else { return }
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                await self?.pulse()
            }
        }
    }

    private func pulse() {
        let comment = Data(": heartbeat\n\n".utf8)
        for subscriber in subscribers.values { subscriber.yield(comment) }
    }

    /// Runs the last launch left running are over: the process that ran
    /// them is gone. Each ends as stopped, its unfinished calls as failed.
    func recover() {
        guard !recovered else { return }
        recovered = true
        for var run in (try? store.runningRuns()) ?? [] where turns[run.agentId] == nil {
            run.status = .aborted
            run.reason = .abort
            run.endedAt = run.endedAt ?? nowMs
            try? store.save(run)
            for message in ((try? store.messages(agentId: run.agentId)) ?? []) where message.runId == run.id {
                guard let settled = Self.settled(message) else { continue }
                try? store.save(settled)
            }
        }
    }

    /// `message` with every call still running marked failed; nil when none was.
    static func settled(_ message: PhoneMessage) -> PhoneMessage? {
        guard case .agent(let blocks, let providerId, let modelId) = message.body else { return nil }
        var changed = false
        let next = blocks.map { block -> PhoneBlock in
            guard case .tool(var call) = block, call.status == .running else { return block }
            call.status = .failed
            call.output = ModelConversation.interrupted
            changed = true
            return .tool(call)
        }
        guard changed else { return nil }
        var settled = message
        settled.body = .agent(blocks: next, providerId: providerId, modelId: modelId)
        return settled
    }

    // MARK: Requests

    struct Request {
        var method: String
        /// The path's steps after `/v0`.
        var steps: [String]
        var query: [String: String]
        var body: JSONValue
        var headers: [String: String]
    }

    struct Refusal: Error {
        var status: Int
        var code: String
        var message: String
        var extra: [String: JSONValue] = [:]

        static func notFound(_ what: String = "Not found.") -> Refusal { Refusal(status: 404, code: "not_found", message: what) }
        static func invalid(_ why: String) -> Refusal { Refusal(status: 400, code: "invalid_request", message: why) }
    }

    /// One request, answered as the daemon answers it.
    public func respond(method: String, path: String, body: Data?, headers: [String: String]) async -> HTTP1Response {
        recover()
        let response: HTTP1Response
        do {
            guard let components = URLComponents(string: "http://phone" + path), components.path.hasPrefix("/v0/") || components.path == "/v0" else {
                throw Refusal.notFound()
            }
            var query: [String: String] = [:]
            for item in components.queryItems ?? [] { query[item.name] = item.value ?? "" }
            var value = JSONValue.object([:])
            if let body, !body.isEmpty {
                guard let decoded = try? JSONValue.decode(body) else { throw Refusal.invalid("The body is not JSON.") }
                value = decoded
            }
            var lowered: [String: String] = [:]
            for (name, header) in headers { lowered[name.lowercased()] = header }
            // Already percent-decoded by `URLComponents`.
            let steps = components.path.split(separator: "/").dropFirst().map(String.init)
            let answer = try await route(Request(method: method.uppercased(), steps: steps, query: query, body: value, headers: lowered))
            response = Self.json(answer.value, status: answer.status)
        } catch let refusal as Refusal {
            var object = refusal.extra
            object["error"] = .string(refusal.message)
            object["code"] = .string(refusal.code)
            response = Self.json(.object(object), status: refusal.status)
        } catch {
            response = Self.json(.object(["error": .string("Something went wrong on this phone."), "code": .string("internal")]), status: 500)
        }
        onRequest?(method, path.split(separator: "?").first.map(String.init) ?? path, response.status)
        return response
    }

    static func json(_ value: JSONValue, status: Int) -> HTTP1Response {
        let body = (try? ProviderJSON.encode(value)) ?? Data("{}".utf8)
        return HTTP1Response(status: status, headers: ["content-type": "application/json; charset=utf-8", "cache-control": "no-store"], body: body)
    }

    private func route(_ request: Request) async throws -> (value: JSONValue, status: Int) {
        let steps = request.steps
        switch (request.method, steps.first ?? "", steps.count) {
        case ("GET", "health", 1):
            return (PhoneAgentWire.health(instanceId: instanceId(), appVersion: environment.appVersion), 200)
        case ("GET", "config", 1):
            return (.object(["config": config()]), 200)
        case ("GET", "profile", 1):
            return (.object(["profile": profile()]), 200)
        case ("GET", "onboarding", 1):
            return (onboarding(), 200)
        case ("GET", "bootstrap", 2) where steps[1] == "desktop":
            return (try desktop(), 200)
        case ("GET", "user-settings", 1):
            return (.object(["settings": .array(try store.settings().map(PhoneAgentWire.setting)), "cursor": .string(cursor)]), 200)
        case ("GET", "user-settings", 2):
            return (.object(["setting": try setting(steps[1])]), 200)
        case ("PUT", "user-settings", 2):
            return (.object(["setting": try putSetting(steps[1], request.body)]), 200)
        case ("GET", "bots", 1):
            // A daemon's list, with none: bots are not made on a phone yet.
            return (.object(["bots": .array([])]), 200)
        case (_, "tasks", _):
            return try tasks(request)
        case (_, "agents", _) where steps.count >= 2:
            return try await agents(request)
        default:
            throw Refusal.notFound()
        }
    }

    // MARK: The installation's objects

    func config() -> JSONValue {
        PhoneAgentWire.config(name: environment.name, settings: settings())
    }

    func profile() -> JSONValue {
        .object(["userId": .null, "name": .null, "email": .null, "photo": .null, "version": .string(profileVersion()), "updatedAt": PhoneAgentWire.number(startedAt)])
    }

    func onboarding() -> JSONValue {
        let settings = settings()
        let signedIn = PhoneProviderKind.allCases.filter { ready($0, settings) }.map { JSONValue.string($0.providerId) }
        return .object(["completed": .bool(true), "steps": .object([
            "providers": .object(["done": .bool(!signedIn.isEmpty), "signedIn": .array(signedIn)]),
            "profile": .object(["done": .bool(true)]), "project": .object(["done": .bool(true)]),
        ])])
    }

    func agentObject(_ chat: PhoneChat) -> JSONValue {
        PhoneAgentWire.agent(chat, status: status(chat.agentId), cursor: cursor)
    }

    func taskObject(_ chat: PhoneChat, forCaller: Bool = true) -> JSONValue {
        PhoneAgentWire.task(chat, agent: agentObject(chat), workspace: environment.workspace.root.path, forCaller: forCaller)
    }

    /// The person's conversations in their own order.
    func joined(_ chats: [PhoneChat]) -> [PhoneChat] {
        chats.filter { $0.archivedAt == nil }.sorted { ($0.orderKey, $0.taskId) < ($1.orderKey, $1.taskId) }
    }

    /// `GET /v0/bootstrap/desktop`: a composition of the objects above.
    func desktop() throws -> JSONValue {
        // Captured first: nothing that changes meanwhile falls between the read and the stream.
        let cursor = cursor
        let chats = try store.chats()
        return .object([
            "health": PhoneAgentWire.health(instanceId: instanceId(), appVersion: environment.appVersion),
            "config": config(), "profile": profile(), "onboarding": onboarding(),
            "userSettings": .array(try store.settings().map(PhoneAgentWire.setting)),
            "projects": .array([]), "workspaces": .array([]), "bots": .array([]),
            "tasks": .array(chats.map { taskObject($0) }),
            "taskMemberships": .array(joined(chats).map(PhoneAgentWire.membership)),
            "archivedAgents": .array([]),
            "cursor": .string(cursor),
        ])
    }

    // MARK: The person's settings

    private func setting(_ key: String) throws -> JSONValue {
        if let kept = try store.setting(key) { return PhoneAgentWire.setting(kept) }
        return .object(["key": .string(key), "value": .null, "updatedAt": .null, "version": .null])
    }

    /// Last write wins by `updatedAt`; an older write changes nothing and
    /// answers with what is kept.
    private func putSetting(_ key: String, _ body: JSONValue) throws -> JSONValue {
        guard !key.isEmpty, key.utf8.count <= 256 else { throw Refusal.invalid("The setting's key is malformed.") }
        guard let value = body["value"] else { throw Refusal.invalid("`value` is required.") }
        let kept = try store.setting(key)
        let now = nowMs
        let written = body["updatedAt"]?.numberValue.map { min(Int($0), now) } ?? now
        if let kept, written < kept.updatedAt { return PhoneAgentWire.setting(kept) }
        let next = PhoneAgentStore.Setting(key: key, value: value, version: version(), updatedAt: written)
        try store.save(next)
        var payload: [String: JSONValue] = ["setting": PhoneAgentWire.setting(next)]
        if let mutationId = body["mutationId"] { payload["mutationId"] = mutationId }
        emit("user_settings.updated", .object(payload))
        return PhoneAgentWire.setting(next)
    }

    // MARK: Tasks

    static let newTaskName = "New Task"

    private func tasks(_ request: Request) throws -> (value: JSONValue, status: Int) {
        let steps = request.steps
        switch (request.method, steps.count) {
        case ("GET", 1):
            let chats = try store.chats()
            let listed = request.query["scope"] == "joined" ? joined(chats) : chats
            return (.object(["tasks": .array(listed.map { taskObject($0) }), "memberships": .array(joined(chats).map(PhoneAgentWire.membership))]), 200)
        case ("POST", 1):
            return (try createTask(request.body), 201)
        case ("GET", 2):
            let chat = try chat(taskId: steps[1])
            return (taskAnswer(chat), 200)
        case ("PATCH", 2):
            return (try renameTask(try chat(taskId: steps[1]), request), 200)
        case ("POST", 3):
            var chat = try chat(taskId: steps[1])
            switch steps[2] {
            case "archive":
                try matchVersion(request, chat)
                return (try archive(&chat, archived: true, mutationId: request.body["mutationId"]), 200)
            case "unarchive":
                try matchVersion(request, chat)
                return (try archive(&chat, archived: false, mutationId: request.body["mutationId"]), 200)
            case "reorder":
                return (try reorder(&chat, request.body), 200)
            case "read":
                try markRead(&chat)
                return (taskAnswer(chat), 200)
            default:
                throw Refusal.notFound()
            }
        default:
            throw Refusal.notFound()
        }
    }

    func chat(taskId: String) throws -> PhoneChat {
        guard let chat = try store.chat(taskId: taskId) else { throw Refusal.notFound("No such task.") }
        return chat
    }

    func chat(agentId: String) throws -> PhoneChat {
        guard let chat = try store.chat(agentId: agentId) else { throw Refusal.notFound("No such agent.") }
        return chat
    }

    private func taskAnswer(_ chat: PhoneChat) -> JSONValue {
        .object(["task": taskObject(chat), "membership": chat.archivedAt == nil ? PhoneAgentWire.membership(chat) : .null])
    }

    /// The version `If-Match` names must be the task's own.
    private func matchVersion(_ request: Request, _ chat: PhoneChat) throws {
        guard let given = request.headers["if-match"], !given.isEmpty else { throw Refusal.invalid("`If-Match` is required.") }
        guard given == chat.taskVersion else {
            throw Refusal(status: 409, code: "conflict", message: "The task has changed.", extra: ["currentVersion": .string(chat.taskVersion), "task": taskObject(chat)])
        }
    }

    static func validId(_ id: String) -> Bool {
        id.utf8.count >= 2 && id.utf8.count <= 96 && id.range(of: "^[a-z][a-z0-9]+$", options: .regularExpression) != nil
    }

    /// `POST /v0/tasks`: the task, its workspace and its one agent
    /// together, under the IDs the app named. The same `id` again answers
    /// the same task and makes nothing.
    private func createTask(_ body: JSONValue) throws -> JSONValue {
        let taskId = body["id"]?.stringValue ?? ClientID.make()
        if let existing = try store.chat(taskId: taskId) {
            for (key, kept) in [("agentId", existing.agentId), ("workspaceId", existing.workspaceId)] {
                if let given = body[key]?.stringValue, given != kept {
                    throw Refusal(status: 409, code: "conflict", message: "The task exists under other IDs.", extra: ["currentVersion": .string(existing.taskVersion), "task": taskObject(existing)])
                }
            }
            return taskAnswer(existing)
        }
        let agentId = body["agentId"]?.stringValue ?? ClientID.make()
        let workspaceId = body["workspaceId"]?.stringValue ?? ClientID.make()
        guard [taskId, agentId, workspaceId].allSatisfy(Self.validId) else { throw Refusal.invalid("An ID is malformed.") }
        guard Set([taskId, agentId, workspaceId]).count == 3 else { throw Refusal.invalid("The task, its workspace and its agent need distinct IDs.") }
        guard try store.chat(agentId: agentId) == nil else { throw Refusal(status: 409, code: "conflict", message: "The agent ID is taken.") }
        var name = Self.newTaskName
        var named = false
        if let given = body["name"], given != .null {
            guard let text = given.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), Self.validName(text) else { throw Refusal.invalid("The name is blank or malformed.") }
            name = text
            named = true
        }
        // A new task goes first in the person's list.
        let first = joined(try store.chats()).first?.orderKey
        let now = nowMs
        let chat = PhoneChat(
            agentId: agentId, taskId: taskId, workspaceId: workspaceId, name: name, named: named,
            orderKey: first.flatMap { OrderKey.between(nil, $0) } ?? OrderKey.between(nil, nil) ?? "5",
            taskVersion: version(), agentVersion: version(), createdAt: now, updatedAt: now, lastActivityAt: now,
            archivedAt: nil, unreadSince: nil, mode: nil, draft: nil, draftUpdatedAt: now
        )
        try store.save(chat)
        let mutation = body["mutationId"]
        func echoed(_ payload: [String: JSONValue]) -> JSONValue {
            var payload = payload
            if let mutation { payload["mutationId"] = mutation }
            return .object(payload)
        }
        emit("task.created", echoed(["task": taskObject(chat, forCaller: false)]))
        emit("task.joined", echoed(["membership": PhoneAgentWire.membership(chat)]))
        emit("agent.created", echoed(["agent": agentObject(chat)]))
        return taskAnswer(chat)
    }

    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 256 && !name.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    /// The task under a new version, saved, with `task.updated` for `changes`.
    func changeTask(_ chat: inout PhoneChat, _ changes: [String: JSONValue], mutationId: JSONValue? = nil) throws {
        let previous = chat.taskVersion
        chat.taskVersion = version()
        chat.updatedAt = nowMs
        try store.save(chat)
        var all = changes
        all["updatedAt"] = PhoneAgentWire.number(chat.updatedAt)
        var payload: [String: JSONValue] = ["taskId": .string(chat.taskId), "previousVersion": .string(previous), "version": .string(chat.taskVersion), "changes": .object(all)]
        if let mutationId { payload["mutationId"] = mutationId }
        emit("task.updated", .object(payload))
    }

    /// The agent under a new version, saved, with `agent.updated` for `changes`.
    func changeAgent(_ chat: inout PhoneChat, _ changes: [String: JSONValue]) throws {
        let previous = chat.agentVersion
        chat.agentVersion = version()
        chat.updatedAt = nowMs
        try store.save(chat)
        var all = changes
        all["updatedAt"] = PhoneAgentWire.number(chat.updatedAt)
        emit("agent.updated", .object(["agentId": .string(chat.agentId), "previousVersion": .string(previous), "version": .string(chat.agentVersion), "changes": .object(all)]))
    }

    /// The task's name and its agent's title, which follows it.
    func name(_ chat: inout PhoneChat, _ name: String, mutationId: JSONValue? = nil) throws {
        chat.name = name
        chat.named = true
        try changeTask(&chat, ["name": .string(name)], mutationId: mutationId)
        try changeAgent(&chat, ["title": .string(name), "titleStatus": .string("ready")])
    }

    private func renameTask(_ chat: PhoneChat, _ request: Request) throws -> JSONValue {
        var chat = chat
        try matchVersion(request, chat)
        guard let name = request.body["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), Self.validName(name) else {
            throw Refusal.invalid("The name is blank or malformed.")
        }
        try self.name(&chat, name, mutationId: request.body["mutationId"])
        return taskAnswer(chat)
    }

    private func archive(_ chat: inout PhoneChat, archived: Bool, mutationId: JSONValue?) throws -> JSONValue {
        guard (chat.archivedAt != nil) != archived else { return taskAnswer(chat) }
        if archived { turns[chat.agentId]?.task.cancel() }
        chat.archivedAt = archived ? nowMs : nil
        try changeTask(&chat, ["status": .string(archived ? "archived" : "active"), "archivedAt": PhoneAgentWire.optional(chat.archivedAt)], mutationId: mutationId)
        try changeAgent(&chat, ["archivedAt": PhoneAgentWire.optional(chat.archivedAt), "canSendMessages": .bool(!archived)])
        // An archived task leaves the person's list; a restored one returns to it.
        emit(archived ? "task.left" : "task.joined", .object(["membership": PhoneAgentWire.membership(chat)]))
        return taskAnswer(chat)
    }

    /// Moves the task in the person's own list, after `afterId` (null: first).
    private func reorder(_ chat: inout PhoneChat, _ body: JSONValue) throws -> JSONValue {
        let others = joined(try store.chats()).filter { $0.taskId != chat.taskId }
        var before: String?, after: String?
        if let afterId = body["afterId"]?.stringValue {
            guard let index = others.firstIndex(where: { $0.taskId == afterId }) else { throw Refusal.invalid("`afterId` names no task in the list.") }
            before = others[index].orderKey
            after = index + 1 < others.count ? others[index + 1].orderKey : nil
        } else {
            after = others.first?.orderKey
        }
        guard let key = OrderKey.between(before, after) else { throw Refusal(status: 409, code: "conflict", message: "The list has no room there.") }
        chat.orderKey = key
        try store.save(chat)
        var payload: [String: JSONValue] = ["membership": PhoneAgentWire.membership(chat)]
        if let mutationId = body["mutationId"] { payload["mutationId"] = mutationId }
        emit("task.reordered", .object(payload))
        return taskAnswer(chat)
    }

    func markRead(_ chat: inout PhoneChat) throws {
        guard chat.unreadSince != nil else { return }
        chat.unreadSince = nil
        try changeAgent(&chat, ["unread": .null])
    }
}

/// UUIDv7s that only ever grow: resource versions and event cursors, which
/// the app compares as strings. Two made in one millisecond differ in a
/// counter; a clock set back keeps counting from the last time used.
struct VersionClock: Sendable {
    private var lastMs: UInt64 = 0
    private var sequence: UInt16 = 0

    mutating func next(_ now: Date) -> String {
        var ms = UInt64(max(0, now.timeIntervalSince1970 * 1000))
        if ms <= lastMs {
            ms = lastMs
            sequence += 1
            if sequence > 0x0FFF {
                ms += 1
                sequence = 0
            }
        } else {
            sequence = 0
        }
        lastMs = ms
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in 0..<6 { bytes[index] = UInt8((ms >> UInt64(8 * (5 - index))) & 0xFF) }
        bytes[6] = 0x70 | UInt8(sequence >> 8)
        bytes[7] = UInt8(sequence & 0xFF)
        var generator = SystemRandomNumberGenerator()
        for index in 8..<16 { bytes[index] = UInt8.random(in: 0...255, using: &generator) }
        bytes[8] = 0x80 | (bytes[8] & 0x3F)
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        func part(_ from: Int, _ to: Int) -> Substring { hex[hex.index(hex.startIndex, offsetBy: from)..<hex.index(hex.startIndex, offsetBy: to)] }
        return "\(part(0, 8))-\(part(8, 12))-\(part(12, 16))-\(part(16, 20))-\(part(20, 32))"
    }
}
