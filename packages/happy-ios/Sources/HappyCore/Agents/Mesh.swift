import Foundation
import HappyWire

// The computer's registry of itself and the computers linked with it
// (happy-agent `API.md`, "Mesh"), field for field as
// `happy-agent-client/sources/protocol/mesh.ts` has it. A field the daemon
// may send as `null` is required here too: only `null` is nil, and a
// missing one is an answer this app does not read. The two the daemon
// marks optional (`error`) are the only ones that may be left out.

/// One interface a wake signal can be aimed at.
public struct MeshInterface: Decodable, Equatable, Sendable {
    public var name: String
    public var address: String
    public var netmask: String
    public var broadcast: String
    public var mac: String
}

public struct MeshGpu: Decodable, Equatable, Sendable {
    public var name: String
    /// `nvidia`, `amd`, `apple`, `intel` or `other`; a newer computer may name more.
    public var vendor: String
    /// Its own memory in bytes; nil where the machine reports none.
    public var vramBytes: Int64?

    enum CodingKeys: String, CodingKey { case name, vendor, vramBytes }

    public init(name: String, vendor: String, vramBytes: Int64?) {
        self.name = name; self.vendor = vendor; self.vramBytes = vramBytes
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        vendor = try values.decode(String.self, forKey: .vendor)
        vramBytes = try values.decode(Int64?.self, forKey: .vramBytes)
    }
}

/// What a computer said about itself, as it last announced it.
public struct MeshNodeRecord: Decodable, Equatable, Sendable {
    public struct CPU: Decodable, Equatable, Sendable {
        public var model: String
        /// Logical cores.
        public var cores: Int

        public init(model: String, cores: Int) { self.model = model; self.cores = cores }
    }

    /// The installation's display name.
    public var name: String
    /// The runtime's own name for it: `darwin`, `win32`, `linux`, and so on.
    public var platform: String
    public var arch: String
    public var hostname: String
    public var version: String
    public var cpu: CPU
    public var memoryBytes: Int64
    public var gpus: [MeshGpu]
    /// What it offers beyond its hardware, one property a service. The
    /// daemon defines none yet; each is kept by its name.
    public var services: [String: JSONValue]
    public var interfaces: [MeshInterface]
    public var tailscale: [String]

    public init(name: String, platform: String, arch: String, hostname: String, version: String, cpu: CPU, memoryBytes: Int64,
                gpus: [MeshGpu], services: [String: JSONValue], interfaces: [MeshInterface], tailscale: [String]) {
        self.name = name; self.platform = platform; self.arch = arch; self.hostname = hostname; self.version = version
        self.cpu = cpu; self.memoryBytes = memoryBytes; self.gpus = gpus; self.services = services
        self.interfaces = interfaces; self.tailscale = tailscale
    }
}

/// One computer: the one that answered, or one linked with it.
public struct MeshNode: Decodable, Equatable, Sendable {
    /// Nil only for the computer that answered, while it has no ID of its own.
    public var nodeId: String?
    /// The computer that answered: exactly one in a registry.
    public var isSelf: Bool
    /// Whether its link is up. Always true for the computer that answered.
    public var online: Bool
    /// Epoch milliseconds. Online: when its link came up (the computer
    /// that answered: when it started). Offline: when it was last online,
    /// nil if it never was.
    public var since: Int64?
    /// Nil before it has said anything about itself.
    public var record: MeshNodeRecord?
    public var recordedAt: Int64?
    /// Whether `record` lists an interface a wake signal can be aimed at.
    public var wakeable: Bool

    enum CodingKeys: String, CodingKey {
        case nodeId, isSelf = "self", online, since, record, recordedAt, wakeable
    }

    public init(nodeId: String?, isSelf: Bool, online: Bool, since: Int64?, record: MeshNodeRecord?, recordedAt: Int64?, wakeable: Bool) {
        self.nodeId = nodeId; self.isSelf = isSelf; self.online = online; self.since = since
        self.record = record; self.recordedAt = recordedAt; self.wakeable = wakeable
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        nodeId = try values.decode(String?.self, forKey: .nodeId)
        isSelf = try values.decode(Bool.self, forKey: .isSelf)
        online = try values.decode(Bool.self, forKey: .online)
        since = try values.decode(Int64?.self, forKey: .since)
        record = try values.decode(MeshNodeRecord?.self, forKey: .record)
        recordedAt = try values.decode(Int64?.self, forKey: .recordedAt)
        wakeable = try values.decode(Bool.self, forKey: .wakeable)
    }
}

/// `GET /v0/mesh/nodes`, and a `mesh.updated` event's payload: the
/// computer that answered first, then every one linked with it.
public struct MeshNodeListResponse: Decodable, Equatable, Sendable {
    /// A UUIDv7 naming the whole registry: greater is newer.
    public var version: String
    public var nodes: [MeshNode]

    public init(version: String, nodes: [MeshNode]) { self.version = version; self.nodes = nodes }
}

/// One wake signal as one interface sent it.
public struct MeshWakePacket: Decodable, Equatable, Sendable {
    public var interface: String
    public var address: String
    public var mac: String
    public var destinations: [String]
    /// Only when the operating system refused to send it.
    public var error: String?
}

/// What one computer did when asked to send.
public struct MeshWakeAttempt: Decodable, Equatable, Sendable {
    public var nodeId: String
    public var isSelf: Bool
    /// `sent`, `no_interface_on_subnet`, `send_failed` or `unreachable`;
    /// one this app does not know is not sent.
    public var outcome: String
    public var packets: [MeshWakePacket]
    public var error: String?

    enum CodingKeys: String, CodingKey { case nodeId, isSelf = "self", outcome, packets, error }
}

/// `POST /v0/mesh/nodes/:nodeId/wake`.
public struct MeshWakeResponse: Decodable, Equatable, Sendable {
    public var nodeId: String
    /// Whether a signal left some computer. It does not say the computer woke.
    public var sent: Bool
    /// `sent`, or why nothing was: `self`, `no_record`, `no_interfaces`,
    /// `no_node_on_subnet` or `send_failed`. `sent` alone decides success.
    public var outcome: String
    public var message: String
    public var attempts: [MeshWakeAttempt]
}

extension AgentClient {
    /// Whether the computer keeps a registry of the computers linked with
    /// it (`capabilities.mesh`): the routes below are asked only then.
    public func servesMesh() async throws -> Bool {
        try await served()["capabilities"]?["mesh"]?.boolValue == true
    }

    public func meshNodes() async throws -> MeshNodeListResponse {
        try await decode(MeshNodeListResponse.self, "GET", "/v0/mesh/nodes")
    }

    /// Asks the computer to send a wake signal for `nodeId`, itself or
    /// through another that is on. The request has no fields.
    public func wakeMeshNode(_ nodeId: String) async throws -> MeshWakeResponse {
        try await decode(MeshWakeResponse.self, "POST", "/v0/mesh/nodes/\(Self.escape(nodeId))/wake", json: .object([:]))
    }
}
