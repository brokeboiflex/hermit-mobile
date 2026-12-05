import Foundation
import XCTest
@testable import HappyCore
import HappyWire

/// The Keychain as the share extension and the app see it, counting the
/// registry copy's writes.
private final class CountingKeychain: KeychainBackend, @unchecked Sendable {
    let base = AccountsKeychain()
    private let lock = NSLock()
    private var writes = 0
    var registryWrites: Int { lock.withLock { writes } }

    private func counted(_ query: KeychainItemQuery) {
        if query.service == SharedPairing.service { lock.withLock { writes += 1 } }
    }
    func copyData(_ query: KeychainItemQuery) throws -> Data? { try base.copyData(query) }
    func add(_ query: KeychainItemQuery, data: Data, accessibility: KeychainAccessibility) throws -> KeychainAddResult {
        counted(query)
        return try base.add(query, data: data, accessibility: accessibility)
    }
    func update(_ query: KeychainItemQuery, data: Data) throws { try base.update(query, data: data) }
    func update(_ query: KeychainItemQuery, data: Data, accessibility: KeychainAccessibility) throws {
        try base.update(query, data: data, accessibility: accessibility)
    }
    func delete(_ query: KeychainItemQuery) { base.delete(query) }
}

/// The share extension finds the computer to save to in the app's own
/// Keychain access group: the credentials where they have always been, and
/// a copy of the registry without pictures that the app writes there
/// (`SharedPairing`, `AgentConnectionStorage`). Nothing is moved.
@MainActor
final class SharedPairingTests: XCTestCase {
    private let keychain = CountingKeychain()
    private lazy var store = KeychainAgentConnectionCredentialStore(backend: keychain.base)

    private func value(_ id: String = "device") -> AgentConnectionCredentials {
        AgentConnectionCredentials(address: "tcAddress", port: 24781, deviceID: id, deviceToken: CanonicalBase64URL.encode(Data(repeating: 7, count: 32)))
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func kind(_ found: SharedPairing.Found) -> String {
        switch found {
        case .computer(let computer): "\(computer.id) \(computer.name)"
        case .unpaired: "unpaired"
        case .teamOnly: "teamOnly"
        }
    }

    /// A pairing made now: the extension finds it under the computer's own
    /// name; the copy holds no picture and no secret, and the registry and
    /// credentials stay where they were.
    func testAPairingIsFoundByTheExtension() async throws {
        let own = try folder()
        let manager = AgentConnections(credentials: store, directory: own, makeTransport: { _ in IdentityTransport() }, shared: keychain)
        await manager.setForeground(false)
        let paired = try await manager.add(value(), name: "Studio Mac")
        XCTAssertEqual(kind(try SharedPairing.find(in: keychain, credentials: store)), "\(paired.id) Verified Mac")
        let copy = try XCTUnwrap(keychain.copyData(SharedPairing.query))
        let text = String(decoding: copy, as: UTF8.self)
        XCTAssertFalse(text.contains(value().deviceToken))
        XCTAssertFalse(text.contains(value().address))
        XCTAssertFalse(text.contains("\"avatar\":\""), "the copy carries a picture")
        XCTAssertTrue(FileManager.default.fileExists(atPath: own.appendingPathComponent("direct-accounts.json").path))
        XCTAssertEqual(try store.all()[paired.id], value())
    }

    /// Paired by a build that wrote no copy: the extension still finds the
    /// computer, by its credential, until the app opens and writes one.
    func testSomeonePairedBeforeIsFoundAfterTheUpgrade() async throws {
        let own = try folder()
        let before = AgentConnections(credentials: store, directory: own, makeTransport: { _ in IdentityTransport() })
        await before.setForeground(false)
        let paired = try await before.add(value(), name: "Studio Mac")
        XCTAssertNil(try keychain.copyData(SharedPairing.query))
        XCTAssertEqual(kind(try SharedPairing.find(in: keychain, credentials: store)), "\(paired.id) \(AgentName.fallback)")

        let after = AgentConnections(credentials: store, directory: own, shared: keychain)
        await after.setForeground(false)
        try await after.restore()
        XCTAssertEqual(after.activeID, paired.id)
        XCTAssertEqual(kind(try SharedPairing.find(in: keychain, credentials: store)), "\(paired.id) Verified Mac")
    }

    /// The copy is written when what it says changes, not on every write
    /// of the registry; a removal leaves the extension unpaired.
    func testTheCopyFollowsTheRegistry() async throws {
        let own = try folder()
        let manager = AgentConnections(credentials: store, directory: own, makeTransport: { _ in IdentityTransport() }, shared: keychain)
        await manager.setForeground(false)
        let paired = try await manager.add(value(), name: "Studio Mac")
        let written = keychain.registryWrites
        XCTAssertGreaterThan(written, 0)
        try await manager.select(paired.id)
        XCTAssertEqual(keychain.registryWrites, written, "the same registry written again")
        let relaunched = AgentConnections(credentials: store, directory: own, shared: keychain)
        await relaunched.setForeground(false)
        try await relaunched.restore()
        try await relaunched.remove(paired.id)
        XCTAssertEqual(kind(try SharedPairing.find(in: keychain, credentials: store)), "unpaired")
    }

    /// The extension saves to the computer the app has open; else to the
    /// first one paired; a revoked pairing or a team server is none.
    func testWhichComputerTheExtensionSavesTo() throws {
        XCTAssertEqual(kind(try SharedPairing.find(in: keychain, credentials: store)), "unpaired", "nothing paired")
        try store.save(value("a"), id: "a")
        try store.save(value("b"), id: "b")
        let origin = try AgentOrigin("https://team.example")
        let method = OAuthMethod(id: "sso", name: "Team", authorizationUrl: "https://team.example/authorize", tokenUrl: "https://team.example/token", clientId: "c")
        try store.save(.server(origin, signIn: ServerSignInRecord(method: method, grant: OAuthGrant(refreshToken: "r", clientId: "c"), userId: nil)), id: "team")
        var revoked = AgentConnection(id: "a", name: "Old Mac")
        revoked.revoked = true
        func write(_ accounts: [AgentConnection], active: String?) throws {
            try SharedPairing.write(SharedPairing.encode(AgentConnectionStorage.Registry(accounts: accounts, activeID: active)), to: keychain)
        }
        try write([AgentConnection(id: "a", name: "Studio Mac"), AgentConnection(id: "b", name: "Workshop Mac")], active: "b")
        XCTAssertEqual(kind(try SharedPairing.find(in: keychain, credentials: store)), "b Workshop Mac")
        try write([AgentConnection(id: "team", name: "Team"), AgentConnection(id: "a", name: "Studio Mac")], active: "team")
        XCTAssertEqual(kind(try SharedPairing.find(in: keychain, credentials: store)), "a Studio Mac", "a team server open: the first paired one")
        try write([revoked, AgentConnection(id: "team", name: "Team")], active: "a")
        XCTAssertEqual(kind(try SharedPairing.find(in: keychain, credentials: store)), "teamOnly")
        try write([revoked], active: "a")
        XCTAssertEqual(kind(try SharedPairing.find(in: keychain, credentials: store)), "unpaired")
    }
}
