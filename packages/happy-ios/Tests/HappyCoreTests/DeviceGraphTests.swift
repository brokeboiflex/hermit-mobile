import Foundation
import XCTest
@testable import HappyCore

final class DeviceGraphTests: XCTestCase {
    private let thisPhone = ThisPhoneInfo(phoneId: "p_this", name: "My iPhone", platform: "ios")

    private func record(
        name: String,
        platform: String = "darwin",
        links: MeshLinks? = nil
    ) -> MeshNodeRecord {
        MeshNodeRecord(
            name: name,
            platform: platform,
            arch: "arm64",
            hostname: "\(name.lowercased()).local",
            version: "2026.12.0",
            cpu: MeshNodeRecord.CPU(model: "Apple M4", cores: 10),
            memoryBytes: 34_359_738_368,
            gpus: [],
            services: [:],
            interfaces: [],
            tailscale: [],
            links: links
        )
    }

    func testFoldsDuplicateConnectionsAndKeepsSameNamedDistinctComputersSeparate() {
        let paired = [
            PairedComputerInfo(connectionId: "conn-1", deviceId: "d1", nodeId: "node-a", name: "Mac", platform: "darwin", status: .connected),
            // Duplicate connection to the same installation (same nodeId).
            PairedComputerInfo(connectionId: "conn-1-dup", deviceId: "d1b", nodeId: "node-a", name: "Mac", platform: "darwin", status: .retrying),
            // Different installation that happens to have the same display name.
            PairedComputerInfo(connectionId: "conn-2", deviceId: "d2", nodeId: "node-b", name: "Mac", platform: "darwin", status: .connected),
        ]
        let reports: [String: MeshNodeListResponse] = [
            "conn-1": MeshNodeListResponse(version: "v1", nodes: [
                MeshNode(nodeId: "node-a", isSelf: true, online: true, since: 1000, record: record(name: "Mac"), recordedAt: 1000, wakeable: false),
            ]),
            "conn-2": MeshNodeListResponse(version: "v1", nodes: [
                MeshNode(nodeId: "node-b", isSelf: true, online: true, since: 2000, record: record(name: "Mac"), recordedAt: 2000, wakeable: false),
            ]),
        ]

        let graph = DeviceGraph.merge(thisPhone: thisPhone, paired: paired, reports: reports, localPending: [])
        let computerIds = graph.devices.compactMap(\.id.nodeId)
        XCTAssertEqual(computerIds, ["node-a", "node-b"], "duplicate connections fold by nodeId; distinct IDs with same name never merge")
        // Connected status wins when folding duplicate connections.
        XCTAssertEqual(graph.computer("node-a")?.online, true)
        XCTAssertEqual(graph.computer("node-a")?.pairedConnectionId, "conn-1")
    }

