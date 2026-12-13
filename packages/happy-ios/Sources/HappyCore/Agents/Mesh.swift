import Foundation
import HappyWire

// The computer's registry of itself and the computers linked with it
// (happy-agent `API.md`, "Mesh"), field for field as
// `happy-agent-client/sources/protocol/mesh.ts` has it. A field the daemon
// may send as `null` is required here too: only `null` is nil, and a
// missing one is an answer this app does not read. Only fields marked
// `Type.Optional(...)` in `mesh.ts` may be left out.

/// One interface a wake signal can be aimed at.
public struct MeshInterface: Decodable, Equatable, Sendable {
    public var name: String
    public var address: String
    public var netmask: String
    public var broadcast: String
    public var mac: String

    public init(name: String, address: String, netmask: String, broadcast: String, mac: String) {
        self.name = name; self.address = address; self.netmask = netmask; self.broadcast = broadcast; self.mac = mac
    }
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

/// Desired control state for one pair of computers `(a, b)`.
public enum LinkWant: String, Codable, Equatable, Hashable, Sendable {
    case both
    case aControlsB
    case bControlsA
    case none

    /// The same desired state with the pair `(a, b)` reversed to `(b, a)`.
    public var flipped: LinkWant {
        switch self {
        case .both: .both
        case .aControlsB: .bControlsA
        case .bControlsA: .aControlsB
        case .none: .none
        }
    }
}

/// One configured peer as reported in a node's `record.links.peers`.
public struct MeshLinksPeer: Codable, Equatable, Sendable {
    public var nodeId: String
    public var name: String
    public var platform: String
    public var peerControlsThis: Bool

    public init(nodeId: String, name: String, platform: String, peerControlsThis: Bool) {
        self.nodeId = nodeId; self.name = name; self.platform = platform; self.peerControlsThis = peerControlsThis
    }
}

/// One computer a paired phone reports being paired with.
public struct MeshLinksPhoneComputer: Codable, Equatable, Sendable {
    public var nodeId: String
    public var deviceId: String
    public var name: String
    public var platform: String

    public init(nodeId: String, deviceId: String, name: String, platform: String) {
        self.nodeId = nodeId; self.deviceId = deviceId; self.name = name; self.platform = platform
    }
}

/// One paired phone on a node, with its optional self-report.
public struct MeshLinksPhone: Codable, Equatable, Sendable {
    public var deviceId: String
    /// Nullable in `mesh.ts`: must be present as string or null.
    public var phoneId: String?
    public var name: String
    public var platform: String
    public var computers: [MeshLinksPhoneComputer]

    enum CodingKeys: String, CodingKey { case deviceId, phoneId, name, platform, computers }

    public init(deviceId: String, phoneId: String?, name: String, platform: String, computers: [MeshLinksPhoneComputer]) {
        self.deviceId = deviceId; self.phoneId = phoneId; self.name = name; self.platform = platform; self.computers = computers
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        deviceId = try values.decode(String.self, forKey: .deviceId)
        phoneId = try values.decode(String?.self, forKey: .phoneId)
        name = try values.decode(String.self, forKey: .name)
        platform = try values.decode(String.self, forKey: .platform)
        computers = try values.decode([MeshLinksPhoneComputer].self, forKey: .computers)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(deviceId, forKey: .deviceId)
        try values.encode(phoneId, forKey: .phoneId)
        try values.encode(name, forKey: .name)
        try values.encode(platform, forKey: .platform)
        try values.encode(computers, forKey: .computers)
    }
}

/// One pending pair change waiting for offline peer(s) to come online.
public struct MeshLinksPending: Codable, Equatable, Sendable {
    public var a: String
    public var b: String
    public var want: LinkWant
    public var waitingFor: [String]

