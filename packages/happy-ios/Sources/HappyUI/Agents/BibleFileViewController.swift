#if canImport(UIKit)
import HappyCore
import HappyLayout
import HappyWire
import UIKit

/// One of the Bible's files, as the artifact viewer shows a vault's
/// (`ArtifactViewController.Vault`): Markdown in the conversation's
/// renderer, its pictures from its own folder; a picture or a recording
/// as itself. Its bytes are read through `GET /v0/bible/file`.
///
/// It follows the folder the file is in (`BibleMonitor`): a file changed
/// on any computer shows again as it is now, and one moved or deleted says
/// so. Nothing here polls.
final class BibleFileViewController: UIViewController {
    private let session: Session
    private(set) var entry: BibleTreeEntry
    /// The folder's entries, as last listed: a Markdown file's pictures
    /// and links resolve among them.
    private var folder: [BibleTreeEntry]
    private let monitor: BibleMonitor
    private var following: Task<Void, Never>?
    private var child: UIViewController?
    private let message = UILabel()

    init(session: Session, entry: BibleTreeEntry, folder: [BibleTreeEntry]) {
        self.session = session
        self.entry = entry
        self.folder = folder
        monitor = BibleMonitor(client: session.client, store: session.store, path: (entry.path as NSString).deletingLastPathComponent)
        super.init(nibName: nil, bundle: nil)
        title = entry.name
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    deinit { following?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(Palette.surface)
        view.accessibilityIdentifier = "bible-file"
        message.font = Fonts.ui(.regular, size: 15)
        message.textColor = UIColor(Palette.rowText)
        message.textAlignment = .center
        message.numberOfLines = 0
        message.accessibilityIdentifier = "bible-file-message"
        view.addSubview(message)
        show(viewer())
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        following?.cancel()
        following = Task { [weak self, monitor] in
            for await next in await monitor.follow() {
                guard !Task.isCancelled, let self else { return }
                apply(next.folder)
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        following?.cancel()
        following = nil
    }

    /// The folder as the computer lists it now: the file shown again when
    /// its bytes changed, and its absence said.
    private func apply(_ listed: Bible.Folder) {
        dispatchPrecondition(condition: .onQueue(.main))
        switch listed {
        case .ready(let entries, _):
            guard let next = entries.first(where: { $0.path == entry.path && !$0.isFolder }) else { return gone() }
            let changed = next.modified != entry.modified || next.size != entry.size || child == nil
            entry = next
            folder = entries
            if changed { show(viewer()) }
        case .gone:
            gone()
        case .loading, .notReady, .failed:
            // What is shown stays.
            break
        }
    }

    /// The file in the artifact viewer, as one file of a version whose
    /// files are its folder's (a picture or a recording: itself alone, so
    /// it isn't one of a series).
    private func viewer() -> UIViewController {
        let file = BibleFiles.file(entry)
        let markdown = BibleFiles.kind(entry) == .markdown
        let files = markdown ? folder.filter { $0.type == "file" }.map(BibleFiles.file) : [file]
        // The library keeps what it read by this name: a change to any of
        // the files names them anew.
        let stamp = markdown ? folder.map(\.modified).max() ?? entry.modified : entry.modified
        let client = session.client
        // The route answers with the whole file, as a server that ignores
        // ranges does.
        let read = ArtifactMedia.Files(resource: "bible/\(session.accountID)/\(stamp)") { path, _ in
            let content = try await client.bibleFile(path).content
            return HTTP1Response(status: 200, body: content)
        }
        let id = "bible:\(entry.path)"
        let version = AgentWire.ArtifactVersion(artifactId: id, number: 1, title: entry.name, entry: file, files: files.contains(file) ? files : files + [file])
        return ArtifactViewController(session: session, vault: .init(surfaceId: BibleMonitor.workspaceId, entryId: id, version: version, files: read, app: false))
    }

    private func gone() {
        removeChild()
        message.text = Strings.Bible.fileGone
        view.setNeedsLayout()
    }

    private func show(_ controller: UIViewController) {
        removeChild()
        message.text = nil
        addChild(controller)
        view.addSubview(controller.view)
        controller.didMove(toParent: self)
        child = controller
        view.setNeedsLayout()
    }

    private func removeChild() {
        guard let child else { return }
        child.willMove(toParent: nil)
        child.view.removeFromSuperview()
        child.removeFromParent()
        self.child = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        child?.view.frame = view.bounds
        let layout = BibleFileLayout(size: view.bounds.size, safeArea: LayoutInsets(view.safeAreaInsets), message: message.text == nil ? nil : message.measurable)
        message.setLayoutFrame(layout.message)
    }
}
#endif
