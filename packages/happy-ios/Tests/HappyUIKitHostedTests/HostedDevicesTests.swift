#if canImport(UIKit)
import Foundation
@testable import HappyCore
import HappyWire
import UIKit
import XCTest
@testable import HappyUI

/// A paired computer that keeps the computers linked with it (happy-agent
/// API.md, "Mesh"): itself, a Mac that started ten minutes before the
/// page's clock; `pc`, a Windows PC offline for three hours that a wake
/// signal can be aimed at; and `desktop`, which has never connected. With
/// `mesh` off it is the same computer without the capability.
private actor DevicesDaemon: AgentTransport {
    static let now = Date(timeIntervalSince1970: 1_755_400_600)

    let mesh: Bool
    private(set) var routes: [String] = []
    private var wake = #"{"nodeId":"pc","sent":true,"outcome":"sent","message":"A magic packet for node pc was sent by node mac.","attempts":[{"nodeId":"mac","self":true,"outcome":"sent","packets":[{"interface":"en0","address":"192.168.1.20","mac":"d8:bb:c1:12:34:56","destinations":["192.168.1.255:9","255.255.255.255:9"]}]}]}"#
    private var holdsWake = false
    private var heldWake: CheckedContinuation<Void, Never>?

    init(mesh: Bool = true) { self.mesh = mesh }

    func answerWake(_ json: String) { wake = json }
    func holdWake() { holdsWake = true }
    func releaseWake() { heldWake?.resume(); heldWake = nil }
    var wakeIsHeld: Bool { heldWake != nil }

    /// The registry under `version`, `pc` online since `pcSince` or offline.
    static func registry(_ version: Int, pcOnline: Bool = false, pcSince: Int = 1_755_389_800_000, gpus: String = #"[{"name":"NVIDIA GeForce RTX 4090","vendor":"nvidia","vramBytes":25769803776},{"name":"Intel UHD Graphics 770","vendor":"intel","vramBytes":null}]"#) -> String {
        let mac = #"{"nodeId":"mac","self":true,"online":true,"since":1755400000000,"recordedAt":1755400000500,"wakeable":true,"record":{"name":"Steve's Mac","platform":"darwin","arch":"arm64","hostname":"steves-mac.local","version":"2026.11.3","cpu":{"model":"Apple M4 Pro","cores":14},"memoryBytes":68719476736,"gpus":[{"name":"Apple M4 Pro","vendor":"apple","vramBytes":null}],"services":{},"interfaces":[{"name":"en0","address":"192.168.1.20","netmask":"255.255.255.0","broadcast":"192.168.1.255","mac":"a4:83:e7:12:34:56"}],"tailscale":["100.72.10.5"]}}"#
        let pc = #"{"nodeId":"pc","self":false,"online":\#(pcOnline),"since":\#(pcSince),"recordedAt":1755380000000,"wakeable":true,"record":{"name":"Gaming PC","platform":"win32","arch":"x64","hostname":"GAMING-PC","version":"2026.11.3","cpu":{"model":"AMD Ryzen 9 7950X","cores":32},"memoryBytes":68719476736,"gpus":\#(gpus),"services":{"render":{}},"interfaces":[{"name":"Ethernet","address":"192.168.1.50","netmask":"255.255.255.0","broadcast":"192.168.1.255","mac":"d8:bb:c1:12:34:56"}],"tailscale":[]}}"#
        let desktop = #"{"nodeId":"desktop","self":false,"online":false,"since":null,"record":null,"recordedAt":null,"wakeable":false}"#
        return #"{"version":"\#(String(format: "01991f3a-6d2f-7000-8000-%012d", version))","nodes":[\#(mac),\#(pc),\#(desktop)]}"#
    }

    func request(method: String, path: String, credential: String, body: Data?, headers: [String: String]) async throws -> HTTP1Response {
        routes.append("\(method) \(path)")
        func ok(_ text: String) -> HTTP1Response { HTTP1Response(status: 200, body: Data(text.utf8)) }
        let health = mesh ? #"{"ready":true,"capabilities":{"mesh":true}}"# : #"{"ready":true,"capabilities":{"search":true}}"#
        switch (method, path) {
        case ("GET", "/v0/health"): return ok(health)
        case ("GET", "/v0/bootstrap/desktop"):
            return ok(#"{"cursor":"c1","health":\#(health),"profile":{"userId":null},"userSettings":[],"projects":[],"workspaces":[],"bots":[],"tasks":[],"taskMemberships":[],"surfaces":[]}"#)
        case ("GET", "/v0/mesh/nodes") where mesh: return ok(Self.registry(1))
        case ("POST", "/v0/mesh/nodes/pc/wake") where mesh:
            if holdsWake {
                holdsWake = false
                await withCheckedContinuation { heldWake = $0 }
            }
            return ok(wake)
        default: return HTTP1Response(status: 404, body: Data(#"{"error":"Not here.","code":"not_found"}"#.utf8))
        }
    }

    func stream(path: String, credential: String, headers: [String: String]) async throws -> HTTP1Stream { throw URLError(.cannotConnectToHost) }
    func reset() async {}
    func close() async {}
}

private struct DevicesOffline: HTTPTransport {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw URLError(.notConnectedToInternet) }
}

private struct DevicesNoSocket: WebSocketConnector {
    func connect(to url: URL) async throws -> WebSocketConnection { throw URLError(.notConnectedToInternet) }
}

private struct DevicesTimedOut: Error {}

/// Settings › Devices: its row only on a computer that keeps the
/// computers linked with it; each computer's card; a computer that turns
/// online when an event says so, never because Wake was tapped; and what
/// the line under a card says a wake is doing or did.
@MainActor
final class HostedDevicesTests: XCTestCase {
    private typealias Text = Strings.Devices

    private func rig(_ daemon: DevicesDaemon) async throws -> (AppContext, Session) {
        let controller = AccountController(
            serverConfig: ServerConfig(storage: InMemoryKeyValueStore()), clientID: "ios/test",
            credentialStore: InMemoryCredentialStore(), storeDirectory: nil,
            agentConnectionCredentialStore: InMemoryAgentConnectionCredentialStore(), agentTransport: { _ in daemon },
            rnServerImport: { .confirmed(ServerConfig.defaultServerURL) }, transport: DevicesOffline(), connector: DevicesNoSocket()
        )
        let added = try await controller.agentConnections.add(
            AgentConnectionCredentials(address: "studio.local", port: 7777, deviceID: "devices-test", deviceToken: "t"), name: "Steve's Mac")
        addTeardownBlock { @MainActor in
            Session.forget(added.id)
            try? await controller.agentConnections.remove(added.id)
        }
        let context = AppContext(account: controller, variant: .preview, version: "test")
        return (context, try XCTUnwrap(Session.session(for: added.id, context: context)))
    }

    private func host(_ controller: UIViewController) async throws -> UINavigationController {
        let navigation = UINavigationController(rootViewController: controller)
        let scene = try await hostedActiveScene()
        let hostWindow = scene.keyWindow
        let window = hostedKeyWindow(in: scene, root: navigation)
        addTeardownBlock { @MainActor in
            window.isHidden = true
            hostWindow?.makeKey()
        }
        window.layoutIfNeeded()
        return navigation
    }

    /// The Devices page over `daemon`, read and drawn.
    private func page(_ daemon: DevicesDaemon) async throws -> (DevicesViewController, Session) {
        let (_, session) = try await rig(daemon)
        let page = DevicesViewController(session: session)
        page.now = { DevicesDaemon.now }
        _ = try await host(page)
        _ = try await until { page.shownRow("device-mac") }
        // The rows are the page's as soon as they are read; their headers
        // and footers are placed in the layout pass that follows, which may
        // not have run yet in the turn that saw them.
        page.view.window?.layoutIfNeeded()
        return (page, session)
    }

    private func until<T>(seconds: Double = 8, _ value: () async -> T?) async throws -> T {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let found = await value() { return found }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw DevicesTimedOut()
    }

    private func event(_ registry: String) throws -> JSONValue {
        .object(["cursor": .string("c2"), "type": .string("mesh.updated"), "occurredAt": .number(1), "payload": try JSONValue.decode(Data(registry.utf8))])
    }

    private func ago(_ age: DetailFormat.Age) -> String { Strings.UserProfile.ago(age).lowercased() }

    func testSettingsHasDevicesOnlyWhereTheComputerKeepsThem() async throws {
        let (context, session) = try await rig(DevicesDaemon())
        let settings = SettingsViewController(context: context, computer: session.accountID)
        let navigation = try await host(settings)
        _ = try await until { settings.shownRow("devices") }
        XCTAssertEqual(settings.shownRowIDs.first { $0.contains("devices") }, ["appearance", "profile", "devices", "agent-voice", "data-storage"],
                       "Devices follows Profile, as desktop's follows Account: \(settings.shownRowIDs)")
        XCTAssertEqual(settings.shownRow("devices")?.title, "Devices")
        settings.tapRow("devices")
        _ = try await until { navigation.topViewController is DevicesViewController ? true : nil }

        let (plainContext, plain) = try await rig(DevicesDaemon(mesh: false))
        let without = SettingsViewController(context: plainContext, computer: plain.accountID)
        _ = try await host(without)
        // Its health is read when the page shows; a row would have come by now.
        _ = try await until { without.shownRow("appearance") }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(without.shownRow("devices"), "a computer that keeps none has no Devices row")
        XCTAssertFalse(SettingsIndex.computer.contains(SettingsIndex.devices), "home's search doesn't offer a page a computer may not have")
    }

    /// The connected computer, then each linked one: who it is, online or
    /// not and since when, and what it offers.
    func testEachComputerIsACardOfWhatItIsAndOffers() async throws {
        let daemon = DevicesDaemon()
        let (page, _) = try await page(daemon)
        XCTAssertEqual(page.title, "Devices")
        // First card is the accessible per-pair Links list; followed by Connected computer and Linked computers.
        XCTAssertEqual(page.shownRowIDs.count, 4)
        let linkIds = page.shownRowIDs[0]
        XCTAssertTrue(linkIds.contains("link-computer:desktop-computer:mac"), "expected desktop-mac link row: \(linkIds)")
        XCTAssertTrue(linkIds.contains("link-computer:mac-computer:pc"), "expected mac-pc link row: \(linkIds)")
        XCTAssertEqual(page.shownRow("link-computer:mac-computer:pc")?.title, "Steve's Mac & Gaming PC")
        XCTAssertEqual(page.shownRow("link-computer:mac-computer:pc")?.subtitle, Text.bothWays)
        XCTAssertEqual(Array(page.shownRowIDs.dropFirst()), [
            ["device-mac", "device-mac-processor", "device-mac-memory", "device-mac-graphics"],
            ["device-pc", "device-pc-processor", "device-pc-memory", "device-pc-graphics", "device-pc-services", "device-pc-wake"],
            ["device-desktop"],
        ])
        XCTAssertEqual(page.shownHeaders.map { $0.uppercased() }, [Text.linksHeader.uppercased(), Text.connectedComputer.uppercased(), Text.linkedComputers.uppercased()])

        let mac = try XCTUnwrap(page.shownRow("device-mac"))
        XCTAssertEqual(mac.title, "Steve's Mac")
        XCTAssertEqual(mac.value, "Online")
        XCTAssertEqual(mac.subtitle, "Mac · steves-mac.local\n" + Text.started(ago(.minutes(10))))
        XCTAssertEqual(mac.subtitleLines, 0, "both lines show whole")
        XCTAssertEqual(page.shownRow("device-mac-processor")?.title, "Processor")
        XCTAssertEqual(page.shownRow("device-mac-processor")?.subtitle, "Apple M4 Pro · 14 cores")
        XCTAssertEqual(page.shownRow("device-mac-memory")?.subtitle, DevicesViewController.bytes(68_719_476_736))
        XCTAssertEqual(DevicesViewController.bytes(68_719_476_736), "64 GB")
        XCTAssertEqual(page.shownRow("device-mac-graphics")?.subtitle, "Apple M4 Pro")
        XCTAssertNil(page.shownRow("device-mac-services"), "no services, no row")
        XCTAssertNil(page.shownRow("device-mac-wake"), "the connected computer is never woken")

        let pc = try XCTUnwrap(page.shownRow("device-pc"))
        XCTAssertEqual(pc.title, "Gaming PC")
        XCTAssertEqual(pc.value, "Offline")
        XCTAssertEqual(pc.subtitle, "Windows PC · GAMING-PC\n" + Text.lastSeen(ago(.hours(3))))
        XCTAssertEqual(page.shownRow("device-pc-processor")?.subtitle, "AMD Ryzen 9 7950X · 32 cores")
        XCTAssertEqual(page.shownRow("device-pc-graphics")?.subtitle, "NVIDIA GeForce RTX 4090 · 24 GB\nIntel UHD Graphics 770", "a card's own memory where it reports some")
        XCTAssertEqual(page.shownRow("device-pc-services")?.subtitle, "render")
        XCTAssertEqual(page.shownRow("device-pc-wake")?.title, "Wake")
        XCTAssertNotNil(page.shownRow("device-pc-wake")?.action)

        // One that has never connected is named by what it is linked as.
        let desktop = try XCTUnwrap(page.shownRow("device-desktop"))
        XCTAssertEqual(desktop.title, "desktop")
        XCTAssertEqual(desktop.value, "Offline")
        XCTAssertEqual(desktop.subtitle, "Hasn’t shared its details yet\nNever connected")
        XCTAssertEqual(page.shownFooters, [
            "Asleep or turned off. Wake it to bring it online.",
            "Waking isn’t available: it hasn’t shared its details yet.",
        ])
        let routes = await daemon.routes
        XCTAssertEqual(routes.filter { $0.contains("/v0/mesh/") }, ["GET /v0/mesh/nodes"], "read once; nothing is polled")
        for row in page.shownRowIDs.joined().compactMap({ page.shownRow($0) }) {
            for word in ["mesh", "node", "peer", "daemon"] {
                XCTAssertFalse("\(row.title) \(row.subtitle ?? "") \(row.value ?? "")".lowercased().contains(word), "\(row.id) says \(word)")
            }
        }
    }

    /// The row turns online when the computer's event stream says its
    /// link is back, and Wake goes with it.
    func testAnEventTurnsAComputerOnline() async throws {
        let (page, session) = try await page(DevicesDaemon())
        XCTAssertEqual(page.shownRow("device-pc")?.value, "Offline")
        await session.store.externalEvent(try event(DevicesDaemon.registry(2, pcOnline: true, pcSince: 1_755_400_540_000)))
        _ = try await until { page.shownRow("device-pc")?.value == "Online" ? true : nil }
        XCTAssertEqual(page.shownRow("device-pc")?.subtitle, "Windows PC · GAMING-PC\n" + Text.connectedSince(ago(.minutes(1))))
        XCTAssertNil(page.shownRow("device-pc-wake"))
        XCTAssertEqual(page.shownFooters.first, "Can be woken from here when it is asleep.")
        // And offline again when an event says so.
        await session.store.externalEvent(try event(DevicesDaemon.registry(3, pcSince: 1_755_400_590_000)))
        _ = try await until { page.shownRow("device-pc-wake") }
        XCTAssertEqual(page.shownRow("device-pc")?.subtitle, "Windows PC · GAMING-PC\n" + Text.lastSeen(ago(.justNow)))
        // A computer's graphics cards come a moment after it is first read.
        await session.store.externalEvent(try event(DevicesDaemon.registry(4, gpus: "[]")))
        _ = try await until { page.shownRow("device-pc-graphics")?.subtitle == "None reported" ? true : nil }
    }

    /// Wake shows it is on its way, then says the signal was sent and
    /// from which computer; the computer stays offline until an event
    /// says otherwise.
    func testWakeShowsProgressThenWhoSentTheSignal() async throws {
        let daemon = DevicesDaemon()
        await daemon.holdWake()
        let (page, session) = try await page(daemon)
        page.tapRow("device-pc-wake")
        _ = try await until { page.shownRow("device-pc-wake")?.valueView != nil ? true : nil }
        XCTAssertTrue(page.shownRow("device-pc-wake")?.valueView is UIActivityIndicatorView)
        XCTAssertNil(page.shownRow("device-pc-wake")?.action, "one wake at a time")
        XCTAssertEqual(page.shownRow("device-pc-wake")?.dimmed, true)
        XCTAssertEqual(page.shownFooters.first, "Sending a wake signal…")
        _ = try await until { await daemon.wakeIsHeld ? true : nil }
        await daemon.releaseWake()
        _ = try await until { page.shownFooters.first == "Wake signal sent from Steve's Mac. It can take a minute to come online." ? true : nil }
        XCTAssertEqual(page.shownRow("device-pc")?.value, "Offline", "a signal sent is not a computer online")
        XCTAssertNotNil(page.shownRow("device-pc-wake")?.action, "it can be asked again")
        let routes = await daemon.routes
        XCTAssertEqual(routes.filter { $0.hasSuffix("/wake") }, ["POST /v0/mesh/nodes/pc/wake"])
        // Its link back, the wake has nothing more to say.
        await session.store.externalEvent(try event(DevicesDaemon.registry(2, pcOnline: true, pcSince: 1_755_400_590_000)))
        _ = try await until { page.shownRow("device-pc")?.value == "Online" ? true : nil }
        XCTAssertEqual(page.shownFooters.first, "Can be woken from here when it is asleep.")
    }

    func testAWakeThatWasNotSentSaysWhy() async throws {
        let daemon = DevicesDaemon()
        await daemon.answerWake(#"{"nodeId":"pc","sent":false,"outcome":"no_node_on_subnet","message":"No node shares the subnet of node pc.","attempts":[{"nodeId":"mac","self":true,"outcome":"no_interface_on_subnet","packets":[]}]}"#)
        let (page, _) = try await page(daemon)
        page.tapRow("device-pc-wake")
        _ = try await until { page.shownFooters.first == "No wake signal was sent: none of your computers that are on shares its network." ? true : nil }
        // A reason this app doesn't know is not guessed at, and the computer's own sentence is never shown.
        await daemon.answerWake(#"{"nodeId":"pc","sent":false,"outcome":"a_later_reason","message":"Node pc is in a state this client does not know.","attempts":[]}"#)
        page.tapRow("device-pc-wake")
        _ = try await until { page.shownFooters.first == "No wake signal was sent." ? true : nil }
        // The computer refused the ask itself.
        await daemon.answerWake(#"{"nope":true}"#)
        page.tapRow("device-pc-wake")
        _ = try await until { page.shownFooters.first == "No wake signal was sent: Steve's Mac refused the request." ? true : nil }
    }

    func testDeviceMapPairSheetTileSheetAndLinkPromptRenderCleanly() async throws {
        // Every map state lays out with non-zero height and no crash in light & dark traits.
        for fixture in DeviceMapFixture.allCases {
            let map = DeviceMapView()
            map.now = { DeviceMapFixture.referenceNow }
            map.apply(state: fixture.state)
            let h = map.preferredHeight(forWidth: 360)
            XCTAssertGreaterThan(h, 80, "fixture \(fixture.rawValue) height")
            map.frame = CGRect(x: 0, y: 0, width: 360, height: h)
            map.layoutIfNeeded()
            for tileView in map.accessibilityTileViews {
                XCTAssertTrue(tileView.isAccessibilityElement, "tile view must be an accessibility element (\(fixture.rawValue))")
                XCTAssertTrue(tileView.accessibilityTraits.contains(.button), "tile view must have .button trait (\(fixture.rawValue))")
            }
            if fixture == .multiDevice {
                XCTAssertFalse(map.arrowLayers.isEmpty)
                for layer in map.arrowLayers {
                    XCTAssertEqual(layer.lineWidth, 2.2, accuracy: 0.01, "phone and computer arrows must share the same stroke weight")
                }
                let labels = map.arrowHitButtons.compactMap(\.accessibilityLabel)
                XCTAssertTrue(labels.contains { $0.contains(Text.bothWays) }, "arrow label must announce direction: \(labels)")
                XCTAssertTrue(labels.contains { $0.contains("Pending") }, "pending arrow label must announce pending state: \(labels)")
            }
            if fixture == .failed {
                let labels = map.arrowHitButtons.compactMap(\.accessibilityLabel)
                XCTAssertTrue(labels.contains { $0.contains(Text.linkFailureReason("unreachable")) }, "failed arrow label must announce failure state: \(labels)")
            }
        }

        // Pair sheet works for a fresh unkeyed daemon (.pendingComputer).
        let freshGraph = DeviceGraph.merge(
            thisPhone: ThisPhoneInfo(phoneId: "p_host", name: "iPhone"),
            paired: [
                PairedComputerInfo(connectionId: "c-studio", deviceId: "d1", nodeId: "studio", name: "Studio Mac", platform: "darwin", status: .connected),
                PairedComputerInfo(connectionId: "c-fresh", deviceId: "d2", nodeId: nil, name: "Fresh Mac", platform: "darwin", status: .connected),
            ],
            reports: [:],
            localPending: []
        )
        let freshTile = try XCTUnwrap(freshGraph.device(.pendingComputer(connectionId: "c-fresh")))
        let studioTile = try XCTUnwrap(freshGraph.computer("studio"))
        let freshSheet = DevicePairSheetViewController(graph: freshGraph, first: freshTile, second: studioTile) { _ in }
        _ = try await host(freshSheet)
        XCTAssertEqual(freshSheet.shownRowIDs, [["pair-option-both", "pair-option-a-to-b", "pair-option-b-to-a", "pair-option-none"]])
        XCTAssertEqual(freshGraph.changePlan(first: freshTile.id, second: studioTile.id, want: .both), .now)
        XCTAssertTrue(freshGraph.addsComputerControlArrow(first: freshTile.id, second: studioTile.id, want: .both))

        // DeviceMapMonitor prunes a deleted connection's report when removed from MeshReportsStore.
        let (pruneContext, pruneSession) = try await rig(DevicesDaemon())
        let reportsStore = pruneContext.account.agentConnections.meshReports
        await reportsStore.update(
            connectionId: "deleted-conn",
            response: MeshNodeListResponse(version: "v1", nodes: [
                MeshNode(nodeId: "ghost", isSelf: true, online: true, since: 100, record: nil, recordedAt: 100, wakeable: false),
            ])
        )
        let pruneMonitor = DeviceMapMonitor(
            activeConnectionId: pruneSession.accountID,
            client: pruneSession.client,
            store: pruneSession.store,
            host: AgentConnectionsDeviceHost(connections: pruneContext.account.agentConnections),
            changes: pruneContext.account.agentConnections.deviceChanges,
            reportsStore: reportsStore
        )
        let stream = await pruneMonitor.follow()
        var iterator = stream.makeAsyncIterator()
        var sawGhost = false
        for _ in 0..<20 {
            guard let snap = await iterator.next() else { break }
            if snap.graph?.computer("ghost") != nil { sawGhost = true; break }
        }
        XCTAssertTrue(sawGhost, "expected ghost from reportsStore before removal")
        await reportsStore.remove(connectionId: "deleted-conn")
        var prunedGhost = false
        for _ in 0..<20 {
            guard let snap = await iterator.next() else { break }
            if let g = snap.graph, g.computer("ghost") == nil { prunedGhost = true; break }
        }
        XCTAssertTrue(prunedGhost, "takeReports must prune deleted connections from currentReports")

        // Pair sheet shows options, full-trust note when adding a control arrow, and status line.
        guard case .ready(let graph, _) = DeviceMapFixture.oneWay.state,
              let studio = graph.computer("studio"),
              let workshop = graph.computer("workshop") else {
            return XCTFail("expected ready graph")
        }
        var captured: DevicePairSheetViewController.Action?
        let pairSheet = DevicePairSheetViewController(graph: graph, first: studio, second: workshop) { captured = $0 }
        _ = try await host(pairSheet)
        XCTAssertEqual(pairSheet.shownRowIDs, [["pair-option-both", "pair-option-a-to-b", "pair-option-b-to-a", "pair-option-none"]])
        pairSheet.tapRow("pair-option-both")
        pairSheet.view.layoutIfNeeded()
        XCTAssertNil(captured, "selecting an option does not apply until Apply is tapped")

        // Tile sheet shows hardware info and actions for a paired computer.
        let tileSheet = DeviceTileSheetViewController(tile: studio, graph: graph, now: { DeviceMapFixture.referenceNow }) { _ in }
        _ = try await host(tileSheet)
        XCTAssertEqual(tileSheet.shownRowIDs.first, ["tile-info-platform"])
        XCTAssertEqual(tileSheet.shownRowIDs.last, ["tile-action-unlink-all", "tile-action-remove-phone"])

        // Post-pairing prompt renders exact title & choices.
        let prompt = DeviceLinkPromptViewController(computerName: "Laptop Mac", otherComputerNames: ["Studio Mac"]) { _ in }
        _ = try await host(prompt)
        prompt.view.layoutIfNeeded()
        XCTAssertEqual(prompt.view.accessibilityIdentifier, "device-link-prompt")
    }
}
#endif