    func testMergesDirectionsBothOneWayAndLegacyDefaultBoth() {
        let paired = [
            PairedComputerInfo(connectionId: "c-a", deviceId: "d-a", nodeId: "a", name: "Studio", platform: "darwin", status: .connected),
            PairedComputerInfo(connectionId: "c-b", deviceId: "d-b", nodeId: "b", name: "Workshop", platform: "win32", status: .connected),
        ]
        let reportA = MeshNodeListResponse(version: "v1", nodes: [
            MeshNode(
                nodeId: "a", isSelf: true, online: true, since: 100,
                record: record(name: "Studio", links: MeshLinks(
                    peers: [MeshLinksPeer(nodeId: "b", name: "Workshop", platform: "win32", peerControlsThis: false)],
                    phones: [],
                    pending: []
                )),
                recordedAt: 100, wakeable: false
            ),
            MeshNode(nodeId: "b", isSelf: false, online: true, since: 100, record: record(name: "Workshop", platform: "win32"), recordedAt: 100, wakeable: true, source: "pairing", removable: true, peerControlsThis: false),
        ])
        let reportB = MeshNodeListResponse(version: "v1", nodes: [
            MeshNode(
                nodeId: "b", isSelf: true, online: true, since: 100,
                record: record(name: "Workshop", platform: "win32", links: MeshLinks(
                    peers: [MeshLinksPeer(nodeId: "a", name: "Studio", platform: "darwin", peerControlsThis: true)],
                    phones: [],
                    pending: []
                )),
                recordedAt: 100, wakeable: false
            ),
            MeshNode(nodeId: "a", isSelf: false, online: true, since: 100, record: record(name: "Studio"), recordedAt: 100, wakeable: true, source: "pairing", removable: true, peerControlsThis: true),
        ])

        let graph = DeviceGraph.merge(thisPhone: thisPhone, paired: paired, reports: ["c-a": reportA, "c-b": reportB], localPending: [])
        let state = graph.computerLinkState(between: "a", and: "b")
        XCTAssertEqual(state.current, .aControlsB)
        XCTAssertTrue(state.linked)
        XCTAssertTrue(state.removable)

        // Legacy agent (no `links` block and no `peerControlsThis`) defaults to both ways.
        let legacyReport = MeshNodeListResponse(version: "v1", nodes: [
            MeshNode(nodeId: "a", isSelf: true, online: true, since: 100, record: record(name: "Studio"), recordedAt: 100, wakeable: false),
            MeshNode(nodeId: "b", isSelf: false, online: true, since: 100, record: record(name: "Workshop", platform: "win32"), recordedAt: 100, wakeable: false),
        ])
        let legacyGraph = DeviceGraph.merge(thisPhone: thisPhone, paired: [paired[0]], reports: ["c-a": legacyReport], localPending: [])
        XCTAssertEqual(legacyGraph.computerLinkState(between: "a", and: "b").current, .both)
    }

    func testReachabilityOutOfReachAndOutsideFlowStrip() {
        // Phone is paired only with A. A controls B. C is linked with B (B does NOT control C, or C controls B only) so phone cannot reach C.
        // D is paired with another phone reported by A? Actually let's test an outside-the-flow computer D reported by another phone.
        let paired = [
            PairedComputerInfo(connectionId: "c-a", deviceId: "d-a", nodeId: "a", name: "Studio", platform: "darwin", status: .connected),
        ]
        let reportA = MeshNodeListResponse(version: "v1", nodes: [
            MeshNode(
                nodeId: "a", isSelf: true, online: true, since: 100,
                record: record(name: "Studio", links: MeshLinks(
                    peers: [MeshLinksPeer(nodeId: "b", name: "Workshop", platform: "win32", peerControlsThis: false)],
                    phones: [
                        MeshLinksPhone(
                            deviceId: "other-dev", phoneId: "p_other", name: "Work Phone", platform: "android",
                            computers: [
                                MeshLinksPhoneComputer(nodeId: "a", deviceId: "other-dev", name: "Studio", platform: "darwin"),
                                MeshLinksPhoneComputer(nodeId: "c", deviceId: "other-dev-c", name: "Office", platform: "linux"),
                            ]
                        ),
                    ],
                    pending: []
                )),
                recordedAt: 100, wakeable: false
            ),
            MeshNode(
                nodeId: "b", isSelf: false, online: false, since: 50,
                record: record(name: "Workshop", platform: "win32", links: MeshLinks(
                    peers: [MeshLinksPeer(nodeId: "a", name: "Studio", platform: "darwin", peerControlsThis: true)],
                    phones: [],
                    pending: []
                )),
                recordedAt: 50, wakeable: true, source: "pairing", removable: true, peerControlsThis: false
            ),
        ])

        let graph = DeviceGraph.merge(thisPhone: thisPhone, paired: paired, reports: ["c-a": reportA], localPending: [])
        // A is directly paired & inReach; B is controlled by A so inReach (delegated), C is only on Work Phone (not in reach of this phone).
        XCTAssertEqual(graph.computer("a")?.inReach, true)
        XCTAssertEqual(graph.computer("b")?.inReach, true)
        XCTAssertEqual(graph.computer("c")?.inReach, false)

        // Changing A <-> B to both ways waits for B (offline) since A is online and both are inReach.
        // Actually B is already linked to A with A->B; adding B->A changes A's setting (A is online!) -> done now!
        XCTAssertEqual(graph.changePlan(first: .computer("a"), second: .computer("b"), want: .both), .now)
        // Changing A <-> C to both ways is out of reach because C is not in reach of this phone.
        if case .outOfReach(let places) = graph.changePlan(first: .computer("a"), second: .computer("c"), want: .both) {
            XCTAssertTrue(places.contains("Office"))
        } else {
            XCTFail("expected outOfReach for C")
        }

        // Now test a computer truly outside the flow (unlinked from everything in this phone's connected group):
        let unlinkedReport = MeshNodeListResponse(version: "v1", nodes: [
            MeshNode(nodeId: "a", isSelf: true, online: true, since: 100, record: record(name: "Studio"), recordedAt: 100, wakeable: false),
            MeshNode(nodeId: "b", isSelf: false, online: true, since: 100, record: record(name: "Workshop"), recordedAt: 100, wakeable: false, source: "config", removable: false),
        ])
        let configGraph = DeviceGraph.merge(thisPhone: thisPhone, paired: paired, reports: ["c-a": unlinkedReport], localPending: [])
        XCTAssertEqual(configGraph.changePlan(first: .computer("a"), second: .computer("b"), want: .none), .configuredInFile)
    }

