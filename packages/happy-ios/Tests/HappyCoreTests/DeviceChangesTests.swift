import Foundation
import HappyWire
import XCTest
@testable import HappyCore

/// In-memory fake computer daemon supporting all device-linking routes.
private actor FakeMeshDaemon: AgentTransport {
    var nodeId: String?
    let mintNodeIdOnPair: String?
    let name: String
    let platform: String
    var online: Bool = true
    var meshPairing: Bool = true
    var peers: [String: (peerControlsThis: Bool, thisControlsPeer: Bool, removable: Bool)] = [:]
    var daemonPending: [MeshLinksPending] = []
    var failAcceptWith: (Int, String)?
    var failNextAcceptOnce: (Int, String)?
    var returnOutOfReachLinksCount: Int = 0
    var linkRequests: [MeshLinksUpdateRequest] = []
    var lastPhoneReport: MeshPhoneReportRequest?
    var phoneReportCount = 0
    var cancelledInvitations: [String] = []
    var revokedDeviceIds: [String] = []
    var routes: [String] = []
    var sharedOrderLog: OrderLog?

    private var invCounter = 0

    init(nodeId: String?, name: String, platform: String = "darwin", mintNodeIdOnPair: String? = nil, orderLog: OrderLog? = nil) {
        self.nodeId = nodeId
        self.mintNodeIdOnPair = mintNodeIdOnPair
        self.name = name
        self.platform = platform
        self.sharedOrderLog = orderLog
    }

    func setOnline(_ value: Bool) { online = value }
    func setPeer(_ other: String, peerControlsThis: Bool, thisControlsPeer: Bool, removable: Bool = true) {
        peers[other] = (peerControlsThis, thisControlsPeer, removable)
    }
    func setDaemonPending(_ pending: [MeshLinksPending]) { daemonPending = pending }
    func setFailAccept(_ failure: (Int, String)?) { failAcceptWith = failure }
    func setFailNextAcceptOnce(_ failure: (Int, String)?) { failNextAcceptOnce = failure }
    func setReturnOutOfReachLinksCount(_ count: Int) { returnOutOfReachLinksCount = count }

    func request(method: String, path: String, credential: String, body: Data?, headers: [String: String]) async throws -> HTTP1Response {
        guard online else { throw URLError(.cannotConnectToHost) }
        routes.append("\(method) \(path)")

        func ok(_ json: String) -> HTTP1Response { HTTP1Response(status: 200, body: Data(json.utf8)) }
        func err(_ status: Int, _ code: String) -> HTTP1Response {
            HTTP1Response(status: status, body: Data(#"{"error":"\#(code)","code":"\#(code)"}"#.utf8))
        }

        switch (method, path) {
        case ("GET", "/v0/health"):
            return ok(#"{"ready":true,"capabilities":{"mesh":true,"meshPairing":\#(meshPairing)}}"#)
        case ("GET", "/v0/mesh/nodes"):
            return ok(makeNodesJSON())
        case ("POST", "/v0/mesh/pairing/invitations"):
            if nodeId == nil, let minted = mintNodeIdOnPair {
                nodeId = minted
            }
            let selfId = nodeId ?? "unknown"
            invCounter += 1
            let invId = "inv-\(selfId)-\(invCounter)"
            return ok(#"{"invitation":{"invitationId":"\#(invId)","nodeId":"\#(selfId)","name":"\#(name)","createdAt":1000,"expiresAt":601000,"addresses":["127.0.0.1:4100"],"loopbackOnly":true},"code":"secret-\#(selfId)-\#(invCounter)"}"#)
        case ("DELETE", _) where path.hasPrefix("/v0/mesh/pairing/invitations/"):
            let invId = String(path.dropFirst("/v0/mesh/pairing/invitations/".count))
            cancelledInvitations.append(invId)
            return ok(#"{"invitationId":"\#(invId)","cancelled":true}"#)
        case ("POST", "/v0/mesh/pairing/accept"):
            if let once = failNextAcceptOnce {
                failNextAcceptOnce = nil
                return err(once.0, once.1)
            }
            if let fail = failAcceptWith {
                return err(fail.0, fail.1)
            }
            if nodeId == nil, let minted = mintNodeIdOnPair {
                nodeId = minted
            }
            // Extract target nodeId from our synthetic code "secret-<nodeId>-<n>".
            let req = try JSONDecoder().decode(AcceptBody.self, from: body ?? Data())
            let parts = req.code.split(separator: "-")
            let target = parts.count >= 2 ? String(parts[1]) : "unknown"
            peers[target] = (true, true, true)
            return ok(#"{"nodeId":"\#(target)","name":"\#(target)","address":"127.0.0.1:4100","online":true}"#)
        case ("PUT", "/v0/mesh/links"):
            let req = try JSONDecoder().decode(MeshLinksUpdateRequest.self, from: body ?? Data())
            linkRequests.append(req)
            let selfId = nodeId ?? "unknown"
            await sharedOrderLog?.record("\(selfId):\(req.want.rawValue)")
            if returnOutOfReachLinksCount > 0 {
                returnOutOfReachLinksCount -= 1
                return ok(#"{"a":"outOfReach","b":"outOfReach","failed":null}"#)
            }
            daemonPending.removeAll { DevicePair($0.a, $0.b) == DevicePair(req.a, req.b) }
            let other = req.a == selfId ? req.b : req.a
            let isA = (req.a == selfId)
            let peerControlsThis: Bool
            let thisControlsPeer: Bool
            switch req.want {
            case .both: peerControlsThis = true; thisControlsPeer = true
            case .aControlsB: peerControlsThis = !isA; thisControlsPeer = isA
            case .bControlsA: peerControlsThis = isA; thisControlsPeer = !isA
            case .none: peerControlsThis = false; thisControlsPeer = false
            }
            if req.want == .none {
                peers.removeValue(forKey: other)
            } else {
                peers[other] = (peerControlsThis, thisControlsPeer, true)
            }
            let aStatus = (req.a == selfId) ? "done" : "outOfReach"
            let bStatus = (req.b == selfId) ? "done" : "outOfReach"
            return ok(#"{"a":"\#(aStatus)","b":"\#(bStatus)","failed":null}"#)
        case ("DELETE", _) where path.hasPrefix("/v0/mesh/nodes/"):
            let target = String(path.dropFirst("/v0/mesh/nodes/".count))
            peers.removeValue(forKey: target)
            return ok(#"{"nodeId":"\#(target)","removed":true,"peerForgot":false,"peerOutcome":"unreachable","message":"Removed locally."}"#)
        case ("PUT", "/v0/mesh/phone"):
            if let body, let report = try? JSONDecoder().decode(MeshPhoneReportRequest.self, from: body) {
                lastPhoneReport = report
                phoneReportCount += 1
            }
            let selfId = nodeId ?? "unknown"
            return ok(#"{"deviceId":"dev-\#(selfId)","phoneId":"p_test","name":"Test iPhone","platform":"ios","computers":[]}"#)
        case ("DELETE", _) where path.hasPrefix("/v0/mobile-connector/devices/"):
            let devId = String(path.dropFirst("/v0/mobile-connector/devices/".count))
            revokedDeviceIds.append(devId)
            return ok(#"{"removed":true}"#)
        default:
            return err(404, "not_found")
        }
    }

    private struct AcceptBody: Decodable { let code: String }

    private func makeNodesJSON() -> String {
        let peerLinks = peers.keys.sorted().map { key -> String in
            let p = peers[key]!
            return #"{"nodeId":"\#(key)","name":"\#(key)","platform":"darwin","peerControlsThis":\#(p.peerControlsThis)}"#
        }.joined(separator: ",")
        let pendingLinks = daemonPending.map { p -> String in
            let waitJson = p.waitingFor.map { #""\#($0)""# }.joined(separator: ",")
            return #"{"a":"\#(p.a)","b":"\#(p.b)","want":"\#(p.want.rawValue)","waitingFor":[\#(waitJson)]}"#
        }.joined(separator: ",")
        let selfNodeIdJson = nodeId.map { #""\#($0)""# } ?? "null"
        let hostPrefix = nodeId ?? "fresh"
        var nodes = [
            #"{"nodeId":\#(selfNodeIdJson),"self":true,"online":true,"since":1000,"recordedAt":1000,"wakeable":false,"record":{"name":"\#(name)","platform":"\#(platform)","arch":"arm64","hostname":"\#(hostPrefix).local","version":"2026.12.0","cpu":{"model":"M4","cores":10},"memoryBytes":1024,"gpus":[],"services":{},"interfaces":[],"tailscale":[],"links":{"peers":[\#(peerLinks)],"phones":[],"pending":[\#(pendingLinks)]}}}"#
        ]
        for key in peers.keys.sorted() {
            let p = peers[key]!
            nodes.append(#"{"nodeId":"\#(key)","self":false,"online":true,"since":1000,"recordedAt":1000,"wakeable":false,"source":"pairing","removable":\#(p.removable),"peerControlsThis":\#(p.peerControlsThis),"record":null}"#)
        }
        return #"{"version":"v-\#(routes.count)","nodes":[\#(nodes.joined(separator: ","))]}"#
    }

    func stream(path: String, credential: String, headers: [String: String]) async throws -> HTTP1Stream { throw URLError(.cannotConnectToHost) }
    func reset() async {}
    func close() async {}
}

private actor OrderLog {
    private(set) var entries: [String] = []
    func record(_ item: String) { entries.append(item) }
}

private actor FakeHost: DeviceChangesHost {
    var phone = ThisPhoneInfo(phoneId: "p_test", name: "Test iPhone", platform: "ios")
    var paired: [PairedComputerInfo] = []
    var daemons: [String: FakeMeshDaemon] = [:]
    var revoked: [String] = []

    func register(connectionId: String, deviceId: String, daemon: FakeMeshDaemon, status: ConnectionStatus = .connected) async {
        daemons[connectionId] = daemon
        let nodeId = await daemon.nodeId
        paired.append(PairedComputerInfo(
            connectionId: connectionId,
            deviceId: deviceId,
            nodeId: nodeId,
            name: daemon.name,
            platform: daemon.platform,
            status: status
        ))
    }

    func setStatus(_ connectionId: String, _ status: ConnectionStatus) {
        if let idx = paired.firstIndex(where: { $0.connectionId == connectionId }) {
            paired[idx].status = status
        }
    }

    func thisPhone() async -> ThisPhoneInfo { phone }
    func pairedComputers() async -> [PairedComputerInfo] { paired }
    func leaseClient(forConnectionId id: String) async -> DeviceClientLease? {
        guard let daemon = daemons[id] else { return nil }
        return DeviceClientLease(client: AgentClient(transport: daemon, token: "tok"), ownsClient: false)
    }
    func didDiscoverIdentity(connectionId: String, nodeId: String, platform: String?, name: String?) async {
        if let idx = paired.firstIndex(where: { $0.connectionId == connectionId }) {
            paired[idx].nodeId = nodeId
            if let platform { paired[idx].platform = platform }
            if let name { paired[idx].name = name }
        }
    }
    func didReadNodes(connectionId: String, response: MeshNodeListResponse) async {}
    func didRevokeSelf(connectionId: String) async {
        revoked.append(connectionId)
        paired.removeAll { $0.connectionId == connectionId }
    }
}

final class DeviceChangesTests: XCTestCase {
    private func tempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("device-changes-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testPairsTwoComputersAndAppliesOneWayDirection() async throws {
        let host = FakeHost()
        let a = FakeMeshDaemon(nodeId: "studio", name: "Studio")
        let b = FakeMeshDaemon(nodeId: "workshop", name: "Workshop", platform: "win32")
        await host.register(connectionId: "c-a", deviceId: "d-a", daemon: a)
        await host.register(connectionId: "c-b", deviceId: "d-b", daemon: b)

        let changes = DeviceChanges(host: host, directory: tempDir())
        await changes.request(a: "studio", b: "workshop", want: .aControlsB, current: .none)

        let remaining = await changes.currentOutbox()
        XCTAssertTrue(remaining.isEmpty, "completed change should drain from outbox")

        let aPeers = await a.peers
        let bPeers = await b.peers
        XCTAssertEqual(aPeers["workshop"]?.peerControlsThis, false, "studio does not let workshop control studio")
        XCTAssertEqual(bPeers["studio"]?.peerControlsThis, true, "workshop lets studio control workshop")
    }

    func testRetriesOppositeDirectionAndCancelsFailedInvitation() async throws {
        let host = FakeHost()
        let a = FakeMeshDaemon(nodeId: "studio", name: "Studio")
        let b = FakeMeshDaemon(nodeId: "workshop", name: "Workshop")
        // First accept on B fails with unreachable -> phone cancels A's invitation and retries with B inviting A.
        await b.setFailNextAcceptOnce((502, "unreachable"))
        await host.register(connectionId: "c-a", deviceId: "d-a", daemon: a)
        await host.register(connectionId: "c-b", deviceId: "d-b", daemon: b)

        let changes = DeviceChanges(host: host, directory: tempDir())
        await changes.request(a: "studio", b: "workshop", want: .both, current: .none)

        let cancelledA = await a.cancelledInvitations
        XCTAssertEqual(cancelledA.count, 1, "failed invitation must be cancelled")
        let outbox = await changes.currentOutbox()
        XCTAssertTrue(outbox.isEmpty, "opposite direction retry should succeed")
    }

    func testOutboxPersistsWhileOfflineAndFinishesWhenOnline() async throws {
        let dir = tempDir()
        let host = FakeHost()
        let a = FakeMeshDaemon(nodeId: "studio", name: "Studio")
        let b = FakeMeshDaemon(nodeId: "workshop", name: "Workshop")
        await b.setOnline(false)
        await host.register(connectionId: "c-a", deviceId: "d-a", daemon: a, status: .connected)
        await host.register(connectionId: "c-b", deviceId: "d-b", daemon: b, status: .retrying)

        let changes = DeviceChanges(host: host, directory: dir)
        await changes.request(a: "studio", b: "workshop", want: .both, current: .none)

        let pending = await changes.currentOutbox()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending[0].waitingFor, ["workshop"])
        XCTAssertNil(pending[0].failure)

        // Ensure outbox file never contains any pairing secret.
        let persisted = try String(contentsOf: dir.appendingPathComponent(DeviceChanges.outboxFileName), encoding: .utf8)
        XCTAssertFalse(persisted.contains("secret-"))

        // Reload in a fresh DeviceChanges instance (simulates app restart) and bring B online.
        let reloaded = DeviceChanges(host: host, directory: dir)
        await b.setOnline(true)
        await host.setStatus("c-b", .connected)
        await reloaded.connectionChanged()

        let after = await reloaded.currentOutbox()
        XCTAssertTrue(after.isEmpty, "persisted outbox change must finish once B comes online")
    }

    func testNewerChangeReplacesOlderAndCurrentStateCancels() async throws {
        let host = FakeHost()
        let a = FakeMeshDaemon(nodeId: "studio", name: "Studio")
        let b = FakeMeshDaemon(nodeId: "workshop", name: "Workshop")
        await b.setOnline(false)
        await host.register(connectionId: "c-a", deviceId: "d-a", daemon: a, status: .connected)
        await host.register(connectionId: "c-b", deviceId: "d-b", daemon: b, status: .retrying)

        let changes = DeviceChanges(host: host, directory: tempDir())
        await changes.request(a: "studio", b: "workshop", want: .both, current: .none)
        await changes.request(a: "studio", b: "workshop", want: .aControlsB, current: .none)
        let replaced = await changes.currentOutbox()
        XCTAssertEqual(replaced.count, 1)
        XCTAssertEqual(replaced[0].want, .aControlsB)

        // Asking for the current state (.none) cancels the pending change.
        await changes.request(a: "studio", b: "workshop", want: .none, current: .none)
        let cancelled = await changes.currentOutbox()
        XCTAssertTrue(cancelled.isEmpty)
    }

    func testUnlinkPhoneReportAndRevokeSelf() async throws {
        let host = FakeHost()
        let a = FakeMeshDaemon(nodeId: "studio", name: "Studio")
        let b = FakeMeshDaemon(nodeId: "workshop", name: "Workshop")
        await a.setPeer("workshop", peerControlsThis: true, thisControlsPeer: true)
        await b.setPeer("studio", peerControlsThis: true, thisControlsPeer: true)
        await host.register(connectionId: "c-a", deviceId: "d-a", daemon: a)
        await host.register(connectionId: "c-b", deviceId: "d-b", daemon: b)

        let changes = DeviceChanges(host: host, directory: tempDir())
        await changes.afterPairing()
        let reportA = await a.lastPhoneReport
        XCTAssertEqual(reportA?.phoneId, "p_test")
        XCTAssertEqual(reportA?.computers.map(\.nodeId), ["studio", "workshop"])

        // Unlink studio <-> workshop.
        await changes.request(a: "studio", b: "workshop", want: .none, current: .both)
        let aPeers = await a.peers
        let bPeers = await b.peers
        XCTAssertTrue(aPeers.isEmpty)
        XCTAssertTrue(bPeers.isEmpty)

        // Self-revocation removes this phone from workshop.
        try await changes.revokeSelf(connectionId: "c-b")
        let revokedIds = await b.revokedDeviceIds
        XCTAssertEqual(revokedIds, ["d-b"])
        let hostRevoked = await host.revoked
        XCTAssertEqual(hostRevoked, ["c-b"])
    }

    func testGrantingEndRunsBeforeRevokingAndOutOfReachIsNeverDone() async throws {
        let log = OrderLog()
        let host = FakeHost()
        let a = FakeMeshDaemon(nodeId: "studio", name: "Studio", orderLog: log)
        let b = FakeMeshDaemon(nodeId: "workshop", name: "Workshop", orderLog: log)
        // Currently B controls A (a lets b control a; b does NOT let a control b).
        await a.setPeer("workshop", peerControlsThis: true, thisControlsPeer: false)
        await b.setPeer("studio", peerControlsThis: false, thisControlsPeer: true)
        // B refuses the enabling side once by returning outOfReach for both ends with failed: nil.
        await b.setReturnOutOfReachLinksCount(1)
        await host.register(connectionId: "c-a", deviceId: "d-a", daemon: a)
        await host.register(connectionId: "c-b", deviceId: "d-b", daemon: b)

        let changes = DeviceChanges(host: host, directory: tempDir())
        // Flip B->A to A->B: B is granting (wantBLetsA = true), A is revoking (wantALetsB = false).
        await changes.request(a: "studio", b: "workshop", want: .aControlsB, current: .bControlsA)

        // Granting end B ran first; because B returned outOfReach, revoking end A was NOT touched.
        let callsAfterFirst = await log.entries
        XCTAssertEqual(callsAfterFirst, ["workshop:aControlsB"], "granting end must run before revoking end, and must not revoke when grant fails")
        let aPeersFirst = await a.peers
        XCTAssertEqual(aPeersFirst["workshop"]?.peerControlsThis, true, "A must keep B->A when B refused grant")

        // Outbox must NOT clear as done; must record out_of_reach failure with a rotated key.
        let outboxAfterFirst = await changes.currentOutbox()
        XCTAssertEqual(outboxAfterFirst.count, 1)
        XCTAssertEqual(outboxAfterFirst[0].failure?.reason, "out_of_reach")
        let firstKey = await b.linkRequests.first?.idempotencyKey

        // Retry now succeeds with a fresh idempotency key, applying B (grant) before A (revoke).
        await changes.retry(a: "studio", b: "workshop")
        let outboxAfterRetry = await changes.currentOutbox()
        XCTAssertTrue(outboxAfterRetry.isEmpty, "retry should finish and clear outbox")
        let allCalls = await log.entries
        XCTAssertEqual(allCalls, ["workshop:aControlsB", "workshop:aControlsB", "studio:aControlsB"])
        let secondKey = await b.linkRequests.last?.idempotencyKey
        XCTAssertNotEqual(firstKey, secondKey, "new attempt after non-pending answer must use a fresh idempotency key")
        let aPeersFinal = await a.peers
        let bPeersFinal = await b.peers
        XCTAssertEqual(aPeersFinal["workshop"]?.peerControlsThis, false)
        XCTAssertEqual(bPeersFinal["studio"]?.peerControlsThis, true)
    }

    func testNewOneWayLinkBeforeRecordsExchangedStaysPendingWithFreshKey() async throws {
        let host = FakeHost()
        let a = FakeMeshDaemon(nodeId: "studio", name: "Studio")
        let b = FakeMeshDaemon(nodeId: "workshop", name: "Workshop")
        // First PUT /v0/mesh/links on A returns outOfReach (records not exchanged yet after pairing).
        await a.setReturnOutOfReachLinksCount(1)
        await host.register(connectionId: "c-a", deviceId: "d-a", daemon: a)
        await host.register(connectionId: "c-b", deviceId: "d-b", daemon: b)

        let changes = DeviceChanges(host: host, directory: tempDir())
        await changes.request(a: "studio", b: "workshop", want: .aControlsB, current: .none)

        // Must NOT drop outbox as done while A still needs peerControlsThis = false!
        let pending = await changes.currentOutbox()
        XCTAssertEqual(pending.count, 1, "must stay pending when revoking end returns outOfReach right after pairing")
        XCTAssertNil(pending[0].failure)
        XCTAssertEqual(pending[0].waitingFor, ["studio"])
        let firstKey = await a.linkRequests.first?.idempotencyKey

        // Next pass (e.g. after mesh.updated delivers exchanged records) uses a fresh key and completes.
        await changes.connectionChanged()
        let after = await changes.currentOutbox()
        XCTAssertTrue(after.isEmpty)
        let secondKey = await a.linkRequests.last?.idempotencyKey
        XCTAssertNotEqual(firstKey, secondKey, "retry after outOfReach must use a fresh idempotency key")
        let aPeersAfter = await a.peers
        XCTAssertEqual(aPeersAfter["workshop"]?.peerControlsThis, false)
    }

    func testFreshDaemonPendingKeyMigratesToMintedNodeId() async throws {
        let host = FakeHost()
        let studio = FakeMeshDaemon(nodeId: "studio", name: "Studio")
        let fresh = FakeMeshDaemon(nodeId: nil, name: "Fresh Mac", mintNodeIdOnPair: "laptop")
        // Fresh returns outOfReach once after pairing (before records sync) so the outbox entry stays live after minting.
        await fresh.setReturnOutOfReachLinksCount(1)
        await host.register(connectionId: "c-studio", deviceId: "d-studio", daemon: studio)
        await host.register(connectionId: "c-fresh", deviceId: "d-fresh", daemon: fresh)

        let changes = DeviceChanges(host: host, directory: tempDir())
        // Request one-way: Fresh Mac controls Studio Mac (pending:c-fresh -> studio).
        // After pairing (both default to true), Fresh needs peerControlsThis = false.
        await changes.request(a: "pending:c-fresh", b: "studio", want: .aControlsB, current: .none)

        // Outbox entry must have migrated from "pending:c-fresh" to the newly minted "laptop"!
        let pending = await changes.currentOutbox()
        XCTAssertEqual(pending.count, 1)
        guard let migrated = pending.first else { return XCTFail("expected migrated pending entry") }
        XCTAssertEqual(migrated.a, "laptop")
        XCTAssertEqual(migrated.b, "studio")
        XCTAssertEqual(migrated.want, .aControlsB)

        // Next pass completes cleanly.
        await changes.connectionChanged()
        let after = await changes.currentOutbox()
        XCTAssertTrue(after.isEmpty)
        let freshPeers = await fresh.peers
        XCTAssertEqual(freshPeers["studio"]?.peerControlsThis, false)
    }

    func testCancelClearsDaemonHeldPendingWhenNotInLocalOutbox() async throws {
        let host = FakeHost()
        let a = FakeMeshDaemon(nodeId: "studio", name: "Studio")
        let b = FakeMeshDaemon(nodeId: "workshop", name: "Workshop")
        await a.setPeer("workshop", peerControlsThis: true, thisControlsPeer: true)
        await a.setDaemonPending([MeshLinksPending(a: "studio", b: "workshop", want: .aControlsB, waitingFor: ["workshop"])])
        await host.register(connectionId: "c-a", deviceId: "d-a", daemon: a)
        await host.register(connectionId: "c-b", deviceId: "d-b", daemon: b)

        let changes = DeviceChanges(host: host, directory: tempDir())
        // Local outbox is empty; pending lives only on daemon A.
        await changes.cancel(a: "studio", b: "workshop", current: .both)

        let linkCalls = await a.linkRequests
        XCTAssertEqual(linkCalls.count, 1, "cancel must send PUT /v0/mesh/links with current state to clear daemon pending")
        XCTAssertEqual(linkCalls[0].want, .both)
        let remainingDaemonPending = await a.daemonPending
        XCTAssertTrue(remainingDaemonPending.isEmpty)
    }

    @MainActor
    func testPostPairingPromptSuppressedOnRePairUnkeyedDuplicateCantLinkOrAlreadyLinked() async throws {
        let makeTransport: @Sendable (AgentConnectionCredentials) -> any AgentTransport = { cred in
            switch cred.port {
            case 7001:
                // Fresh daemon (nodeId: null, canLink: true)
                return StaticHealthTransport(nodeId: nil, name: "Fresh Mac", meshPairing: true, peers: [])
            case 7002:
                // Keyed daemon Studio (canLink: true, already linked with workshop)
                return StaticHealthTransport(nodeId: "studio", name: "Studio Mac", meshPairing: true, peers: ["workshop"])
            case 7003:
                // Keyed daemon Workshop (canLink: true, already linked with studio)
                return StaticHealthTransport(nodeId: "workshop", name: "Workshop Mac", meshPairing: true, peers: ["studio"])
            case 7004:
                // Older daemon (canLink: false)
                return StaticHealthTransport(nodeId: "old", name: "Old Mac", meshPairing: false, peers: [])
            case 7005:
                // Brand-new unlinked keyed daemon (canLink: true)
                return StaticHealthTransport(nodeId: "laptop", name: "Laptop Mac", meshPairing: true, peers: [])
            case 7006:
                // Same nodeId as studio on a different port (re-pair over different interface)
                return StaticHealthTransport(nodeId: "studio", name: "Studio Mac", meshPairing: true, peers: ["workshop"])
            default:
                return StaticHealthTransport(nodeId: nil, name: "Other", meshPairing: true, peers: [])
            }
        }

        let connections = AgentConnections(
            credentials: InMemoryAgentConnectionCredentialStore(),
            directory: nil,
            makeTransport: makeTransport,
            phoneIdBackend: InMemoryKeychainBackend()
        )

        // 1. Pair fresh computer at :7001.
        let credFresh1 = AgentConnectionCredentials(address: "127.0.0.1", port: 7001, deviceID: "dev-f1", deviceToken: "t1")
        let fresh1 = try await connections.add(credFresh1, name: "Fresh Mac")
        let offerAfterFirst = await connections.computersToOfferLinking(afterAdding: fresh1)
        XCTAssertTrue(offerAfterFirst.isEmpty, "first computer has no others to link with")

        // 2. Re-pair the SAME fresh computer at :7001 with new deviceID/token:
        //    hasMatchingInstallation must be true AND computersToOfferLinking must suppress!
        let credFresh2 = AgentConnectionCredentials(address: "127.0.0.1", port: 7001, deviceID: "dev-f2", deviceToken: "t2")
        XCTAssertTrue(connections.hasMatchingInstallation(for: credFresh2), "re-pair of same endpoint must be detected")
        let fresh2 = try await connections.add(credFresh2, name: "Fresh Mac")
        let offerAfterFreshRepair = await connections.computersToOfferLinking(afterAdding: fresh2)
        XCTAssertTrue(offerAfterFreshRepair.isEmpty, "re-pairing a single fresh computer must never offer to link with itself")

        // Remove fresh duplicates to test keyed scenarios cleanly.
        try await connections.remove(fresh1.id)
        try await connections.remove(fresh2.id)

        // 3. Pair Studio (:7002), then pair Old Mac (:7004, canLink == false) -> suppressed!
        let credStudio = AgentConnectionCredentials(address: "127.0.0.1", port: 7002, deviceID: "dev-s", deviceToken: "ts")
        let studioAdded = try await connections.add(credStudio, name: "Studio Mac")
        XCTAssertEqual(studioAdded.canLink, true)
        XCTAssertEqual(studioAdded.nodeId, "studio")
        let credOld = AgentConnectionCredentials(address: "127.0.0.1", port: 7004, deviceID: "dev-o", deviceToken: "to")
        let oldAdded = try await connections.add(credOld, name: "Old Mac")
        XCTAssertEqual(oldAdded.canLink, false)
        let offerOld = await connections.computersToOfferLinking(afterAdding: oldAdded)
        XCTAssertTrue(offerOld.isEmpty, "canLink == false must suppress the post-pairing question")
        try await connections.remove(oldAdded.id)

        // 4. Pair Workshop (:7003), which is ALREADY linked with Studio -> suppressed!
        let credWorkshop = AgentConnectionCredentials(address: "127.0.0.1", port: 7003, deviceID: "dev-w", deviceToken: "tw")
        let workshopAdded = try await connections.add(credWorkshop, name: "Workshop Mac")
        XCTAssertEqual(workshopAdded.canLink, true)
        XCTAssertEqual(workshopAdded.nodeId, "workshop")
        let offerAlreadyLinked = await connections.computersToOfferLinking(afterAdding: workshopAdded)
        XCTAssertTrue(offerAlreadyLinked.isEmpty, "already linked with every other computer must suppress the question")

        // 5. Re-pair Studio over a different port (:7006, same nodeId) -> suppressed!
        let credStudioAlt = AgentConnectionCredentials(address: "127.0.0.1", port: 7006, deviceID: "dev-s2", deviceToken: "ts2")
        let studioAlt = try await connections.add(credStudioAlt, name: "Studio Mac")
        XCTAssertEqual(studioAlt.nodeId, "studio")
        let offerStudioRepair = await connections.computersToOfferLinking(afterAdding: studioAlt)
        XCTAssertTrue(offerStudioRepair.isEmpty, "same nodeId re-pair must suppress the question")
        try await connections.remove(studioAlt.id)

        // 6. Pair brand-new unlinked Laptop (:7005, canLink == true) -> offers Studio & Workshop!
        let credLaptop = AgentConnectionCredentials(address: "127.0.0.1", port: 7005, deviceID: "dev-l", deviceToken: "tl")
        XCTAssertFalse(connections.hasMatchingInstallation(for: credLaptop))
        let laptopAdded = try await connections.add(credLaptop, name: "Laptop Mac")
        XCTAssertEqual(laptopAdded.canLink, true)
        let offerLaptop = await connections.computersToOfferLinking(afterAdding: laptopAdded)
        XCTAssertEqual(Set(offerLaptop.compactMap { $0.nodeId }), ["studio", "workshop"])
    }
}

private struct StaticHealthTransport: AgentTransport {
    let nodeId: String?
    let name: String
    let meshPairing: Bool
    let peers: [String]

    func request(method: String, path: String, credential: String, body: Data?, headers: [String: String]) async throws -> HTTP1Response {
        func ok(_ json: String) -> HTTP1Response { HTTP1Response(status: 200, body: Data(json.utf8)) }
        switch (method, path) {
        case ("GET", "/v0/health"):
            return ok(#"{"ready":true,"version":{"protocol":27},"capabilities":{"mesh":true,"meshPairing":\#(meshPairing)}}"#)
        case ("GET", "/v0/config"):
            return ok(#"{"config":{"node":{"name":"\#(name)"}}}"#)
        case ("GET", "/v0/mesh/nodes"):
            let selfIdJson = nodeId.map { #""\#($0)""# } ?? "null"
            let peerLinks = peers.map { #"{"nodeId":"\#($0)","name":"\#($0)","platform":"darwin","peerControlsThis":true}"# }.joined(separator: ",")
            var nodes = [
                #"{"nodeId":\#(selfIdJson),"self":true,"online":true,"since":1000,"recordedAt":1000,"wakeable":false,"record":{"name":"\#(name)","platform":"darwin","arch":"arm64","hostname":"test.local","version":"2026.12.0","cpu":{"model":"M4","cores":10},"memoryBytes":1024,"gpus":[],"services":{},"interfaces":[],"tailscale":[],"links":{"peers":[\#(peerLinks)],"phones":[],"pending":[]}}}"#
            ]
            for p in peers {
                nodes.append(#"{"nodeId":"\#(p)","self":false,"online":true,"since":1000,"recordedAt":1000,"wakeable":false,"source":"pairing","removable":true,"peerControlsThis":true,"record":null}"#)
            }
            return ok(#"{"version":"v1","nodes":[\#(nodes.joined(separator: ","))]}"#)
        default:
            return HTTP1Response(status: 404, body: Data(#"{"error":"not_found"}"#.utf8))
        }
    }

    func stream(path: String, credential: String, headers: [String: String]) async throws -> HTTP1Stream { throw URLError(.cannotConnectToHost) }
    func reset() async {}
    func close() async {}
}