    public init(a: String, b: String, want: LinkWant, waitingFor: [String]) {
        self.a = a; self.b = b; self.want = want; self.waitingFor = waitingFor
    }
}

/// Optional device-map facts carried in a node's mesh record.
public struct MeshLinks: Codable, Equatable, Sendable {
    public var peers: [MeshLinksPeer]
    public var phones: [MeshLinksPhone]
    public var pending: [MeshLinksPending]

    public init(peers: [MeshLinksPeer], phones: [MeshLinksPhone], pending: [MeshLinksPending]) {
        self.peers = peers; self.phones = phones; self.pending = pending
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
    /// Optional device-map links: peers and control flags, paired phones, and pending changes.
    public var links: MeshLinks?

    enum CodingKeys: String, CodingKey {
        case name, platform, arch, hostname, version, cpu, memoryBytes, gpus, services, interfaces, tailscale, links
    }

    public init(name: String, platform: String, arch: String, hostname: String, version: String, cpu: CPU, memoryBytes: Int64,
                gpus: [MeshGpu], services: [String: JSONValue], interfaces: [MeshInterface], tailscale: [String], links: MeshLinks? = nil) {
        self.name = name; self.platform = platform; self.arch = arch; self.hostname = hostname; self.version = version
        self.cpu = cpu; self.memoryBytes = memoryBytes; self.gpus = gpus; self.services = services
        self.interfaces = interfaces; self.tailscale = tailscale; self.links = links
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        platform = try values.decode(String.self, forKey: .platform)
        arch = try values.decode(String.self, forKey: .arch)
        hostname = try values.decode(String.self, forKey: .hostname)
        version = try values.decode(String.self, forKey: .version)
        cpu = try values.decode(CPU.self, forKey: .cpu)
        memoryBytes = try values.decode(Int64.self, forKey: .memoryBytes)
        gpus = try values.decode([MeshGpu].self, forKey: .gpus)
        services = try values.decode([String: JSONValue].self, forKey: .services)
        interfaces = try values.decode([MeshInterface].self, forKey: .interfaces)
        tailscale = try values.decode([String].self, forKey: .tailscale)
        links = try values.decodeIfPresent(MeshLinks.self, forKey: .links)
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
    /// Where a peer's settings come from: `config`, `pairing`, `runtime`. Absent for self and older daemons.
    public var source: String?
    /// Whether `DELETE /v0/mesh/nodes/:nodeId` can remove this peer. Absent for self and older daemons.
    public var removable: Bool?
    /// Whether this computer lets that peer control it. Absent for self and older daemons.
    public var peerControlsThis: Bool?

    enum CodingKeys: String, CodingKey {
        case nodeId, isSelf = "self", online, since, record, recordedAt, wakeable, source, removable, peerControlsThis
    }

    public init(nodeId: String?, isSelf: Bool, online: Bool, since: Int64?, record: MeshNodeRecord?, recordedAt: Int64?, wakeable: Bool,
                source: String? = nil, removable: Bool? = nil, peerControlsThis: Bool? = nil) {
        self.nodeId = nodeId; self.isSelf = isSelf; self.online = online; self.since = since
        self.record = record; self.recordedAt = recordedAt; self.wakeable = wakeable
        self.source = source; self.removable = removable; self.peerControlsThis = peerControlsThis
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
        source = try values.decodeIfPresent(String.self, forKey: .source)
        removable = try values.decodeIfPresent(Bool.self, forKey: .removable)
        peerControlsThis = try values.decodeIfPresent(Bool.self, forKey: .peerControlsThis)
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

/// One open invitation to join a node (`API.md`, "Mesh pairing").
public struct MeshInvitation: Decodable, Equatable, Sendable {
    public var invitationId: String
    public var nodeId: String
    public var name: String
    public var createdAt: Int64
    public var expiresAt: Int64
    public var addresses: [String]
    public var loopbackOnly: Bool

    public init(invitationId: String, nodeId: String, name: String, createdAt: Int64, expiresAt: Int64, addresses: [String], loopbackOnly: Bool) {
        self.invitationId = invitationId; self.nodeId = nodeId; self.name = name
        self.createdAt = createdAt; self.expiresAt = expiresAt; self.addresses = addresses; self.loopbackOnly = loopbackOnly
    }
}

/// `POST /v0/mesh/pairing/invitations`. `code` is a one-time secret: never logged or persisted.
public struct MeshInvitationCreateResponse: Decodable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var invitation: MeshInvitation
    public var code: String

    public init(invitation: MeshInvitation, code: String) {
        self.invitation = invitation; self.code = code
    }

    public var description: String { "MeshInvitationCreateResponse(invitationId: \(invitation.invitationId), nodeId: \(invitation.nodeId))" }
    public var debugDescription: String { description }
}

/// `GET /v0/mesh/pairing/invitations`.
public struct MeshInvitationListResponse: Decodable, Equatable, Sendable {
    public var invitations: [MeshInvitation]

    public init(invitations: [MeshInvitation]) { self.invitations = invitations }
}

/// `DELETE /v0/mesh/pairing/invitations/:invitationId`.
public struct MeshInvitationCancelResponse: Decodable, Equatable, Sendable {
    public var invitationId: String
    public var cancelled: Bool

    enum CodingKeys: String, CodingKey { case invitationId, cancelled }

    public init(invitationId: String, cancelled: Bool = true) {
        self.invitationId = invitationId; self.cancelled = cancelled
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        invitationId = try values.decode(String.self, forKey: .invitationId)
        cancelled = try values.decode(Bool.self, forKey: .cancelled)
        guard cancelled else {
            throw DecodingError.dataCorruptedError(forKey: .cancelled, in: values, debugDescription: "cancelled must be true")
        }
    }
}

/// `POST /v0/mesh/pairing/accept` request. `code` is never logged or persisted.
public struct MeshPairingAcceptRequest: Encodable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var code: String

    public init(code: String) { self.code = code }

    public var description: String { "MeshPairingAcceptRequest(<redacted>)" }
    public var debugDescription: String { description }
}

/// `POST /v0/mesh/pairing/accept` response.
public struct MeshPairingAcceptResponse: Decodable, Equatable, Sendable {
    public var nodeId: String
    public var name: String
    public var address: String
    public var online: Bool

    public init(nodeId: String, name: String, address: String, online: Bool) {
        self.nodeId = nodeId; self.name = name; self.address = address; self.online = online
    }
}

/// `DELETE /v0/mesh/nodes/:nodeId`.
public struct MeshNodeRemoveResponse: Decodable, Equatable, Sendable {
    public var nodeId: String
    public var removed: Bool
    public var peerForgot: Bool
    public var peerOutcome: String
    public var message: String

    enum CodingKeys: String, CodingKey { case nodeId, removed, peerForgot, peerOutcome, message }

    public init(nodeId: String, removed: Bool = true, peerForgot: Bool, peerOutcome: String, message: String) {
        self.nodeId = nodeId; self.removed = removed; self.peerForgot = peerForgot
        self.peerOutcome = peerOutcome; self.message = message
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        nodeId = try values.decode(String.self, forKey: .nodeId)
        removed = try values.decode(Bool.self, forKey: .removed)
        guard removed else {
            throw DecodingError.dataCorruptedError(forKey: .removed, in: values, debugDescription: "removed must be true")
        }
        peerForgot = try values.decode(Bool.self, forKey: .peerForgot)
        peerOutcome = try values.decode(String.self, forKey: .peerOutcome)
        message = try values.decode(String.self, forKey: .message)
    }
}

/// Per-end outcome of `PUT /v0/mesh/links`.
public enum MeshLinkEndStatus: String, Codable, Equatable, Sendable {
    case done
    case pending
    case outOfReach
}

/// Failure details returned by `PUT /v0/mesh/links` when an attempted step failed.
public struct MeshLinkFailure: Codable, Equatable, Sendable {
    public var reason: String
    public var message: String

    public init(reason: String, message: String) {
        self.reason = reason; self.message = message
    }
}

/// `PUT /v0/mesh/links` request.
public struct MeshLinksUpdateRequest: Codable, Equatable, Sendable {
    public var a: String
    public var b: String
    public var want: LinkWant
    public var idempotencyKey: String

    public init(a: String, b: String, want: LinkWant, idempotencyKey: String) {
        self.a = a; self.b = b; self.want = want; self.idempotencyKey = idempotencyKey
    }
}

/// `PUT /v0/mesh/links` response. `failed` is required nullable.
public struct MeshLinksUpdateResponse: Decodable, Equatable, Sendable {
    public var a: MeshLinkEndStatus
    public var b: MeshLinkEndStatus
    public var failed: MeshLinkFailure?

    enum CodingKeys: String, CodingKey { case a, b, failed }

    public init(a: MeshLinkEndStatus, b: MeshLinkEndStatus, failed: MeshLinkFailure?) {
        self.a = a; self.b = b; self.failed = failed
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        a = try values.decode(MeshLinkEndStatus.self, forKey: .a)
        b = try values.decode(MeshLinkEndStatus.self, forKey: .b)
        failed = try values.decode(MeshLinkFailure?.self, forKey: .failed)
    }
}

/// `PUT /v0/mesh/phone` request (phone credentials only).
public struct MeshPhoneReportRequest: Codable, Equatable, Sendable {
    public var phoneId: String
    public var name: String
    public var platform: String
    public var computers: [MeshLinksPhoneComputer]

    public init(phoneId: String, name: String, platform: String, computers: [MeshLinksPhoneComputer]) {
        self.phoneId = phoneId; self.name = name; self.platform = platform; self.computers = computers
    }
}

/// `PUT /v0/mesh/phone` response.
public typealias MeshPhoneReportResponse = MeshLinksPhone

/// A refused mesh pairing or links request carrying the daemon's typed `reason`.
public struct MeshPairingError: Error, Equatable, Sendable {
    public var status: Int
    public var code: String?
    public var reason: String?
    public var message: String?

    public init(status: Int, code: String?, reason: String?, message: String?) {
        self.status = status; self.code = code; self.reason = reason; self.message = message
    }
}

extension AgentClient {
    /// Deadline for `POST /v0/mesh/pairing/accept`, which tries each offered
    /// address in turn and waits for the peer session.
    public static let meshAcceptDeadline: Duration = .seconds(60)

    /// Whether the computer keeps a registry of the computers linked with
    /// it (`capabilities.mesh`): the routes below are asked only then.
    public func servesMesh() async throws -> Bool {
        try await served()["capabilities"]?["mesh"]?.boolValue == true
    }

    /// Whether the computer supports device linking (`capabilities.meshPairing`).
    public func servesMeshPairing() async throws -> Bool {
        try await served()["capabilities"]?["meshPairing"]?.boolValue == true
    }

    /// Whether this computer should show Settings › Devices (`mesh` or `meshPairing`).
    public func servesDevices() async throws -> Bool {
        let caps = try await served()["capabilities"]
        return caps?["mesh"]?.boolValue == true || caps?["meshPairing"]?.boolValue == true
    }

    public func meshNodes() async throws -> MeshNodeListResponse {
        try await decode(MeshNodeListResponse.self, "GET", "/v0/mesh/nodes")
    }

    /// Asks the computer to send a wake signal for `nodeId`, itself or
    /// through another that is on. The request has no fields.
    public func wakeMeshNode(_ nodeId: String) async throws -> MeshWakeResponse {
        try await decode(MeshWakeResponse.self, "POST", "/v0/mesh/nodes/\(Self.escape(nodeId))/wake", json: .object([:]))
    }

    /// Opens a single-use mesh pairing invitation (`POST /v0/mesh/pairing/invitations`).
    public func createMeshInvitation() async throws -> MeshInvitationCreateResponse {
        try await meshDecode(MeshInvitationCreateResponse.self, "POST", "/v0/mesh/pairing/invitations", body: Data("{}".utf8))
    }

    /// Cancels an open mesh pairing invitation (`DELETE /v0/mesh/pairing/invitations/:invitationId`).
    public func cancelMeshInvitation(_ invitationId: String) async throws -> MeshInvitationCancelResponse {
        try await meshDecode(MeshInvitationCancelResponse.self, "DELETE", "/v0/mesh/pairing/invitations/\(Self.escape(invitationId))")
    }

    /// Accepts a mesh pairing code (`POST /v0/mesh/pairing/accept`) with a 60-second deadline.
    /// The code is held only in memory and never logged or persisted.
    public func acceptMeshPairing(code: String, deadline: Duration = AgentClient.meshAcceptDeadline) async throws -> MeshPairingAcceptResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let payload = try encoder.encode(MeshPairingAcceptRequest(code: code))
        return try await withThrowingTaskGroup(of: MeshPairingAcceptResponse.self) { group in
            group.addTask {
                try await self.meshDecode(MeshPairingAcceptResponse.self, "POST", "/v0/mesh/pairing/accept", body: payload, timeout: deadline)
            }
            group.addTask {
                try await Task.sleep(for: deadline)
                throw PairingError.unavailable
            }
            defer { group.cancelAll() }
            guard let response = try await group.next() else { throw PairingError.unavailable }
            return response
        }
    }

    /// Removes a linked computer (`DELETE /v0/mesh/nodes/:nodeId`).
    public func removeMeshNode(_ nodeId: String) async throws -> MeshNodeRemoveResponse {
        try await meshDecode(MeshNodeRemoveResponse.self, "DELETE", "/v0/mesh/nodes/\(Self.escape(nodeId))")
    }

    /// Applies a desired link state for `(a, b)` on this computer (`PUT /v0/mesh/links`).
    public func updateMeshLinks(_ request: MeshLinksUpdateRequest) async throws -> MeshLinksUpdateResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let payload = try encoder.encode(request)
        return try await meshDecode(MeshLinksUpdateResponse.self, "PUT", "/v0/mesh/links", body: payload)
    }

