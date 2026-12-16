import HappyCore
import HappyLayout
import HappyWire
import UIKit
import UniformTypeIdentifiers

/// What another app shared, sent where the picker chose
/// (`ShareTargetsViewController`), from here: an extension can't open its
/// app.
///
/// Save to Bible puts it in the Bible's inbox on the computer the app has
/// open, through that computer's own API (`PUT /v0/bible/file`,
/// `expectedHash: null`, a taken name getting `-2`, `-3`), after asking
/// whether it keeps a Bible, so Save is offered only where it can work.
///
/// To a bot, a task or a chat, or a new task (made first, `POST
/// /v0/tasks`), it is one message (`AgentClient.share`): the files as its
/// attachments, and a page's address or shared words as its text, in the
/// message's field where the person can say more. The same message ID and
/// task names go on every try, so a retry never sends or makes twice.
///
/// A refusal says the computer's own words (`BibleInbox.Problem`). Frames
/// are `ShareLayout`'s; words are the app's (`native.bible.*`,
/// `native.share.*`) in the iPhone's language.
final class ShareSendViewController: UIViewController, UITextViewDelegate {
    enum Destination {
        case bible
        case conversation(ShareTarget, settings: [String: JSONValue])
        case newTask(settings: [String: JSONValue])
    }

    private enum Phase {
        /// Ready to go, once checked where it goes.
        case ready(checked: Bool)
        case sending
        case sent([String])
        /// Nothing can be sent here: the words say why.
        case stopped(String)
        /// It failed: the words say why, and the button tries again.
        case failed(String)
    }

    private let session: ShareSession
    private let destination: Destination
    private var words: ShareWords { session.words }
    private var phase = Phase.ready(checked: false)
    /// What the card lists: everything for the Bible, the files for a
    /// conversation, whose message says the rest.
    private let things: [SharedThing]
    private var checking: Task<Void, Never>?
    private var sending: Task<Void, Never>?
    private let messageId = ClientID.make()
    private let identity = Identity.make()
    private let mutationId = ClientID.make()
    /// The new task's conversation once the computer has made it.
    private var madeAgentId: String?

    private let scroll = UIScrollView()
    private let destinationLabel = UILabel()
    private let field = UITextView()
    private let placeholder = UILabel()
    private let card = UIView()
    private var rows: [(name: UILabel, detail: UILabel, separator: UIView)] = []
    private let message = UILabel()
    private let progress = UIProgressView(progressViewStyle: .default)
    private lazy var sendItem: UIBarButtonItem = {
        let action = UIAction { [weak self] _ in self?.send() }
        guard case .bible = destination else { return UIBarButtonItem(title: words.send, primaryAction: action) }
        return UIBarButtonItem(systemItem: .save, primaryAction: action)
    }()

