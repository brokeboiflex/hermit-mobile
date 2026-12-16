import HappyCore
import UIKit

/// The share extension's principal class (`NSExtensionPrincipalClass`):
/// another app's share sheet opens the picker (`ShareTargetsViewController`)
/// for Save to Bible, a new task, a bot, a task or a recent chat, in a
/// navigation controller of its own so each screen has the standard bar.
final class ShareViewController: UINavigationController {
    override func viewDidLoad() {
        super.viewDidLoad()
        guard viewControllers.isEmpty else { return }
        let session = ShareSession { [weak self] in self?.extensionContext }
        setViewControllers([ShareTargetsViewController(session: session)], animated: false)
    }
}

/// What one share sheet's visit has, for every screen of it: the words,
/// what was shared (copied into `folder`), and the computer the app has
/// open with a client for it. Read once, as the picker opens; ended once,
/// its files and its connection let go.
@MainActor
final class ShareSession {
    let context: () -> NSExtensionContext?
    private(set) var words = ShareWords(catalog: nil)
    private(set) var things: [SharedThing] = []
    private(set) var computer: SharedPairing.Computer?
    private(set) var client: AgentClient?
    /// Where shared files wait until they are sent; removed when it ends.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HappyShare", isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var finished = false

    init(context: @escaping () -> NSExtensionContext?) {
        self.context = context
    }

    /// The words, what was shared and the pairing, all off the main thread.
    func read() async -> SharedPairing.Found {
        let items = context()?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let language = AppLanguage.resolve(preferred: nil, deviceLanguages: Locale.preferredLanguages)
        let catalog = await TranslationCatalog.load(language)
        let found = await Task.detached(priority: .userInitiated) { () -> SharedPairing.Found in
            let keychain = SecurityKeychainBackend()
            return (try? SharedPairing.find(in: keychain, credentials: KeychainAgentConnectionCredentialStore(backend: keychain))) ?? .unpaired
        }.value
        things = await SharedItems.read(items, into: folder)
        words = ShareWords(catalog: catalog)
        if case .computer(let computer) = found {
            self.computer = computer
            client = AgentClient.paired(computer.credentials)
        }
        return found
    }

    func cancel() {
        finish { $0.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)) }
    }

    /// Ends the extension once, its files and its connection let go.
    func finish(_ end: @escaping (NSExtensionContext) -> Void) {
        guard !finished else { return }
        finished = true
        let folder = folder
        let client = client
        Task.detached(priority: .utility) {
            await client?.close()
            try? FileManager.default.removeItem(at: folder)
        }
        if let context = context() { end(context) }
    }
}
