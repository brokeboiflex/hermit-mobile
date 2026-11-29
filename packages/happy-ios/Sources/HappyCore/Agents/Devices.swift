import Foundation
import HappyWire

/// What kind of machine a computer says it is, from its runtime's own
/// name for its platform (`MeshNodeRecord.platform`).
public enum DeviceKind: Equatable, Sendable {
    case mac, windows, linux, other

    public init(platform: String) {
        switch platform {
        case "darwin": self = .mac
        case "win32": self = .windows
        case "linux": self = .linux
        default: self = .other
        }
    }
}

/// Why the computer sent no wake signal, from its answer's `outcome`.
public enum WakeRefusal: Equatable, Sendable {
    /// `self`: it was asked to wake itself.
    case itself
    /// `no_record`: it has no details of the computer, so no address to aim at.
    case noDetails
    /// `no_interfaces`: the computer lists no connection a signal can reach.
    case noConnection
    /// `no_node_on_subnet`: no computer that is on shares its network.
    case noComputerOnNetwork
    /// `send_failed`: one on its network tried and its system refused.
    case sendFailed
    /// A reason a newer computer names that this app does not know.
    case other

    public init(outcome: String) {
        switch outcome {
        case "self": self = .itself
        case "no_record": self = .noDetails
        case "no_interfaces": self = .noConnection
        case "no_node_on_subnet": self = .noComputerOnNetwork
        case "send_failed": self = .sendFailed
        default: self = .other
        }
    }
}

/// The last wake asked of one computer: on its way, or how it ended.
public enum DeviceWake: Equatable, Sendable {
    /// A computer that sent the signal.
    public struct Sender: Equatable, Sendable {
        public var nodeId: String
        /// The computer the phone asked sent it itself.
        public var isSelf: Bool

        public init(nodeId: String, isSelf: Bool) { self.nodeId = nodeId; self.isSelf = isSelf }
    }

    /// Why the ask itself came to nothing.
    public enum Failure: Equatable, Sendable {
        /// The computer answered, and not with a wake.
        case refused
        /// No answer came back from the computer.
        case unreachable
    }

    case pending
    /// A signal left these computers. It does not say the computer woke.
    case sent(from: [Sender])
    case unsent(WakeRefusal)
    case failed(Failure)

    /// `sent` alone decides success; the outcome only says why nothing was.
    public init(_ response: MeshWakeResponse) {
        guard response.sent else {
            self = .unsent(WakeRefusal(outcome: response.outcome))
            return
        }
        self = .sent(from: response.attempts.filter { $0.outcome == "sent" }.map { Sender(nodeId: $0.nodeId, isSelf: $0.isSelf) })
    }

    /// A wake whose request failed: an answer the client refused to read
    /// as one (`AgentClientError`), or no answer at all.
    init(failure error: any Error) {
        self = .failed(error is AgentClientError ? .refused : .unreachable)
    }
}

/// What the Devices page shows: the computer the phone is connected to
/// and the ones linked with it, and the last wake asked of each.
public struct Devices: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case loading
        /// The computer keeps no registry: its health has no
        /// `capabilities.mesh`, or it lacks the route.
        case unavailable
        /// The first read failed; nothing is known yet.
        case failed
        /// The connected computer first, then every linked one, as it lists them.
        case ready([MeshNode])
    }

    public var state: State
    /// By the computer's ID, only for one still listed and still offline.
    public var wakes: [String: DeviceWake]

    public init(state: State = .loading, wakes: [String: DeviceWake] = [:]) {
        self.state = state
        self.wakes = wakes
    }
}

