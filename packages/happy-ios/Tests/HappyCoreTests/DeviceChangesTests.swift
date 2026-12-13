import Foundation
import HappyWire
import XCTest
@testable import HappyCore

/// In-memory fake computer daemon supporting all device-linking routes.
private actor FakeMeshDaemon: AgentTransport {
    let nodeId: String
    let name: String
    let platform: String
    var online: Bool = true
    var meshPairing: Bool = true
    var peers: [String: (peerControlsThis: Bool, thisControlsPeer: Bool, removable: Bool)] = [:]
    var failAcceptWith: (Int, String)?
    var failNextAcceptOnce: (Int, String)?
    var lastPhoneReport: MeshPhoneReportRequest?
    var phoneReportCount = 0
    var cancelledInvitations: [String] = []
    var revokedDeviceIds: [String] = []
    var routes: [String] = []

    private var invCounter = 0

    init(nodeId: String, name: String, platform: String = "darwin") {
        self.nodeId = nodeId
        self.name = name
        self.platform = platform
    }

    func setOnline(_ value: Bool) { online = value }
    func setPeer(_ other: String, peerControlsThis: Bool, thisControlsPeer: Bool, removable: Bool = true) {
        peers[other] = (peerControlsThis, thisControlsPeer, removable)
    }
    func setFailAccept(_ failure: (Int, String)?) { failAcceptWith = failure }
    func setFailNextAcceptOnce(_ failure: (Int, String)?) { failNextAcceptOnce = failure }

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
            invCounter += 1
            let invId = "inv-\(nodeId)-\(invCounter)"
            return ok(#"{"invitation":{"invitationId":"\#(invId)","nodeId":"\#(nodeId)","name":"\#(name)","createdAt":1000,"expiresAt":601000,"addresses":["127.0.0.1:4100"],"loopbackOnly":true},"code":"secret-\#(nodeId)-\#(invCounter)"}"#)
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
            // Extract target nodeId from our synthetic code "secret-<nodeId>-<n>".
            let req = try JSONDecoder().decode(AcceptBody.self, from: body ?? Data())
            let parts = req.code.split(separator: "-")
            let target = parts.count >= 2 ? String(parts[1]) : "unknown"
            peers[target] = (true, true, true)
            return ok(#"{"nodeId":"\#(target)","name":"\#(target)","address":"127.0.0.1:4100","online":true}"#)
        case ("PUT", "/v0/mesh/links"):
            let req = try JSONDecoder().decode(MeshLinksUpdateRequest.self, from: body ?? Data())
            let other = req.a == nodeId ? req.b : req.a
            let isA = (req.a == nodeId)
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
            let aStatus = (req.a == nodeId) ? "done" : "outOfReach"
            let bStatus = (req.b == nodeId) ? "done" : "outOfReach"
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
            return ok(#"{"deviceId":"dev-\#(nodeId)","phoneId":"p_test","name":"Test iPhone","platform":"ios","computers":[]}"#)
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
        var nodes = [
            #"{"nodeId":"\#(nodeId)","self":true,"online":true,"since":1000,"recordedAt":1000,"wakeable":false,"record":{"name":"\#(name)","platform":"\#(platform)","arch":"arm64","hostname":"\#(nodeId).local","version":"2026.12.0","cpu":{"model":"M4","cores":10},"memoryBytes":1024,"gpus":[],"services":{},"interfaces":[],"tailscale":[],"links":{"peers":[\#(peerLinks)],"phones":[],"pending":[]}}}"#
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

private actor FakeHost: DeviceChangesHost {
    var phone = ThisPhoneInfo(phoneId: "p_test", name: "Test iPhone", platform: "ios")
    var paired: [PairedComputerInfo] = []
    var daemons: [String: FakeMeshDaemon] = [:]
    var revoked: [String] = []

    func register(connectionId: String, deviceId: String, daemon: FakeMeshDaemon, status: ConnectionStatus = .connected) {
        daemons[connectionId] = daemon
        paired.append(PairedComputerInfo(
            connectionId: connectionId,
            deviceId: deviceId,
            nodeId: daemon.nodeId,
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
}
