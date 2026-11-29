import Foundation
import HappyWire
import XCTest
@testable import HappyCore

/// A computer's health, registry and wake routes, answered from what a
/// test sets; the event stream is the store's, fed by the test.
private actor DevicesComputer: AgentTransport {
    private(set) var requests: [String] = []
    private(set) var bodies: [String] = []
    private var health = #"{"ready":true,"capabilities":{"mesh":true}}"#
    private var registry: HTTP1Response?
    private var wake: HTTP1Response?
    private var heldWake: CheckedContinuation<Void, Never>?
    private var holdsWake = false

    func serve(mesh: Bool) { health = mesh ? #"{"ready":true,"capabilities":{"mesh":true}}"# : #"{"ready":true,"capabilities":{"search":true}}"# }
    /// What `GET /v0/mesh/nodes` answers; nil is no answer at all.
    func list(_ json: String?, status: Int = 200) { registry = json.map { HTTP1Response(status: status, body: Data($0.utf8)) } }
    /// What the wake route answers; nil is no answer at all.
    func answerWake(_ json: String?, status: Int = 200) { wake = json.map { HTTP1Response(status: status, body: Data($0.utf8)) } }
    func holdWake() { holdsWake = true }
    func releaseWake() { heldWake?.resume(); heldWake = nil }
    var wakeIsHeld: Bool { heldWake != nil }

    func request(method: String, path: String, credential: String, body: Data?, headers: [String: String]) async throws -> HTTP1Response {
        requests.append("\(method) \(path)")
        bodies.append(body.map { String(decoding: $0, as: UTF8.self) } ?? "")
        if path == "/v0/health" { return HTTP1Response(status: 200, body: Data(health.utf8)) }
        if path == "/v0/mesh/nodes" {
            guard let registry else { throw URLError(.notConnectedToInternet) }
            return registry
        }
        if path.hasPrefix("/v0/mesh/nodes/"), path.hasSuffix("/wake") {
            if holdsWake {
                holdsWake = false
                await withCheckedContinuation { heldWake = $0 }
            }
            guard let wake else { throw URLError(.timedOut) }
            return wake
        }
        return HTTP1Response(status: 404)
    }
    func stream(path: String, credential: String, headers: [String: String]) async throws -> HTTP1Stream { throw URLError(.notConnectedToInternet) }
    func reset() async {}
    func close() async {}
}

/// What the page was handed, in order.
private final class Handed: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Devices] = []
    func add(_ value: Devices) { lock.withLock { values.append(value) } }
    var all: [Devices] { lock.withLock { values } }
    var last: Devices? { all.last }
}

