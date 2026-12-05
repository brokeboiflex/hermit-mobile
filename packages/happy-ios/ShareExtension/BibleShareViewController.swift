import HappyCore
import HappyLayout
import UIKit

/// Save to Bible from another app: what was shared goes into the Bible's
/// inbox on the computer the app has open, through that computer's own
/// API (`PUT /v0/bible/file`, `expectedHash: null`, a taken name getting
/// `-2`, `-3`), from here: an extension can't open its app. It reads the
/// pairing the app keeps in its Keychain access group (`SharedPairing`)
/// and asks the computer whether
/// it keeps a Bible as the screen opens, so Save is offered only where it
/// can work. A refusal says the computer's own words (`BibleInbox.Problem`);
/// an iPhone not paired says how to pair it. Frames are
/// `BibleShareLayout`'s; words are the app's (`native.bible.*`) in the
/// iPhone's language.
final class BibleShareViewController: UIViewController {
    private enum Phase {
        /// Reading what was shared and the pairing.
        case reading
        /// Ready to save to `computer`, once it said it keeps a Bible.
        case ready(checked: Bool)
        case saving
        case saved([String])
        /// Nothing can be saved here: the words say why.
        case stopped(String)
        /// The save failed: the words say why, and Save tries again.
        case failed(String)
    }

    private let context: () -> NSExtensionContext?
    private var words = ShareWords(catalog: nil)
    private var phase = Phase.reading
    private var things: [SharedThing] = []
    private var computer: SharedPairing.Computer?
    private var client: AgentClient?
    private var checking: Task<Void, Never>?
    private var saving: Task<Void, Never>?
    /// Where shared files wait until they are saved; removed when the
    /// screen ends.
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BibleShare", isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

    private let scroll = UIScrollView()
    private let destination = UILabel()
    private let card = UIView()
    private var rows: [(name: UILabel, detail: UILabel, separator: UIView)] = []
    private let message = UILabel()
    private let progress = UIProgressView(progressViewStyle: .default)
    private lazy var saveItem = UIBarButtonItem(systemItem: .save, primaryAction: UIAction { [weak self] _ in self?.save() })

