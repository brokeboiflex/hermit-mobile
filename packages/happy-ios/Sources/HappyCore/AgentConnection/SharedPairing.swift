import Foundation

/// The pairing as the share extension reads it (Save to Bible from another
/// app). Everything it needs is in the app's own Keychain access group, its
/// application identifier, which the extension names in its
/// `keychain-access-groups`: each computer's credentials, where they have
/// always been (`KeychainAgentConnectionCredentialStore`), and a copy of the
/// app's registry without pictures or status, which the app writes there
/// whenever it changes (`AgentConnectionStorage`). The extension only reads
/// them: pairing, renaming and removing stay the app's.
public enum SharedPairing {
    /// The registry's copy: one generic password in the app's default group.
    public static let service = "happy-ios:direct-registry"
    static let query = KeychainItemQuery(service: service, account: Data("registry".utf8), generic: Data("registry".utf8))

    /// A computer this iPhone is paired with, ready to be asked.
    public struct Computer: Sendable {
        public let id: String
        /// As the person named it, or as the computer calls itself.
        public let name: String
        public let credentials: AgentConnectionCredentials
    }

    /// Where the pairing stands, as the extension finds it.
    public enum Found: Sendable {
        /// The computer the app has open, or its first other pairing.
        case computer(Computer)
        /// Nothing paired with a code, or only pairings since revoked.
        case unpaired
        /// Only team servers, signed in to rather than paired: they keep no
        /// Bible (API.md, "Bible": a team deployment omits it).
        case teamOnly
    }

    /// What the extension is told of `registry`: its computers' IDs, names
    /// and whether they were revoked, and the open one.
    static func encode(_ registry: AgentConnectionStorage.Registry) throws -> Data {
        var told = AgentConnectionStorage.Registry(accounts: [], activeID: registry.activeID)
        for account in registry.accounts {
            var shown = AgentConnection(id: account.id, name: account.name, addedAt: account.addedAt)
            shown.revoked = account.revoked
            shown.server = account.server
            told.accounts.append(shown)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(told)
    }

    /// Writes the copy, over the one there; readable after the first unlock
    /// and never leaving this device, as a server's refresh token is kept.
    static func write(_ data: Data, to backend: any KeychainBackend) throws {
        if try backend.add(query, data: data, accessibility: .afterFirstUnlockThisDeviceOnly) == .duplicate {
            try backend.update(query, data: data, accessibility: .afterFirstUnlockThisDeviceOnly)
        }
    }

    /// Reads the registry's copy and the credentials. The computer the app
    /// has open wins; else the first paired one, in the registry's order.
    /// Before the app has written a copy (an upgrade not opened since), the
    /// first paired credential, under the name a computer has until it
    /// says its own. Throws only what the Keychain throws.
    public static func find(in backend: any KeychainBackend, credentials store: any AgentConnectionCredentialStore) throws -> Found {
        let credentials = try store.all()
        guard let data = try backend.copyData(query),
              let registry = try? JSONDecoder().decode(AgentConnectionStorage.Registry.self, from: data) else {
            guard let id = credentials.keys.sorted().first(where: { credentials[$0]?.signIn == nil }), let value = credentials[id] else {
                return credentials.isEmpty ? .unpaired : .teamOnly
            }
            return .computer(Computer(id: id, name: AgentName.fallback, credentials: value))
        }
        let live = registry.accounts.filter { !$0.revoked && credentials[$0.id] != nil }
        let paired = live.filter { credentials[$0.id]?.signIn == nil }
        let open = paired.first { $0.id == registry.activeID } ?? paired.first
        guard let open, let value = credentials[open.id] else { return live.isEmpty ? .unpaired : .teamOnly }
        return .computer(Computer(id: open.id, name: open.name, credentials: value))
    }
}

extension AgentClient {
    /// A client to a paired computer, over its own way there (its Tailcat
    /// address or its HTTPS address), with its device token: what the
    /// share extension saves through. The app's own clients come from
    /// `AgentConnections`, which also meters and signs them in.
    public static func paired(_ credentials: AgentConnectionCredentials) -> AgentClient {
        AgentClient(transport: AgentHTTPTransport(address: credentials.address, port: credentials.port, publicUrl: credentials.publicUrl,
                                                  tailcatAvailable: credentials.tailcatAvailable != false),
                    token: credentials.deviceToken)
    }
}