/// One computer's registry while a page shows it: read whole when the
/// page opens, then replaced by each `mesh.updated` the computer's event
/// stream brings, the greater version winning. Nothing here polls. All of
/// it runs off the main thread; the page only draws what `follow` hands it.
public actor DevicesMonitor {
    /// Every change to the registry says this, carrying the whole registry.
    public static let events = ["mesh.updated"]

    private let client: AgentClient
    private let store: Store
    private var devices = Devices()
    /// The registry held, by its version; nil before one, and after the
    /// stream said some may have been missed.
    private var version: String?
    private var continuation: AsyncStream<Devices>.Continuation?
    private var following: Task<Void, Never>?
    /// Which `follow` the work under way belongs to: an answer for an
    /// earlier one is dropped.
    private var generation = 0

    public init(client: AgentClient, store: Store) {
        self.client = client
        self.store = store
    }

    /// What is known now, then every change, until whoever follows lets
    /// the stream go or `follow` is asked again. The events are followed
    /// before the first read, so a change that lands while the read is on
    /// its way is not missed.
    public func follow() -> AsyncStream<Devices> {
        end()
        let generation = generation
        let (stream, continuation) = AsyncStream.makeStream(of: Devices.self, bufferingPolicy: .bufferingNewest(1))
        // The page left: only the follow that was let go of is ended.
        continuation.onTermination = { [weak self] _ in Task { await self?.end(generation) } }
        self.continuation = continuation
        continuation.yield(devices)
        following = Task { [weak self] in await self?.run(generation) }
        return stream
    }

    private func end(_ generation: Int) {
        guard generation == self.generation else { return }
        end()
    }

    /// Nothing is followed any more, and how finished wakes ended is
    /// forgotten, since no page is left to say it.
    private func end() {
        generation += 1
        following?.cancel()
        following = nil
        continuation?.finish()
        continuation = nil
        devices.wakes = devices.wakes.filter { $0.value == .pending }
    }

    /// Reads the registry again: a first read that failed, asked for again.
    public func refresh() async {
        guard continuation != nil else { return }
        await read(generation)
    }

    /// Asks the computer to send a wake signal for a linked computer it
    /// lists as offline. The computer shows online only when the registry
    /// says its link is back.
    public func wake(_ nodeId: String) {
        guard continuation != nil, devices.wakes[nodeId] != .pending, sleeping(nodeId) else { return }
        var next = devices
        next.wakes[nodeId] = .pending
        publish(next)
        let client = client
        Task { [weak self] in
            let wake: DeviceWake
            do { wake = DeviceWake(try await client.wakeMeshNode(nodeId)) }
            catch { wake = DeviceWake(failure: error) }
            await self?.settle(nodeId, wake)
        }
    }

    private func run(_ generation: Int) async {
        let events = await store.events(matching: Self.events)
        await read(generation)
        for await event in events {
            guard generation == self.generation, !Task.isCancelled else { return }
            switch event {
            case .event(let envelope):
                guard let registry = Self.registry(envelope["payload"]) else { continue }
                adopt(registry)
            case .resync:
                // Some events may have been missed, or the computer
                // started over and its versions with it: read whole again.
                version = nil
                await read(generation)
            }
        }
    }

    private func read(_ generation: Int) async {
        var registry: MeshNodeListResponse?
        do {
            if try await client.servesMesh() { registry = try await client.meshNodes() }
        } catch AgentClientError.status(404, _, _) {
            // It says it keeps one and lacks the route: the older computer it is.
            registry = nil
        } catch {
            guard generation == self.generation else { return }
            // What is known stays; only a first read has nothing to show.
            if case .ready = devices.state { return }
            publish(Devices(state: .failed, wakes: devices.wakes))
            return
        }
        guard generation == self.generation else { return }
        guard let registry else {
            version = nil
            publish(Devices(state: .unavailable))
            return
        }
        adopt(registry)
    }

    /// The registry from a read or an event. UUIDv7 text orders by time,
    /// so an equal or older one is a late arrival and is dropped.
    private func adopt(_ registry: MeshNodeListResponse) {
        #if DEBUG
        dispatchPrecondition(condition: .notOnQueue(.main))
        #endif
        if let version, registry.version <= version { return }
        version = registry.version
        // A wake speaks only for a computer still listed and still
        // offline; one on its way stays until it is answered.
        let wakes = devices.wakes.filter { $0.value == .pending || Self.sleeping($0.key, in: registry.nodes) }
        publish(Devices(state: .ready(registry.nodes), wakes: wakes))
    }

    private func settle(_ nodeId: String, _ wake: DeviceWake) {
        var next = devices
        next.wakes[nodeId] = continuation != nil && sleeping(nodeId) ? wake : nil
        publish(next)
    }

    /// Hands the page what changed, and nothing when nothing did.
    private func publish(_ next: Devices) {
        guard next != devices else { return }
        devices = next
        continuation?.yield(next)
    }

    private func sleeping(_ nodeId: String) -> Bool {
        guard case .ready(let nodes) = devices.state else { return false }
        return Self.sleeping(nodeId, in: nodes)
    }

    /// Whether `nodeId` is a linked computer listed as offline: the only
    /// kind there is anything to wake.
    static func sleeping(_ nodeId: String, in nodes: [MeshNode]) -> Bool {
        nodes.contains { $0.nodeId == nodeId && !$0.isSelf && !$0.online }
    }

    private static func registry(_ payload: JSONValue?) -> MeshNodeListResponse? {
        guard let payload, let data = try? JSONEncoder().encode(payload) else { return nil }
        return try? JSONDecoder().decode(MeshNodeListResponse.self, from: data)
    }
}