    func testPendingChangeAndCancelPlan() {
        let paired = [
            PairedComputerInfo(connectionId: "c-a", deviceId: "d-a", nodeId: "a", name: "Studio", platform: "darwin", status: .connected),
            PairedComputerInfo(connectionId: "c-b", deviceId: "d-b", nodeId: "b", name: "Workshop", platform: "win32", status: .retrying),
        ]
        let pending = PendingDeviceChange(a: "a", b: "b", want: .both, waitingFor: ["b"], fromPhoneOutbox: true)
        let graph = DeviceGraph.merge(thisPhone: thisPhone, paired: paired, reports: [:], localPending: [pending])

        let state = graph.computerLinkState(between: "a", and: "b")
        XCTAssertEqual(state.current, .none)
        XCTAssertEqual(state.pending?.want, .both)
        // Picking current state (.none) cancels the pending change.
        XCTAssertEqual(graph.changePlan(first: .computer("a"), second: .computer("b"), want: .none), .cancelsPending)
        // Picking a new arrow adds trust warning; picking .none does not.
        XCTAssertTrue(graph.addsComputerControlArrow(first: .computer("a"), second: .computer("b"), want: .both))
        XCTAssertFalse(graph.addsComputerControlArrow(first: .computer("a"), second: .computer("b"), want: .none))
    }

    func testSeenOrderKeepsExistingTilePositionsStable() {
        let paired = [
            PairedComputerInfo(connectionId: "c-a", deviceId: "d-a", nodeId: "a", name: "Studio", platform: "darwin", status: .connected),
            PairedComputerInfo(connectionId: "c-b", deviceId: "d-b", nodeId: "b", name: "Workshop", platform: "win32", status: .connected),
            PairedComputerInfo(connectionId: "c-c", deviceId: "d-c", nodeId: "c", name: "Laptop", platform: "linux", status: .connected),
        ]
        let order: [DeviceID] = [.phone("p_this"), .computer("b"), .computer("a")]
        let graph = DeviceGraph.merge(thisPhone: thisPhone, paired: paired, reports: [:], localPending: [], seenOrder: order)
        XCTAssertEqual(graph.computersInFlow.map(\.id), [.computer("b"), .computer("a"), .computer("c")])
    }