    init(context: @escaping () -> NSExtensionContext?) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    deinit {
        checking?.cancel()
        saving?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        view.accessibilityIdentifier = "bible-share"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.cancel() })
        navigationItem.leftBarButtonItem?.accessibilityIdentifier = "bible-share-cancel"
        saveItem.accessibilityIdentifier = "bible-share-save"
        saveItem.isEnabled = false
        navigationItem.rightBarButtonItem = saveItem
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = true
        view.addSubview(scroll)
        destination.font = .preferredFont(forTextStyle: .subheadline)
        destination.textColor = .secondaryLabel
        destination.numberOfLines = 0
        destination.accessibilityIdentifier = "bible-share-destination"
        scroll.addSubview(destination)
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = BibleShareLayout.Metrics.cardRadius
        card.layer.cornerCurve = .continuous
        scroll.addSubview(card)
        message.font = .preferredFont(forTextStyle: .body)
        message.textColor = .label
        message.numberOfLines = 0
        message.accessibilityIdentifier = "bible-share-message"
        scroll.addSubview(message)
        scroll.addSubview(progress)
        start()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.frame = view.bounds
        let safe = view.safeAreaInsets
        let layout = BibleShareLayout(
            size: view.bounds.size, safeArea: LayoutInsets(top: safe.top, left: safe.left, bottom: safe.bottom, right: safe.right),
            destination: destination.isHidden ? nil : Self.measurable(destination),
            rows: rows.map { (Self.measurable($0.name), Self.measurable($0.detail)) },
            message: message.isHidden ? nil : Self.measurable(message), progress: !progress.isHidden,
            hairline: 1 / max(1, traitCollection.displayScale)
        )
        if let frame = layout.destination { destination.frame = frame }
        card.isHidden = layout.card == nil
        if let frame = layout.card { card.frame = frame }
        for (row, placed) in zip(rows, layout.rows) {
            row.name.frame = placed.name
            row.detail.frame = placed.detail
            row.separator.isHidden = placed.separator == nil
            if let frame = placed.separator { row.separator.frame = frame }
        }
        if let frame = layout.message { message.frame = frame }
        if let frame = layout.progress { progress.frame = frame }
        scroll.contentSize = layout.contentSize
    }

    private static func measurable(_ label: UILabel) -> Measurable {
        Measurable { width in label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)) }
    }

    // MARK: Reading

    /// The words, what was shared and the pairing, all off the main thread;
    /// then the computer is asked whether it keeps a Bible.
    private func start() {
        let items = context()?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let folder = folder
        Task { [weak self] in
            let language = AppLanguage.resolve(preferred: nil, deviceLanguages: Locale.preferredLanguages)
            let catalog = await TranslationCatalog.load(language)
            let found = await Task.detached(priority: .userInitiated) { () -> SharedPairing.Found in
                let keychain = SecurityKeychainBackend()
                return (try? SharedPairing.find(in: keychain, credentials: KeychainAgentConnectionCredentialStore(backend: keychain))) ?? .unpaired
            }.value
            let things = await SharedItems.read(items, into: folder)
            guard let self else { return }
            words = ShareWords(catalog: catalog)
            title = words.saveToBible
            self.things = things
            switch found {
            case .unpaired: show(.stopped(words.unpaired))
            case .teamOnly: show(.stopped(words.unavailable))
            case .computer(let computer):
                self.computer = computer
                if things.isEmpty {
                    show(.stopped(words.nothing))
                } else {
                    let client = AgentClient.paired(computer.credentials)
                    self.client = client
                    show(.ready(checked: false))
                    check(client)
                }
            }
        }
    }

    /// Whether the computer keeps a Bible, and whether it is there yet.
    private func check(_ client: AgentClient) {
        checking = Task { [weak self] in
            do {
                guard try await client.servesBible() else { self?.show(.stopped(self?.words.unavailable ?? "")); return }
                let bible = try await client.bible()
                guard let self, !Task.isCancelled else { return }
                if bible.remote == nil { show(.stopped("\(words.notSetUp)\n\(words.notSetUpNote)")); return }
                if case .ready = phase { show(.ready(checked: true)) }
            } catch {
                guard let self, !Task.isCancelled else { return }
                if case .ready = phase { show(.failed(problem(error, name: nil))) }
            }
        }
    }

    // MARK: Saving

    private func save() {
        guard let client, saving == nil else { return }
        if case .stopped = phase { return }
        show(.saving)
        let things = things
        let total = things.reduce(Int64(0)) { total, thing in
            if case .file(_, let size) = thing.content { return total + max(1, size) }
            return total + 1
        }
        let counter = SavingProgress(total: total)
        saving = Task { [weak self] in
            var paths: [String] = []
            do {
                if let checking = self?.checking { await checking.value }
                for thing in things {
                    try Task.checkCancellation()
                    switch thing.content {
                    case .note(let text):
                        paths.append(try await client.saveToBibleInbox(thing.name, content: Data(text.utf8)))
                        counter.finished(1)
                    case .file(let url, let size):
                        paths.append(try await client.saveToBibleInbox(thing.name, file: url) { sent, body in
                            counter.sending(Double(sent) / Double(max(1, body)) * Double(max(1, size)))
                        })
                        counter.finished(max(1, size))
                    }
                    self?.progress.setProgress(counter.fraction, animated: true)
                }
                self?.saved(paths)
            } catch is CancellationError {
                return
            } catch {
                guard let self else { return }
                saving = nil
                show(.failed(problem(error, name: things.dropFirst(paths.count).first?.name)))
            }
        }
        // The bar moves as the bytes go.
        Task { [weak self] in
            while let self, self.saving != nil, case .saving = self.phase {
                self.progress.setProgress(counter.fraction, animated: true)
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    private func saved(_ paths: [String]) {
        show(.saved(paths))
        UIAccessibility.post(notification: .announcement, argument: message.text)
        Task { [weak self] in
            // Long enough to read where it went.
            try? await Task.sleep(for: .seconds(1.6))
            self?.finish { $0.completeRequest(returningItems: nil) }
        }
    }

    private func cancel() {
        saving?.cancel()
        checking?.cancel()
        finish { $0.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)) }
    }

    private var finished = false

    /// Ends the extension once, its files and its connection let go.
    private func finish(_ end: @escaping (NSExtensionContext) -> Void) {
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

    /// What a save that didn't go says: the computer's own words where it
    /// said any (`BibleInbox.Problem`).
    private func problem(_ error: Error, name: String?) -> String {
        let computer = computer?.name ?? ""
        let reason: String = switch BibleInbox.Problem(error) {
        case .tooLarge: words.tooLarge(name ?? "")
        case .words(let said): said
        case .revoked: words.unpaired
        case .forbidden, .refused: words.refused(computer)
        case .notReady: words.notReady
        case .unreachable: words.unreachable(computer)
        }
        return "\(words.notSavedTitle)\n\(reason)"
    }

    // MARK: Showing

    private func show(_ next: Phase) {
        phase = next
        if let computer { destination.text = words.destination(computer.name) }
        if rows.count != things.count { makeRows() }
        switch next {
        case .reading:
            destination.isHidden = true
            message.isHidden = true
            progress.isHidden = true
            saveItem.isEnabled = false
        case .ready:
            destination.isHidden = false
            message.isHidden = true
            progress.isHidden = true
            saveItem.isEnabled = true
        case .saving:
            destination.isHidden = false
            message.text = words.saving
            message.textColor = .label
            message.isHidden = false
            progress.isHidden = false
            progress.setProgress(0, animated: false)
            saveItem.isEnabled = false
        case .saved(let paths):
            message.text = paths.count == 1 ? words.savedAs((paths[0] as NSString).lastPathComponent) : words.saved
            message.textColor = .label
            message.isHidden = false
            progress.isHidden = true
            saveItem.isEnabled = false
        case .stopped(let text):
            destination.isHidden = computer == nil || things.isEmpty
            message.text = text
            message.textColor = .label
            message.isHidden = false
            progress.isHidden = true
            saveItem.isEnabled = false
        case .failed(let text):
            destination.isHidden = false
            message.text = text
            message.textColor = .systemRed
            message.isHidden = false
            progress.isHidden = true
            saveItem.isEnabled = true
        }
        view.setNeedsLayout()
    }

    private func makeRows() {
        for row in rows {
            row.name.removeFromSuperview()
            row.detail.removeFromSuperview()
            row.separator.removeFromSuperview()
        }
        rows = things.map { thing in
            let name = UILabel()
            name.font = .preferredFont(forTextStyle: .body)
            name.textColor = .label
            name.numberOfLines = 0
            name.text = thing.name
            name.accessibilityIdentifier = "bible-share-item"
            let detail = UILabel()
            detail.font = .preferredFont(forTextStyle: .footnote)
            detail.textColor = .secondaryLabel
            detail.numberOfLines = 0
            detail.text = switch thing.content {
            case .note: words.note
            case .file(_, let size): MediaSizeText.size(Int(size))
            }
            let separator = UIView()
            separator.backgroundColor = .separator
            scroll.addSubview(name)
            scroll.addSubview(detail)
            scroll.addSubview(separator)
            return (name, detail, separator)
        }
    }
}

/// How much of a save has gone, from the upload's own count, read by the
/// screen's bar on the main thread.
private final class SavingProgress: @unchecked Sendable {
    private let lock = NSLock()
    private let total: Double
    private var done: Double = 0
    private var current: Double = 0

    init(total: Int64) { self.total = Double(max(1, total)) }

    func sending(_ sent: Double) { lock.withLock { current = sent } }

    func finished(_ size: Int64) {
        lock.withLock {
            done += Double(size)
            current = 0
        }
    }

    var fraction: Float { lock.withLock { Float(min(1, (done + current) / total)) } }
}