    init(session: ShareSession, destination: Destination) {
        self.session = session
        self.destination = destination
        if case .bible = destination {
            things = session.things
        } else {
            things = session.things.filter { if case .file = $0.content { true } else { false } }
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    deinit {
        checking?.cancel()
        sending?.cancel()
    }

    /// What this screen's elements are called: the Bible's as they always were.
    private var prefix: String {
        if case .bible = destination { "bible-share" } else { "chat-share" }
    }

    private var isBible: Bool {
        if case .bible = destination { true } else { false }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        view.accessibilityIdentifier = prefix
        sendItem.accessibilityIdentifier = "\(prefix)-save"
        navigationItem.rightBarButtonItem = sendItem
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        destinationLabel.font = .preferredFont(forTextStyle: .subheadline)
        destinationLabel.textColor = .secondaryLabel
        destinationLabel.numberOfLines = 0
        destinationLabel.accessibilityIdentifier = "\(prefix)-destination"
        scroll.addSubview(destinationLabel)
        if !isBible {
            field.font = .preferredFont(forTextStyle: .body)
            field.adjustsFontForContentSizeCategory = true
            field.backgroundColor = .secondarySystemGroupedBackground
            field.layer.cornerRadius = ShareLayout.Metrics.cardRadius
            field.layer.cornerCurve = .continuous
            let padding = ShareLayout.Metrics.fieldPadding
            field.textContainerInset = UIEdgeInsets(top: padding, left: padding, bottom: padding, right: padding)
            field.textContainer.lineFragmentPadding = 0
            field.delegate = self
            field.accessibilityIdentifier = "\(prefix)-field"
            field.text = session.things.compactMap(\.words).joined(separator: "\n\n")
            scroll.addSubview(field)
            placeholder.font = .preferredFont(forTextStyle: .body)
            placeholder.textColor = .placeholderText
            placeholder.numberOfLines = 0
            placeholder.text = words.messagePlaceholder
            scroll.addSubview(placeholder)
        }
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = ShareLayout.Metrics.cardRadius
        card.layer.cornerCurve = .continuous
        scroll.addSubview(card)
        message.font = .preferredFont(forTextStyle: .body)
        message.textColor = .label
        message.numberOfLines = 0
        message.accessibilityIdentifier = "\(prefix)-message"
        scroll.addSubview(message)
        scroll.addSubview(progress)
        makeRows()
        let computer = session.computer?.name ?? ""
        switch destination {
        case .bible:
            title = words.saveToBible
            destinationLabel.text = words.destination(computer)
            show(.ready(checked: false))
            if let client = session.client { check(client) }
        case .conversation(let target, _):
            title = target.name ?? words.untitled
            destinationLabel.text = words.toChat(target.name ?? words.untitled, computer: computer)
            show(.ready(checked: true))
        case .newTask:
            title = words.newTask
            destinationLabel.text = words.toNewTask(computer)
            show(.ready(checked: true))
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !isBible, case .ready = phase { field.becomeFirstResponder() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.frame = view.bounds
        let safe = view.safeAreaInsets
        let field = field
        let layout = ShareLayout(
            size: view.bounds.size, safeArea: LayoutInsets(top: safe.top, left: safe.left, bottom: safe.bottom, right: safe.right),
            destination: Self.measurable(destinationLabel),
            field: isBible ? nil : Measurable { width in field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)) },
            placeholder: isBible || !field.text.isEmpty ? nil : Self.measurable(placeholder),
            rows: rows.map { (Self.measurable($0.name), Self.measurable($0.detail)) },
            message: message.isHidden ? nil : Self.measurable(message), progress: !progress.isHidden,
            hairline: 1 / max(1, traitCollection.displayScale)
        )
        if let frame = layout.destination { destinationLabel.frame = frame }
        if let frame = layout.field { field.frame = frame }
        placeholder.isHidden = layout.placeholder == nil
        if let frame = layout.placeholder { placeholder.frame = frame }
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

    func textViewDidChange(_ textView: UITextView) {
        if case .ready = phase { sendItem.isEnabled = canSend }
        view.setNeedsLayout()
    }

    /// A message needs words or a file; the Bible, something shared.
    private var canSend: Bool {
        isBible ? !things.isEmpty : !things.isEmpty || !text.isEmpty
    }

    private var text: String { field.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: Checking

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

    // MARK: Sending

    private func send() {
        guard let client = session.client, sending == nil else { return }
        if case .stopped = phase { return }
        field.resignFirstResponder()
        field.isEditable = false
        show(.sending)
        let counter = SendingProgress(total: things.reduce(Int64(0)) { total, thing in
            if case .file(_, let size) = thing.content { return total + max(1, size) }
            return total + 1
        })
        sending = Task { [weak self] in
            do {
                guard let sent = try await self?.go(client, counter: counter) else { return }
                self?.sent(sent)
            } catch is CancellationError {
                return
            } catch {
                guard let self else { return }
                sending = nil
                field.isEditable = true
                show(.failed(problem(error, name: counter.current)))
            }
        }
        // The bar moves as the bytes go.
        Task { [weak self] in
            while let self, self.sending != nil, case .sending = self.phase {
                self.progress.setProgress(counter.fraction, animated: true)
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    /// Where it goes, it goes: the Bible's paths it took, none for a message.
    private func go(_ client: AgentClient, counter: SendingProgress) async throws -> [String] {
        switch destination {
        case .bible:
            return try await Self.save(things, to: client, counter: counter, waitingFor: checking)
        case .conversation(let target, let settings):
            return try await share(to: target.agentId, settings: settings, client: client, counter: counter)
        case .newTask(let settings):
            return try await share(to: try await made(client), settings: settings, client: client, counter: counter)
        }
    }

    /// Each thing into the Bible's inbox, in turn: the paths it took.
    private static func save(_ things: [SharedThing], to client: AgentClient, counter: SendingProgress, waitingFor checking: Task<Void, Never>?) async throws -> [String] {
        var paths: [String] = []
        if let checking { await checking.value }
        for thing in things {
            try Task.checkCancellation()
            counter.naming(thing.name)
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
        }
        return paths
    }

    /// The new task, made once under this screen's names: asked again
    /// after a failure, the same names answer the same task.
    private func made(_ client: AgentClient) async throws -> String {
        if let madeAgentId { return madeAgentId }
        let agentId = try await client.createTask(identity, mutationId: mutationId)
        madeAgentId = agentId
        return agentId
    }

    /// The files and the field's words to `agentId` as one message.
    private func share(to agentId: String, settings: [String: JSONValue], client: AgentClient, counter: SendingProgress) async throws -> [String] {
        var files: [QueuedFile] = []
        for (index, thing) in things.enumerated() {
            guard case .file(let url, let size) = thing.content else { continue }
            guard size <= AttachmentRules.maxFileBytes else {
                counter.naming(thing.name)
                throw BibleInbox.Refusal.tooLarge
            }
            let name = AttachmentRules.safeName(thing.name)
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            files.append(QueuedFile(fileURL: url, name: name, mimeType: type, size: Int(size), path: ".happy-uploads/\(messageId)/\(index)-\(name)"))
        }
        let board = UploadProgressBoard()
        let messageId = messageId
        let watching = Task {
            while !Task.isCancelled {
                for (index, file) in files.enumerated() {
                    let share: Double = switch board.phase(UploadProgressBoard.fileKey(messageId, index)) {
                    case .done: 1
                    case .uploading(let share): share
                    default: 0
                    }
                    counter.part(index, Double(file.size) * share)
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        defer { watching.cancel() }
        try await client.share(to: agentId, id: messageId, text: text, files: files, settings: settings, board: board)
        return []
    }

    private func sent(_ paths: [String]) {
        show(.sent(paths))
        UIAccessibility.post(notification: .announcement, argument: message.text)
        Task { [weak self] in
            // Long enough to read where it went.
            try? await Task.sleep(for: .seconds(1.6))
            self?.session.finish { $0.completeRequest(returningItems: nil) }
        }
    }

    /// What a send that didn't go says: the computer's own words where it
    /// said any (`BibleInbox.Problem`).
    private func problem(_ error: Error, name: String?) -> String {
        let computer = session.computer?.name ?? ""
        let reason: String = switch BibleInbox.Problem(error) {
        case .tooLarge: isBible ? words.tooLarge(name ?? "") : words.tooLargeToSend(name ?? "")
        case .words(let said): said
        case .revoked: words.unpaired
        case .forbidden, .refused: isBible ? words.refused(computer) : words.refusedSend(computer)
        case .notReady: isBible ? words.notReady : words.refusedSend(computer)
        case .unreachable: words.unreachable(computer)
        }
        return "\(isBible ? words.notSavedTitle : words.notSentTitle)\n\(reason)"
    }

    // MARK: Showing

    private func show(_ next: Phase) {
        phase = next
        switch next {
        case .ready:
            message.isHidden = true
            progress.isHidden = true
            sendItem.isEnabled = canSend
        case .sending:
            message.text = isBible ? words.saving : words.sending
            message.textColor = .label
            message.isHidden = false
            progress.isHidden = false
            progress.setProgress(0, animated: false)
            sendItem.isEnabled = false
        case .sent(let paths):
            if isBible {
                message.text = paths.count == 1 ? words.savedAs((paths[0] as NSString).lastPathComponent) : words.saved
            } else {
                message.text = words.sent
            }
            message.textColor = .label
            message.isHidden = false
            progress.isHidden = true
            sendItem.isEnabled = false
        case .stopped(let text):
            message.text = text
            message.textColor = .label
            message.isHidden = false
            progress.isHidden = true
            sendItem.isEnabled = false
        case .failed(let text):
            message.text = text
            message.textColor = .systemRed
            message.isHidden = false
            progress.isHidden = true
            sendItem.isEnabled = true
        }
        view.setNeedsLayout()
    }

    private func makeRows() {
        rows = things.map { thing in
            let name = UILabel()
            name.font = .preferredFont(forTextStyle: .body)
            name.textColor = .label
            name.numberOfLines = 0
            name.text = thing.name
            name.accessibilityIdentifier = "\(prefix)-item"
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

/// How much of a send has gone, from the upload's own count, read by the
/// screen's bar on the main thread; and the name of the thing going, for
/// what a failure says.
private final class SendingProgress: @unchecked Sendable {
    private let lock = NSLock()
    private let total: Double
    private var done: Double = 0
    private var currentShare: Double = 0
    private var parts: [Int: Double] = [:]
    private var name: String?

    init(total: Int64) { self.total = Double(max(1, total)) }

    func naming(_ name: String) { lock.withLock { self.name = name } }
    var current: String? { lock.withLock { name } }

    func sending(_ sent: Double) { lock.withLock { currentShare = sent } }

    func finished(_ size: Int64) {
        lock.withLock {
            done += Double(size)
            currentShare = 0
        }
    }

    /// Of a message's files, how many bytes of the `index`th are there.
    func part(_ index: Int, _ sent: Double) { lock.withLock { parts[index] = sent } }

    var fraction: Float {
        lock.withLock { Float(min(1, (done + currentShare + parts.values.reduce(0, +)) / total)) }
    }
}