    func testComputerPhoneSeesOnlineStaysOnlineAndOfflineCachedReportsAreDiscounted() async {
        // 1. Phone sees Laptop online (connected + self online): peer reporting Laptop offline must NOT mark it offline.
        let pairedOnline = [
            PairedComputerInfo(connectionId: "c-a", deviceId: "d-a", nodeId: "a", name: "Studio", platform: "darwin", status: .connected),
            PairedComputerInfo(connectionId: "c-b", deviceId: "d-b", nodeId: "b", name: "Laptop", platform: "darwin", status: .connected),
        ]
        let reportA = MeshNodeListResponse(version: "v2", nodes: [
            MeshNode(nodeId: "a", isSelf: true, online: true, since: 100, record: record(name: "Studio"), recordedAt: 100, wakeable: false),
            MeshNode(
                nodeId: "b", isSelf: false, online: false, since: 90,
                record: record(name: "Laptop", links: MeshLinks(
                    peers: [MeshLinksPeer(nodeId: "a", name: "Studio", platform: "darwin", peerControlsThis: false)],
                    phones: [],
                    pending: []
                )),
                recordedAt: 200, wakeable: false, source: "pairing", removable: true, peerControlsThis: true
            ),
        ])
        let liveReportB = MeshNodeListResponse(version: "v1", nodes: [
            MeshNode(
                nodeId: "b", isSelf: true, online: true, since: 80,
                record: record(name: "Laptop", links: MeshLinks(
                    peers: [MeshLinksPeer(nodeId: "a", name: "Studio", platform: "darwin", peerControlsThis: true)],
                    phones: [],
                    pending: []
                )),
                recordedAt: 80, wakeable: false
            ),
        ])
        let onlineGraph = DeviceGraph.merge(thisPhone: thisPhone, paired: pairedOnline, reports: ["c-a": reportA, "c-b": liveReportB], localPending: [])
        XCTAssertEqual(onlineGraph.computer("a")?.online, true)
        XCTAssertEqual(onlineGraph.computer("b")?.online, true, "computer the phone itself sees online stays online")

        // 2. When B is offline (retrying), B's stale cached self-report must NOT beat A's live peer-cached report,
        //    and B must show offline.
        let pairedBOffline = [
            PairedComputerInfo(connectionId: "c-a", deviceId: "d-a", nodeId: "a", name: "Studio", platform: "darwin", status: .connected),
            PairedComputerInfo(connectionId: "c-b", deviceId: "d-b", nodeId: "b", name: "Laptop", platform: "darwin", status: .retrying),
        ]
        let offlineGraph = DeviceGraph.merge(thisPhone: thisPhone, paired: pairedBOffline, reports: ["c-a": reportA, "c-b": liveReportB], localPending: [])
        XCTAssertEqual(offlineGraph.computer("b")?.online, false, "offline B with stale cached report must show offline")
        // A's live report carries B's newer record (`peerControlsThis: false` -> A does NOT control B, B controls A).
        XCTAssertEqual(offlineGraph.computerLinkState(between: "a", and: "b").current, .bControlsA,
                       "live report must outrank offline computer's stale cached links")

        // 3. Two live peer-cached reports tie-break by larger `recordedAt`.
        let pairedTwoLive = [
            PairedComputerInfo(connectionId: "c-a", deviceId: "d-a", nodeId: "a", name: "Studio", platform: "darwin", status: .connected),
            PairedComputerInfo(connectionId: "c-c", deviceId: "d-c", nodeId: "c", name: "Mini", platform: "darwin", status: .connected),
        ]
        let peerOld = MeshNodeListResponse(version: "v1", nodes: [
            MeshNode(nodeId: "a", isSelf: true, online: true, since: 100, record: record(name: "Studio"), recordedAt: 100, wakeable: false),
            MeshNode(
                nodeId: "b", isSelf: false, online: false, since: 50,
                record: record(name: "Laptop", links: MeshLinks(
                    peers: [MeshLinksPeer(nodeId: "a", name: "Studio", platform: "darwin", peerControlsThis: true)],
                    phones: [],
                    pending: []
                )),
                recordedAt: 100, wakeable: false, source: "pairing", removable: true, peerControlsThis: true
            ),
        ])
        let peerNew = MeshNodeListResponse(version: "v1", nodes: [
            MeshNode(nodeId: "c", isSelf: true, online: true, since: 100, record: record(name: "Mini"), recordedAt: 100, wakeable: false),
            MeshNode(
                nodeId: "b", isSelf: false, online: false, since: 50,
                record: record(name: "Laptop", links: MeshLinks(
                    peers: [MeshLinksPeer(nodeId: "a", name: "Studio", platform: "darwin", peerControlsThis: false)],
                    phones: [],
                    pending: []
                )),
                recordedAt: 300, wakeable: false, source: "pairing", removable: true, peerControlsThis: true
            ),
        ])
        let tieBreakGraph = DeviceGraph.merge(thisPhone: thisPhone, paired: pairedTwoLive, reports: ["c-a": peerOld, "c-c": peerNew], localPending: [])
        XCTAssertEqual(tieBreakGraph.computerLinkState(between: "a", and: "b").current, .bControlsA,
                       "newer recordedAt must win equal-rank tie-break")

        // 4. MeshReportsStore.update keeps newer version and ignores older snapshots; remove prunes deleted connections.
        let store = MeshReportsStore(directory: nil)
        await store.update(connectionId: "c-a", response: MeshNodeListResponse(version: "0199-v2", nodes: reportA.nodes))
        await store.update(connectionId: "c-a", response: MeshNodeListResponse(version: "0199-v1", nodes: []))
        let stored = await store.currentReports()
        XCTAssertEqual(stored["c-a"]?.version, "0199-v2", "older version must never overwrite newer snapshot")
        await store.remove(connectionId: "c-a")
        let afterRemove = await store.currentReports()
        XCTAssertNil(afterRemove["c-a"])
    }