/// `DevicesMonitor`: the registry read when a page follows it, replaced by
/// each `mesh.updated` the newer version of which wins, and one wake at a
/// time for a linked computer that is offline.
final class DevicesMonitorTests: XCTestCase {
    /// The registry with `pc` online or not, under `version`'s last digits.
    private static func registry(_ version: Int, pcOnline: Bool = false, pcSince: String = "1755390000000") -> String {
        MeshTests.registry
            .replacingOccurrences(of: "3a0b2c4d5e6f", with: String(format: "%012d", version))
            .replacingOccurrences(of: #""nodeId": "pc", "self": false, "online": false, "since": 1755390000000"#,
                                  with: #""nodeId": "pc", "self": false, "online": \#(pcOnline), "since": \#(pcSince)"#)
    }

    private static func event(_ registry: String) throws -> JSONValue {
        .object(["cursor": .string("c"), "type": .string("mesh.updated"), "occurredAt": .number(1), "payload": try JSONValue.decode(Data(registry.utf8))])
    }

    private struct Rig {
        let computer: DevicesComputer
        let store: Store
        let monitor: DevicesMonitor
        let handed: Handed
        let following: Task<Void, Never>
    }

    /// A monitor over `computer`, followed as a page follows it.
    private func rig(_ computer: DevicesComputer) async -> Rig {
        let client = AgentClient(transport: computer, token: "device-token")
        let store = Store(client: client)
        let monitor = DevicesMonitor(client: client, store: store)
        let handed = Handed()
        let stream = await monitor.follow()
        let following = Task { for await next in stream { handed.add(next) } }
        addTeardownBlock { following.cancel() }
        return Rig(computer: computer, store: store, monitor: monitor, handed: handed, following: following)
    }

    private func until(_ what: String, _ condition: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("never: \(what)", file: file, line: line)
    }

    private func nodes(_ devices: Devices?) -> [MeshNode]? {
        if case .ready(let nodes)? = devices?.state { return nodes }
        return nil
    }

    private func pcOnline(_ devices: Devices?) -> Bool? {
        nodes(devices)?.first { $0.nodeId == "pc" }?.online
    }

    func testTheRegistryIsReadWhenAPageFollows() async throws {
        let computer = DevicesComputer()
        await computer.list(Self.registry(1))
        let rig = await rig(computer)
        XCTAssertEqual(rig.handed.all.first?.state ?? .loading, .loading, "nothing is known before the read")
        try await until("the registry") { self.nodes(rig.handed.last) != nil }
        XCTAssertEqual(nodes(rig.handed.last)?.map(\.nodeId), ["mac", "pc"])
        XCTAssertEqual(nodes(rig.handed.last)?.map(\.isSelf), [true, false])
        let requests = await computer.requests
        XCTAssertEqual(requests, ["GET /v0/health", "GET /v0/mesh/nodes"], "health first, then the registry; nothing is polled")
    }

    /// Without `capabilities.mesh` the routes are never asked.
    func testAComputerThatKeepsNoRegistryIsNotAsked() async throws {
        let computer = DevicesComputer()
        await computer.serve(mesh: false)
        await computer.list(Self.registry(1))
        let rig = await rig(computer)
        try await until("unavailable") { rig.handed.last?.state == .unavailable }
        let requests = await computer.requests
        XCTAssertEqual(requests, ["GET /v0/health"])
    }

    /// One that says it keeps a registry and lacks the route is the older
    /// computer it is.
    func testACapabilityWithoutTheRouteIsUnavailable() async throws {
        let computer = DevicesComputer()
        await computer.list(#"{"error":"Not found.","code":"not_found"}"#, status: 404)
        let rig = await rig(computer)
        try await until("unavailable") { rig.handed.last?.state == .unavailable }
    }

    func testAFailedFirstReadSaysSoAndIsReadAgainWhenAsked() async throws {
        let computer = DevicesComputer()
        let rig = await rig(computer)
        try await until("failed") { rig.handed.last?.state == .failed }
        await computer.list(Self.registry(1))
        await rig.monitor.refresh()
        try await until("the registry") { self.nodes(rig.handed.last) != nil }
        // A read that fails later keeps what is known.
        await computer.list(nil)
        await rig.monitor.refresh()
        XCTAssertNotNil(nodes(rig.handed.last))
        // An answer that isn't the documented shape isn't read as a registry.
        let other = DevicesComputer()
        await other.list(#"{"version":"01991f3a-6d2f-7000-8000-000000000001","nodes":[{"nodeId":"pc"}]}"#)
        let second = await self.rig(other)
        try await until("failed") { second.handed.last?.state == .failed }
    }

    /// Every event is the whole registry: the greater version replaces
    /// the one held, an equal or older one is a late arrival.
    func testAnEventReplacesTheRegistryOnlyWhenItIsNewer() async throws {
        let computer = DevicesComputer()
        await computer.list(Self.registry(5))
        let rig = await rig(computer)
        try await until("the registry") { self.pcOnline(rig.handed.last) == false }
        await rig.store.externalEvent(try Self.event(Self.registry(7, pcOnline: true, pcSince: "1755400900000")))
        try await until("pc online") { self.pcOnline(rig.handed.last) == true }
        XCTAssertEqual(nodes(rig.handed.last)?.last?.since, 1_755_400_900_000)
        let handed = rig.handed.all.count
        await rig.store.externalEvent(try Self.event(Self.registry(6)))
        await rig.store.externalEvent(try Self.event(Self.registry(7)))
        // An event of another type, and one that isn't a registry, change nothing.
        await rig.store.externalEvent(.object(["type": .string("mesh.updated"), "payload": .object(["nodes": .array([])])]))
        await rig.store.externalEvent(try Self.event(Self.registry(8, pcOnline: true, pcSince: "1755400900000")))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(pcOnline(rig.handed.last), true, "an older registry must not put the computer back offline")
        XCTAssertEqual(rig.handed.all.count, handed, "a registry that says nothing new is not handed over")
        let requests = await computer.requests
        XCTAssertEqual(requests.filter { $0 == "GET /v0/mesh/nodes" }.count, 1, "events carry the registry: nothing is read again")
    }

    /// The stream opened again past a gap: the registry is read whole,
    /// and its versions may begin again.
    func testAResyncReadsTheRegistryAgain() async throws {
        let computer = DevicesComputer()
        await computer.list(Self.registry(9, pcOnline: true))
        let rig = await rig(computer)
        try await until("the registry") { self.pcOnline(rig.handed.last) == true }
        // A computer that started over lists an older-looking version.
        await computer.list(Self.registry(2))
        await rig.store.externalOpened(missedBefore: "cursor-1")
        try await until("read again") { self.pcOnline(rig.handed.last) == false }
        let requests = await computer.requests
        XCTAssertEqual(requests.filter { $0 == "GET /v0/mesh/nodes" }.count, 2)
    }

    func testAWakeIsOnItsWayThenSaysWhoSentIt() async throws {
        let computer = DevicesComputer()
        await computer.list(Self.registry(1))
        await computer.answerWake(MeshTests.woken)
        await computer.holdWake()
        let rig = await rig(computer)
        try await until("the registry") { self.nodes(rig.handed.last) != nil }
        await rig.monitor.wake("pc")
        try await until("pending") { rig.handed.last?.wakes == ["pc": .pending] }
        try await until("asked") { await computer.wakeIsHeld }
        // A second tap while one is on its way asks nothing more.
        await rig.monitor.wake("pc")
        await computer.releaseWake()
        try await until("sent") { rig.handed.last?.wakes == ["pc": .sent(from: [DeviceWake.Sender(nodeId: "nas", isSelf: false)])] }
        XCTAssertEqual(pcOnline(rig.handed.last), false, "a wake signal sent does not turn the computer online")
        let requests = await computer.requests, bodies = await computer.bodies
        XCTAssertEqual(requests.filter { $0.hasSuffix("/wake") }, ["POST /v0/mesh/nodes/pc/wake"])
        XCTAssertEqual(bodies.last, "{}", "the request has no fields")
    }

    /// The computer turns online only when the registry says its link is
    /// back, and its wake has nothing more to say then.
    func testAWakeIsForgottenWhenTheComputerComesOnline() async throws {
        let computer = DevicesComputer()
        await computer.list(Self.registry(1))
        await computer.answerWake(MeshTests.woken)
        let rig = await rig(computer)
        try await until("the registry") { self.nodes(rig.handed.last) != nil }
        await rig.monitor.wake("pc")
        try await until("sent") { rig.handed.last?.wakes["pc"] != nil && rig.handed.last?.wakes["pc"] != .pending }
        await rig.store.externalEvent(try Self.event(Self.registry(2, pcOnline: true)))
        try await until("online") { self.pcOnline(rig.handed.last) == true }
        XCTAssertEqual(rig.handed.last?.wakes, [:])
    }

    func testAWakeThatWasNotSentSaysWhy() async throws {
        let computer = DevicesComputer()
        await computer.list(Self.registry(1))
        await computer.answerWake(#"{"nodeId":"pc","sent":false,"outcome":"no_node_on_subnet","message":"No node shares its subnet.","attempts":[{"nodeId":"mac","self":true,"outcome":"no_interface_on_subnet","packets":[]}]}"#)
        let rig = await rig(computer)
        try await until("the registry") { self.nodes(rig.handed.last) != nil }
        await rig.monitor.wake("pc")
        try await until("unsent") { rig.handed.last?.wakes == ["pc": .unsent(.noComputerOnNetwork)] }
        // Refused by the computer, then no answer at all.
        await computer.answerWake(#"{"error":"Only the owner may wake a node.","code":"forbidden"}"#, status: 403)
        await rig.monitor.wake("pc")
        try await until("refused") { rig.handed.last?.wakes == ["pc": .failed(.refused)] }
        await computer.answerWake(nil)
        await rig.monitor.wake("pc")
        try await until("unreachable") { rig.handed.last?.wakes == ["pc": .failed(.unreachable)] }
    }

    /// Only a linked computer listed as offline has anything to wake.
    func testOnlyALinkedComputerThatIsOfflineIsWoken() async throws {
        let computer = DevicesComputer()
        await computer.list(Self.registry(1, pcOnline: true))
        await computer.answerWake(MeshTests.woken)
        let rig = await rig(computer)
        try await until("the registry") { self.nodes(rig.handed.last) != nil }
        await rig.monitor.wake("mac")
        await rig.monitor.wake("pc")
        await rig.monitor.wake("nas")
        try await Task.sleep(for: .milliseconds(100))
        let requests = await computer.requests
        XCTAssertEqual(requests.filter { $0.hasSuffix("/wake") }, [])
        XCTAssertEqual(rig.handed.last?.wakes, [:])
    }

    /// The page left: its events are no longer followed.
    func testLettingTheStreamGoStopsFollowing() async throws {
        let computer = DevicesComputer()
        await computer.list(Self.registry(1))
        let rig = await rig(computer)
        try await until("the registry") { self.nodes(rig.handed.last) != nil }
        let followed = await rig.store.eventListenerCount(matching: DevicesMonitor.events)
        XCTAssertEqual(followed, 1)
        rig.following.cancel()
        try await until("unfollowed") { await rig.store.eventListenerCount(matching: DevicesMonitor.events) == 0 }
        // A page that comes back follows again and is handed what is known at once.
        let again = Handed()
        let stream = await rig.monitor.follow()
        let following = Task { for await next in stream { again.add(next) } }
        addTeardownBlock { following.cancel() }
        try await until("known at once") { self.nodes(again.all.first) != nil }
        try await until("followed again") { await rig.store.eventListenerCount(matching: DevicesMonitor.events) == 1 }
    }
}
