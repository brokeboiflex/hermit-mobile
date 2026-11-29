#if canImport(UIKit) && (DEBUG || HAPPY_FIXTURES)
import Foundation
@testable import HappyCore
@testable import HappyUI
import HappyWire
import UIKit

private struct ThisDeviceHTTP: HTTPTransport {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw URLError(.notConnectedToInternet) }
}

private struct ThisDeviceSockets: WebSocketConnector {
    func connect(to url: URL) async throws -> WebSocketConnection { throw URLError(.notConnectedToInternet) }
}

/// A Keychain in memory, for this harness alone: an unsigned simulator
/// build has no Keychain to use (`SecItemAdd` answers -34018).
private final class MemoryKeychain: AccountKeychainBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [KeychainItemQuery: Data] = [:]

    func copyData(_ query: KeychainItemQuery) throws -> Data? { lock.withLock { items[query] } }

    func add(_ query: KeychainItemQuery, data: Data, accessibility: KeychainAccessibility) throws -> KeychainAddResult {
        lock.withLock {
            guard items[query] == nil else { return .duplicate }
            items[query] = data
            return .added
        }
    }

    func update(_ query: KeychainItemQuery, data: Data) throws { lock.withLock { items[query] = data } }
    func delete(_ query: KeychainItemQuery) { lock.withLock { items[query] = nil } }
    func accounts(service: String) throws -> [String] { lock.withLock { items.keys.filter { $0.service == service }.map { String(decoding: $0.account, as: UTF8.self) } } }
    func removeAccount(_ query: KeychainItemQuery) throws { delete(query) }
}

/// The whole app with the agent that runs on this device
/// (`-screen thisDevice`): the app's own coordinator and screens from the
/// first one, and the real `PhoneAgent` behind them, its model service
/// reached over the network as in the app (a test points it at a scripted
/// server on the Mac's loopback). Only what a harness can't have is
/// replaced: accounts and keys are kept in memory instead of the Keychain,
/// and nothing is kept on disk but the workspace, in a temporary folder.
/// `HAPPY_PHONE_AGENT_LOG=<file>` logs each request the agent answers.
@MainActor
final class ThisDeviceHarness {
    private let coordinator: AppCoordinator
    private let controller: AccountController

    init(window: UIWindow) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("this-device-\(UUID().uuidString)", isDirectory: true)
        let agent = PhoneAgent(name: Strings.ThisDevice.name(pad: UIDevice.current.userInterfaceIdiom == .pad), appVersion: "this-device-harness",
                               directory: folder.appendingPathComponent("store", isDirectory: true), backend: MemoryKeychain(),
                               workspace: PhoneWorkspace(root: folder.appendingPathComponent("Workspace", isDirectory: true)))
        controller = AccountController(
            serverConfig: ServerConfig(storage: InMemoryKeyValueStore()), clientID: "ios/this-device-harness",
            credentialStore: InMemoryCredentialStore(), storeDirectory: folder.appendingPathComponent("accounts", isDirectory: true),
            agentConnectionCredentialStore: InMemoryAgentConnectionCredentialStore(), phoneAgent: agent,
            rnServerImport: { .confirmed(ServerConfig.defaultServerURL) }, transport: ThisDeviceHTTP(), connector: ThisDeviceSockets()
        )
        let context = AppContext(account: controller, variant: .development, version: "this-device-harness")
        coordinator = AppCoordinator(window: window, context: context)
        coordinator.start()
    }
}
#endif
