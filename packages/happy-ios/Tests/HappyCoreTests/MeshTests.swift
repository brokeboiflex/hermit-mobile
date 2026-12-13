import Foundation
import HappyWire
import XCTest
@testable import HappyCore

/// The computer's registry of itself and the computers linked with it
/// (happy-agent `API.md`, "Mesh"): its answers decode field for field, and
/// one that isn't the documented shape isn't read at all.
final class MeshTests: XCTestCase {
    /// `GET /v0/mesh/nodes`'s answer, as API.md gives it.
    static let registry = #"""
    {
        "version": "01991f3a-6d2f-7000-8000-3a0b2c4d5e6f",
        "nodes": [
            {
                "nodeId": "mac", "self": true, "online": true, "since": 1755400000000, "recordedAt": 1755400000500, "wakeable": true,
                "record": {
                    "name": "Steve's Mac", "platform": "darwin", "arch": "arm64", "hostname": "steves-mac.local", "version": "2026.11.3",
                    "cpu": { "model": "Apple M4 Pro", "cores": 14 }, "memoryBytes": 68719476736,
                    "gpus": [{ "name": "Apple M4 Pro", "vendor": "apple", "vramBytes": null }],
                    "services": {},
                    "interfaces": [{ "name": "en0", "address": "192.168.1.20", "netmask": "255.255.255.0", "broadcast": "192.168.1.255", "mac": "a4:83:e7:12:34:56" }],
                    "tailscale": ["100.72.10.5"]
                }
            },
            {
                "nodeId": "pc", "self": false, "online": false, "since": 1755390000000, "recordedAt": 1755380000000, "wakeable": true,
                "record": {
                    "name": "Gaming PC", "platform": "win32", "arch": "x64", "hostname": "GAMING-PC", "version": "2026.11.3",
                    "cpu": { "model": "AMD Ryzen 9 7950X", "cores": 32 }, "memoryBytes": 68719476736,
                    "gpus": [{ "name": "NVIDIA GeForce RTX 4090", "vendor": "nvidia", "vramBytes": 25757220864 }],
                    "services": {},
                    "interfaces": [{ "name": "Ethernet", "address": "192.168.1.50", "netmask": "255.255.255.0", "broadcast": "192.168.1.255", "mac": "d8:bb:c1:12:34:56" }],
                    "tailscale": ["100.101.102.103"]
                }
            }
        ]
    }
    """#

    /// `POST /v0/mesh/nodes/:nodeId/wake`'s answer, as API.md gives it.
    static let woken = #"""
    {
        "nodeId": "pc", "sent": true, "outcome": "sent",
        "message": "A magic packet for node pc was sent by node nas. It can take a minute to come online.",
        "attempts": [
            { "nodeId": "mac", "self": true, "outcome": "no_interface_on_subnet", "packets": [] },
            { "nodeId": "nas", "self": false, "outcome": "sent", "packets": [
                { "interface": "eth0", "address": "192.168.1.9", "mac": "d8:bb:c1:12:34:56", "destinations": ["192.168.1.255:9", "255.255.255.255:9"] }
            ] }
        ]
    }
    """#

    /// A linked computer that has never connected: every nullable field null.
    static let unseen = #"{"nodeId":"desktop","self":false,"online":false,"since":null,"record":null,"recordedAt":null,"wakeable":false}"#

    private func registry(_ json: String) throws -> MeshNodeListResponse {
        try JSONDecoder().decode(MeshNodeListResponse.self, from: Data(json.utf8))
    }

    private func node(_ json: String) throws -> MeshNode {
        try JSONDecoder().decode(MeshNode.self, from: Data(json.utf8))
    }

    func testTheRegistryDecodesFieldForField() throws {
        let registry = try registry(Self.registry)
        XCTAssertEqual(registry.version, "01991f3a-6d2f-7000-8000-3a0b2c4d5e6f")
        XCTAssertEqual(registry.nodes.map(\.nodeId), ["mac", "pc"])
        let mac = registry.nodes[0], pc = registry.nodes[1]
        XCTAssertTrue(mac.isSelf)
        XCTAssertTrue(mac.online)
        XCTAssertEqual(mac.since, 1_755_400_000_000)
        XCTAssertEqual(mac.recordedAt, 1_755_400_000_500)
        XCTAssertEqual(mac.record?.name, "Steve's Mac")
        XCTAssertEqual(mac.record?.platform, "darwin")
        XCTAssertEqual(mac.record?.cpu, MeshNodeRecord.CPU(model: "Apple M4 Pro", cores: 14))
        XCTAssertEqual(mac.record?.memoryBytes, 68_719_476_736)
        XCTAssertEqual(mac.record?.gpus, [MeshGpu(name: "Apple M4 Pro", vendor: "apple", vramBytes: nil)])
        XCTAssertEqual(mac.record?.tailscale, ["100.72.10.5"])
        XCTAssertFalse(pc.isSelf)
        XCTAssertFalse(pc.online)
        XCTAssertTrue(pc.wakeable)
        XCTAssertEqual(pc.record?.hostname, "GAMING-PC")
        XCTAssertEqual(pc.record?.gpus, [MeshGpu(name: "NVIDIA GeForce RTX 4090", vendor: "nvidia", vramBytes: 25_757_220_864)])
        XCTAssertEqual(pc.record?.interfaces.first?.mac, "d8:bb:c1:12:34:56")
        XCTAssertEqual(pc.record?.services, [:])
    }

    func testAComputerNeverSeenHasNoRecordAndNoSince() throws {
        let node = try node(Self.unseen)
        XCTAssertEqual(node, MeshNode(nodeId: "desktop", isSelf: false, online: false, since: nil, record: nil, recordedAt: nil, wakeable: false))
        // The computer that answered may have no ID of its own yet.
        XCTAssertNil(try self.node(Self.unseen.replacingOccurrences(of: #""nodeId":"desktop""#, with: #""nodeId":null"#)).nodeId)
    }

    /// A field the computer may send as `null` must still be sent: an
    /// answer without it is not the documented one.
    func testANullableFieldMayBeNullButNotMissing() {
        for field in [#""nodeId":"desktop","#, #""since":null,"#, #""record":null,"#, #""recordedAt":null,"#] {
            XCTAssertThrowsError(try node(Self.unseen.replacingOccurrences(of: field, with: "")), field)
        }
        XCTAssertThrowsError(try node(Self.unseen.replacingOccurrences(of: #","wakeable":false"#, with: "")))
        XCTAssertThrowsError(try node(Self.unseen.replacingOccurrences(of: #""self":false,"#, with: "")))
        XCTAssertThrowsError(try registry(Self.registry.replacingOccurrences(of: #""vendor": "apple", "vramBytes": null"#, with: #""vendor": "apple""#)), "a card without vramBytes")
        XCTAssertThrowsError(try registry(Self.registry.replacingOccurrences(of: #""version": "01991f3a-6d2f-7000-8000-3a0b2c4d5e6f","#, with: "")), "a registry without a version")
    }

    func testARecordIsReadOnlyInItsDocumentedShape() throws {
        XCTAssertThrowsError(try registry(Self.registry.replacingOccurrences(of: #""memoryBytes": 68719476736"#, with: #""memoryBytes": 1.5"#)), "memory is whole bytes")
        XCTAssertThrowsError(try registry(Self.registry.replacingOccurrences(of: #""cores": 14"#, with: #""cores": "14""#)), "cores is a number")
        XCTAssertThrowsError(try registry(Self.registry.replacingOccurrences(of: #""services": {}"#, with: #""services": []"#)), "services is an object")
        XCTAssertThrowsError(try registry(Self.registry.replacingOccurrences(of: #""tailscale": ["100.72.10.5"]"#, with: #""tailscale": null"#)), "tailscale is a list")
        XCTAssertThrowsError(try registry(Self.registry.replacingOccurrences(of: #""hostname": "steves-mac.local", "#, with: "")), "a record without a hostname")
        // A service is one property of `services`, kept by its name.
        let serving = try registry(Self.registry.replacingOccurrences(of: #""services": {}"#, with: #""services": {"render": {"queue": 2}}"#))
        XCTAssertEqual(serving.nodes[0].record?.services.keys.sorted(), ["render"])
        XCTAssertEqual(serving.nodes[1].record?.services.keys.sorted(), ["render"])
    }

    func testAWakeAnswerDecodesWithItsAttemptsAndPackets() throws {
        let response = try JSONDecoder().decode(MeshWakeResponse.self, from: Data(Self.woken.utf8))
        XCTAssertEqual(response.nodeId, "pc")
        XCTAssertTrue(response.sent)
        XCTAssertEqual(response.outcome, "sent")
        XCTAssertEqual(response.attempts.map(\.nodeId), ["mac", "nas"])
        XCTAssertEqual(response.attempts.map(\.isSelf), [true, false])
        XCTAssertEqual(response.attempts.map(\.outcome), ["no_interface_on_subnet", "sent"])
        XCTAssertNil(response.attempts[1].error)
        XCTAssertEqual(response.attempts[1].packets.first?.destinations, ["192.168.1.255:9", "255.255.255.255:9"])
        XCTAssertNil(response.attempts[1].packets.first?.error)
        // `error` is the one field that may be left out, on an attempt and on a packet.
        let refused = Self.woken
            .replacingOccurrences(of: #""outcome": "no_interface_on_subnet", "packets": []"#, with: #""outcome": "unreachable", "packets": [], "error": "No answer in five seconds.""#)
            .replacingOccurrences(of: #""destinations": ["192.168.1.255:9", "255.255.255.255:9"]"#, with: #""destinations": [], "error": "EHOSTUNREACH""#)
        let failed = try JSONDecoder().decode(MeshWakeResponse.self, from: Data(refused.utf8))
        XCTAssertEqual(failed.attempts[0].error, "No answer in five seconds.")
        XCTAssertEqual(failed.attempts[1].packets.first?.error, "EHOSTUNREACH")
        XCTAssertThrowsError(try JSONDecoder().decode(MeshWakeResponse.self, from: Data(Self.woken.replacingOccurrences(of: #""sent": true, "#, with: "").utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(MeshWakeResponse.self, from: Data(#"{"nodeId":"pc","sent":false,"outcome":"no_record","message":"No record."}"#.utf8)), "attempts is required")
    }

    /// `sent` alone decides success; the outcome only says why nothing was sent.
    func testAWakeIsSentByThoseThatSentItOrSaysWhyNot() throws {
        let response = try JSONDecoder().decode(MeshWakeResponse.self, from: Data(Self.woken.utf8))
        XCTAssertEqual(DeviceWake(response), .sent(from: [DeviceWake.Sender(nodeId: "nas", isSelf: false)]))
        func unsent(_ outcome: String) throws -> DeviceWake {
            DeviceWake(try JSONDecoder().decode(MeshWakeResponse.self, from: Data(#"{"nodeId":"pc","sent":false,"outcome":"\#(outcome)","message":"Nothing was sent.","attempts":[]}"#.utf8)))
        }
        XCTAssertEqual(try unsent("self"), .unsent(.itself))
        XCTAssertEqual(try unsent("no_record"), .unsent(.noDetails))
        XCTAssertEqual(try unsent("no_interfaces"), .unsent(.noConnection))
        XCTAssertEqual(try unsent("no_node_on_subnet"), .unsent(.noComputerOnNetwork))
        XCTAssertEqual(try unsent("send_failed"), .unsent(.sendFailed))
        XCTAssertEqual(try unsent("a_later_reason"), .unsent(.other))
        // An outcome that reads as success without `sent` is not one.
        XCTAssertEqual(try unsent("sent"), .unsent(.other))
        XCTAssertEqual(DeviceWake(failure: AgentClientError.status(403, code: "forbidden", message: nil)), .failed(.refused))
        XCTAssertEqual(DeviceWake(failure: URLError(.timedOut)), .failed(.unreachable))
    }

    func testAComputersKindComesFromItsPlatform() {
        XCTAssertEqual(DeviceKind(platform: "darwin"), .mac)
        XCTAssertEqual(DeviceKind(platform: "win32"), .windows)
        XCTAssertEqual(DeviceKind(platform: "linux"), .linux)
        XCTAssertEqual(DeviceKind(platform: "freebsd"), .other)
    }

    func testLinksBlockAndPeerMetadataDecodeFieldForField() throws {
        let json = #"""
        {
            "version": "01991f3a-6d2f-7000-8000-3a0b2c4d5e6f",
            "nodes": [
                {
                    "nodeId": "mac", "self": true, "online": true, "since": 1755400000000, "recordedAt": 1755400000500, "wakeable": true,
                    "source": "pairing", "removable": true, "peerControlsThis": true,
                    "record": {
                        "name": "Studio", "platform": "darwin", "arch": "arm64", "hostname": "studio.local", "version": "2026.12.0",
                        "cpu": { "model": "Apple M4", "cores": 10 }, "memoryBytes": 34359738368,
                        "gpus": [], "services": {}, "interfaces": [], "tailscale": [],
                        "links": {
                            "peers": [
                                { "nodeId": "pc", "name": "Gaming PC", "platform": "win32", "peerControlsThis": false }
                            ],
                            "phones": [
                                {
                                    "deviceId": "dev-1", "phoneId": "p_abc", "name": "Alex's iPhone", "platform": "ios",
                                    "computers": [{ "nodeId": "mac", "deviceId": "dev-1", "name": "Studio", "platform": "darwin" }]
                                },
                                {
                                    "deviceId": "dev-2", "phoneId": null, "name": "Old Phone", "platform": "android",
                                    "computers": []
                                }
                            ],
                            "pending": [
                                { "a": "mac", "b": "pc", "want": "aControlsB", "waitingFor": ["pc"] }
                            ]
                        }
                    }
                }
            ]
        }
        """#
        let list = try registry(json)
        let node = try XCTUnwrap(list.nodes.first)
        XCTAssertEqual(node.source, "pairing")
        XCTAssertEqual(node.removable, true)
        XCTAssertEqual(node.peerControlsThis, true)
        let links = try XCTUnwrap(node.record?.links)
        XCTAssertEqual(links.peers, [MeshLinksPeer(nodeId: "pc", name: "Gaming PC", platform: "win32", peerControlsThis: false)])
        XCTAssertEqual(links.phones.count, 2)
        XCTAssertEqual(links.phones[0].phoneId, "p_abc")
        XCTAssertNil(links.phones[1].phoneId)
        XCTAssertEqual(links.pending, [MeshLinksPending(a: "mac", b: "pc", want: .aControlsB, waitingFor: ["pc"])])

        // `phoneId` is nullable-but-required on `MeshLinksPhone`.
        let missingPhoneId = json.replacingOccurrences(of: #""phoneId": null, "#, with: "")
        XCTAssertThrowsError(try registry(missingPhoneId))
    }

    func testInvitationAcceptRemoveLinksAndPhoneWireTypes() throws {
        let create = try JSONDecoder().decode(MeshInvitationCreateResponse.self, from: Data(#"""
        {
            "invitation": {
                "invitationId": "inv-1", "nodeId": "studio", "name": "Studio",
                "createdAt": 1000, "expiresAt": 601000, "addresses": ["127.0.0.1:4100"], "loopbackOnly": true
            },
            "code": "hermit-secret-code-123"
        }
        """#.utf8))
        XCTAssertEqual(create.invitation.invitationId, "inv-1")
        XCTAssertTrue(create.invitation.loopbackOnly)
        XCTAssertEqual(create.code, "hermit-secret-code-123")
        // Security invariant: code must never appear in description / debugDescription.
        XCTAssertFalse("\(create)".contains("hermit-secret-code-123"))
        XCTAssertFalse(String(reflecting: create).contains("hermit-secret-code-123"))
        let acceptReq = MeshPairingAcceptRequest(code: "hermit-secret-code-123")
        XCTAssertFalse("\(acceptReq)".contains("hermit-secret-code-123"))

        let cancel = try JSONDecoder().decode(MeshInvitationCancelResponse.self, from: Data(#"{"invitationId":"inv-1","cancelled":true}"#.utf8))
        XCTAssertTrue(cancel.cancelled)
        XCTAssertThrowsError(try JSONDecoder().decode(MeshInvitationCancelResponse.self, from: Data(#"{"invitationId":"inv-1","cancelled":false}"#.utf8)))

        let removed = try JSONDecoder().decode(MeshNodeRemoveResponse.self, from: Data(#"{"nodeId":"pc","removed":true,"peerForgot":true,"peerOutcome":"forgot","message":"Removed."}"#.utf8))
        XCTAssertTrue(removed.removed)
        XCTAssertThrowsError(try JSONDecoder().decode(MeshNodeRemoveResponse.self, from: Data(#"{"nodeId":"pc","removed":false,"peerForgot":false,"peerOutcome":"err","message":"No."}"#.utf8)))

        let linksResp = try JSONDecoder().decode(MeshLinksUpdateResponse.self, from: Data(#"{"a":"done","b":"pending","failed":null}"#.utf8))
        XCTAssertEqual(linksResp.a, .done)
        XCTAssertEqual(linksResp.b, .pending)
        XCTAssertNil(linksResp.failed)
        // `failed` is required-nullable.
        XCTAssertThrowsError(try JSONDecoder().decode(MeshLinksUpdateResponse.self, from: Data(#"{"a":"done","b":"done"}"#.utf8)))

        let phoneResp = try JSONDecoder().decode(MeshPhoneReportResponse.self, from: Data(#"{"deviceId":"d_1","phoneId":"p_1","name":"iPhone","platform":"ios","computers":[]}"#.utf8))
        XCTAssertEqual(phoneResp.phoneId, "p_1")
    }
}