    func testPendingComputerSupportsChangePlanTrustNoteAndMapsOutboxWithoutPhantomTile() {
        let freshId = DeviceID.pendingComputer(connectionId: "c-fresh")
        let studioId = DeviceID.computer("studio")
        let paired = [
            PairedComputerInfo(connectionId: "c-studio", deviceId: "d-studio", nodeId: "studio", name: "Studio Mac", platform: "darwin", status: .connected),
            PairedComputerInfo(connectionId: "c-fresh", deviceId: "d-fresh", nodeId: nil, name: "Fresh Mac", platform: "darwin", status: .connected),
        ]

        // Before queueing a change: fresh daemon can be planned and triggers trust warning.
        let initial = DeviceGraph.merge(thisPhone: thisPhone, paired: paired, reports: [:], localPending: [])
        XCTAssertEqual(initial.changePlan(first: freshId, second: studioId, want: .both), .now)
        XCTAssertTrue(initial.addsComputerControlArrow(first: freshId, second: studioId, want: .both))
        XCTAssertTrue(initial.addsComputerControlArrow(first: freshId, second: studioId, want: .aControlsB))
        XCTAssertFalse(initial.addsComputerControlArrow(first: freshId, second: studioId, want: .none))

        // With an outbox entry keyed "pending:c-fresh": must map to `.pendingComputer("c-fresh")` with NO phantom tile!
        let outbox = [PendingDeviceChange(a: "pending:c-fresh", b: "studio", want: .aControlsB, waitingFor: ["studio"], fromPhoneOutbox: true)]
        let withPending = DeviceGraph.merge(thisPhone: thisPhone, paired: paired, reports: [:], localPending: outbox)
        XCTAssertNil(withPending.device(.computer("pending:c-fresh")), "must never materialize phantom .computer(\"pending:...\") tile")
        XCTAssertEqual(withPending.computersInFlow.map(\.id).sorted(), [studioId, freshId].sorted())
        XCTAssertEqual(withPending.changePlan(first: freshId, second: studioId, want: .none), .cancelsPending)
        let pendingArrow = withPending.arrows.first { $0.from == freshId && $0.to == studioId }
        XCTAssertNotNil(pendingArrow, "pending arrow must attach directly to the .pendingComputer tile")

        // Once the fresh daemon mints its real `nodeId = "laptop"`, the outbox entry migrates to `.computer("laptop")`.
        let pairedMinted = [
            PairedComputerInfo(connectionId: "c-studio", deviceId: "d-studio", nodeId: "studio", name: "Studio Mac", platform: "darwin", status: .connected),
            PairedComputerInfo(connectionId: "c-fresh", deviceId: "d-fresh", nodeId: "laptop", name: "Fresh Mac", platform: "darwin", status: .connected),
        ]
        let afterMint = DeviceGraph.merge(thisPhone: thisPhone, paired: pairedMinted, reports: [:], localPending: outbox)
        XCTAssertNil(afterMint.device(freshId))
        XCTAssertNil(afterMint.device(.computer("pending:c-fresh")))
        XCTAssertEqual(afterMint.computerLinkState(between: "laptop", and: "studio").pending?.want, .aControlsB)
    }
}