    /// Sends this phone's device-map self-report (`PUT /v0/mesh/phone`).
    public func reportMeshPhone(_ request: MeshPhoneReportRequest) async throws -> MeshPhoneReportResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let payload = try encoder.encode(request)
        return try await meshDecode(MeshPhoneReportResponse.self, "PUT", "/v0/mesh/phone", body: payload)
    }

    /// Revokes this phone's own paired device credential on the computer (`DELETE /v0/mobile-connector/devices/:deviceId`).
    public func revokeSelfDevice(_ deviceId: String) async throws {
        _ = try await send("DELETE", "/v0/mobile-connector/devices/\(Self.escape(deviceId))")
    }

    private func meshDecode<T: Decodable>(_ type: T.Type, _ method: String, _ path: String, body: Data? = nil, timeout: Duration? = nil) async throws -> T {
        let response = try await exchange(method, path, raw: body, timeout: timeout)
        guard (200..<300).contains(response.status) else {
            let failure = try? JSONValue.decode(response.body)
            let nested = failure?["error"]?.objectValue
            let code = failure?["code"]?.stringValue ?? nested?["code"]?.stringValue
            let reason = failure?["reason"]?.stringValue ?? nested?["reason"]?.stringValue
            let message = failure?["error"]?.stringValue ?? nested?["message"]?.stringValue
            throw MeshPairingError(status: response.status, code: code, reason: reason, message: message)
        }
        do { return try JSONDecoder().decode(T.self, from: response.body) }
        catch { throw AgentClientError.invalidResponse }
    }
}
