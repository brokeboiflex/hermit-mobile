#if canImport(UIKit)
import HappyCore
import HappyIcons
import HappyLayout
import HappyWire
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Settings › Bible, on a computer that keeps one: the person's knowledge
/// base, a git repository the computer keeps in sync. Its own page says
/// where the sync stands (the state, the computer's sentence when it
/// failed, when it last synced, files too large to sync) over the Bible's
/// top folder; a folder opens as the same page for that folder, a
/// Markdown file, a picture or a recording in the artifact viewer
/// (`BibleFileViewController`), and anything else is listed by its name
/// and size. Its add menu saves a new note (`BibleNoteViewController`), a
/// file or photos and videos into the inbox folder, never over a file
/// already there.
///
/// The page draws what `BibleMonitor` hands it and asks nothing itself:
/// the status and the folder change when the computer's event stream says
/// they did.
final class BibleViewController: SettingsPageViewController, UIDocumentPickerDelegate, PHPickerViewControllerDelegate {
    private let session: Session
    /// The folder shown, relative to the Bible folder; `""` is the Bible's
    /// own, the page with its status and the add menu.
    let path: String
    private let monitor: BibleMonitor
    /// What the page shows, as the monitor last said.
    private(set) var bible = Bible()
    private var following: Task<Void, Never>?
    /// Says "5 minutes ago" again as the minutes pass.
    private var clock: Task<Void, Never>?
    /// The time "5 minutes ago" is said against; a test gives its own.
    var now: () -> Date = { Date() }
    /// Files on their way to the inbox, in the order they were picked.
    private(set) var saving: [(id: UUID, name: String)] = []
    private var isRoot: Bool { path.isEmpty }

    private lazy var addItem: UIBarButtonItem = {
        typealias Text = Strings.Bible
        let menu = UIMenu(title: Text.inboxNote, children: [
            UIAction(title: Text.newNote, image: Glyphs.image("create-outline", size: 20)) { [weak self] _ in self?.newNote() },
            UIMenu(options: .displayInline, children: [
                UIAction(title: Text.addFile, image: Glyphs.image("document-outline", size: 20)) { [weak self] _ in self?.chooseFiles() },
                UIAction(title: Text.addPhotos, image: Glyphs.image("images", size: 20)) { [weak self] _ in self?.choosePhotos() },
            ]),
        ])
        let item = UIBarButtonItem(image: .icon(.ionicons("add"), size: 26), menu: menu)
        item.accessibilityLabel = Text.add
        item.accessibilityIdentifier = "bible-add"
        return item
    }()

    init(session: Session, path: String = "") {
        self.session = session
        self.path = path
        monitor = BibleMonitor(client: session.client, store: session.store, path: path)
        super.init(title: path.isEmpty ? Strings.Bible.title : (path as NSString).lastPathComponent)
    }

    deinit {
        following?.cancel()
        clock?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = isRoot ? "bible" : "bible-folder"
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // A cancelled interactive pop can announce another appearance
        // without a disappearance first: one follow, one clock.
        following?.cancel()
        following = Task { [weak self, monitor] in
            for await next in await monitor.follow() {
                guard !Task.isCancelled, let self else { return }
                apply(next)
            }
        }
        clock?.cancel()
        guard isRoot else { return }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                self?.reload()
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Ending the follow tells the monitor to stop following too.
        following?.cancel()
        following = nil
        clock?.cancel()
        clock = nil
    }

    /// The page's one apply point: a change the monitor computed off the
    /// main thread, drawn only when something the page shows differs.
    private func apply(_ next: Bible) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard next != bible else { return }
        bible = next
        navigationItem.rightBarButtonItem = takesFiles ? addItem : nil
        reload()
    }

    /// The Bible's own page, once the computer says it has one and has
    /// made its first copy: a write before then is refused.
    private var takesFiles: Bool {
        guard isRoot, case .ready(let status) = bible.status, bible.folder != .notReady else { return false }
        return status.remote != nil
    }

    private func retry() {
        Task { [monitor] in await monitor.refresh() }
    }

    // MARK: Rows

    override func makeRows() -> [[SettingsRow]] {
        typealias Text = Strings.Bible
        switch bible.status {
        case .loading:
            return [[fact("bible-loading", Text.loading)]]
        case .unavailable:
            var row = fact("bible-unavailable", Text.unavailable)
            row.dimmed = true
            return [[row]]
        case .failed(let words):
            var row = fact("bible-failed", Text.failed)
            if !words.isEmpty { row.subtitle = words; row.subtitleLines = 0 }
            row.action = { [weak self] in self?.retry() }
            return [[row]]
        case .ready(let status):
            guard status.remote != nil else {
                var row = fact("bible-not-set-up", Text.notSetUp)
                row.icon = ("bookmark-outline", .gray)
                row.footer = Text.notSetUpNote
                return [[row]]
            }
            var cards: [[SettingsRow]] = []
            if isRoot { cards.append([statusRow(status)]) }
            if !saving.isEmpty { cards.append(savingRows()) }
            cards.append(folderRows())
            return cards
        }
    }

    /// Where the sync stands: its state, and under it the computer's
    /// sentence when it failed, what an agent is doing while it merges, or
    /// when the copy last matched the repository.
    private func statusRow(_ status: BibleStatus) -> SettingsRow {
        typealias Text = Strings.Bible
        let state = BibleSyncState(status.state)
        var row = fact("bible-status", Text.state(state))
        row.icon = Self.icon(state)
        let synced = status.syncedAt.map { at in
            Text.lastSynced(Strings.UserProfile.ago(DetailFormat.age(since: Double(at), now: now().timeIntervalSince1970 * 1000)).lowercased())
        } ?? Text.neverSynced
        switch state {
        case .failed: row.subtitle = status.error ?? synced
        case .merging: row.subtitle = Text.mergingNote
        case .synced, .syncing, .cloning, .disconnected: row.subtitle = synced
        }
        row.subtitleLines = 0
        if state == .syncing || state == .cloning || state == .merging { row.valueView = Self.spinner() }
        if !status.skipped.isEmpty {
            let names = status.skipped.prefix(3).map { ($0.path as NSString).lastPathComponent }
            row.footer = Text.skipped(names.joined(separator: ", ") + (status.skipped.count > 3 ? ", …" : ""))
        }
        return row
    }

    private static func icon(_ state: BibleSyncState) -> (glyph: String, tile: SettingsRow.Tile) {
        switch state {
        case .synced: ("checkmark-circle-outline", .green)
        case .syncing, .cloning: ("refresh-outline", .blue)
        case .merging: ("git-branch-outline", .purple)
        case .failed: ("alert-circle-outline", .red)
        case .disconnected: ("alert-circle-outline", .gray)
        }
    }

    /// One row a file on its way to the inbox.
    private func savingRows() -> [SettingsRow] {
        saving.map { item in
            var row = fact("bible-saving-\(item.id.uuidString)", item.name)
            row.icon = ("time-outline", .gray)
            row.subtitle = Strings.Bible.saving
            row.valueView = Self.spinner()
            return row
        }
    }

    /// The folder's entries, folders first, in the computer's order.
    private func folderRows() -> [SettingsRow] {
        typealias Text = Strings.Bible
        var rows: [SettingsRow]
        switch bible.folder {
        case .loading:
            rows = [fact("bible-folder-loading", Text.loading)]
        case .notReady:
            var row = fact("bible-not-copied", Text.empty)
            row.dimmed = true
            row.footer = Text.notCopied
            rows = [row]
        case .gone:
            var row = fact("bible-folder-gone", Text.folderGone)
            row.dimmed = true
            rows = [row]
        case .failed(let words):
            var row = fact("bible-folder-failed", Text.folderFailed)
            if !words.isEmpty { row.subtitle = words; row.subtitleLines = 0 }
            row.action = { [weak self] in self?.retry() }
            rows = [row]
        case .ready(let entries, let more):
            if entries.isEmpty {
                var row = fact("bible-empty", Text.empty)
                row.dimmed = true
                rows = [row]
            } else {
                let ordered = entries.filter(\.isFolder) + entries.filter { !$0.isFolder }
                rows = ordered.map { entry in row(entry, in: entries) }
                if more { rows[rows.count - 1].footer = Text.more }
            }
        }
        if isRoot { rows[0].header = Text.files }
        return rows
    }

    private func row(_ entry: BibleTreeEntry, in entries: [BibleTreeEntry]) -> SettingsRow {
        var row = SettingsRow(id: "bible-entry-\(entry.path)", title: entry.name, icon: BibleFiles.icon(entry))
        if entry.isFolder {
            row.action = { [weak self] in self?.openFolder(entry) }
            return row
        }
        row.subtitle = BibleFiles.size(entry.size)
        if BibleFiles.opens(entry) {
            row.action = { [weak self] in self?.openFile(entry, in: entries) }
        } else {
            row.accessory = .none
        }
        return row
    }

    private func fact(_ id: String, _ title: String) -> SettingsRow {
        SettingsRow(id: id, title: title, accessory: .none)
    }

    private static func spinner() -> UIView {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        return spinner
    }

    // MARK: Opening

    func openFolder(_ entry: BibleTreeEntry) {
        navigationController?.pushViewController(BibleViewController(session: session, path: entry.path), animated: true)
    }

    func openFile(_ entry: BibleTreeEntry, in entries: [BibleTreeEntry]) {
        navigationController?.pushViewController(BibleFileViewController(session: session, entry: entry, folder: entries), animated: true)
    }

    // MARK: Adding

    func newNote() {
        navigationController?.pushViewController(BibleNoteViewController(session: session), animated: true)
    }

    private var picking = false

    func chooseFiles() {
        picking = true
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        MainActor.assumeIsolated {
            guard picking else { return }
            picking = false
            save(urls.compactMap { Self.stage($0, name: $0.lastPathComponent, move: true) })
        }
    }

    nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        MainActor.assumeIsolated { picking = false }
    }

    func choosePhotos() {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.selectionLimit = 0
        configuration.selection = .ordered
        // The originals, as they are in the library.
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        let providers = results.map { PickedItem(provider: $0.itemProvider) }
        MainActor.assumeIsolated {
            picker.dismiss(animated: true)
            Task { [weak self] in
                var staged: [(url: URL, name: String)] = []
                for item in providers {
                    if let file = await Self.load(item) { staged.append(file) }
                }
                self?.save(staged)
            }
        }
    }

    private struct PickedItem: @unchecked Sendable { let provider: NSItemProvider }

    /// The picked asset's original file, copied out of the callback it
    /// only lives in: a video as a movie, anything else as its image.
    private nonisolated static func load(_ item: PickedItem) async -> (url: URL, name: String)? {
        let provider = item.provider
        let type = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) ? UTType.movie : UTType.image
        let identifier = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: type) == true } ?? type.identifier
        let suggested = provider.suggestedName
        return await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, _ in
                guard let url else { return continuation.resume(returning: nil) }
                let ext = url.pathExtension
                let name = suggested.map { ext.isEmpty || $0.hasSuffix(".\(ext)") ? $0 : "\($0).\(ext)" } ?? url.lastPathComponent
                continuation.resume(returning: stage(url, name: name, move: false))
            }
        }
    }

    /// Where picked files wait until they are saved, then are removed.
    private nonisolated static var staging: URL { FileManager.default.temporaryDirectory.appendingPathComponent("BibleInbox", isDirectory: true) }

    private nonisolated static func stage(_ url: URL, name: String, move: Bool) -> (url: URL, name: String)? {
        let folder = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let target = folder.appendingPathComponent(BibleInbox.fileName(name))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if move { try FileManager.default.moveItem(at: url, to: target) } else { try FileManager.default.copyItem(at: url, to: target) }
            return (target, target.lastPathComponent)
        } catch {
            return nil
        }
    }

    /// Saves `files` into the inbox one after another, each a row until it
    /// is saved; what wasn't is said once they are all through.
    private func save(_ files: [(url: URL, name: String)]) {
        guard !files.isEmpty else { return }
        let queued = files.map { (id: UUID(), url: $0.url, name: $0.name) }
        saving += queued.map { (id: $0.id, name: $0.name) }
        reload()
        let client = session.client
        let computer = session.computerName
        Task { [weak self] in
            var paths: [String] = []
            var problems: [String] = []
            for file in queued {
                do { paths.append(try await client.saveToBibleInbox(file.name, file: file.url)) }
                catch { problems.append(Self.message(error, name: file.name, computer: computer)) }
                try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
                guard let self else { continue }
                saving.removeAll { $0.id == file.id }
                reload()
            }
            // Said under the bar, as a save from anywhere else is (`BibleSaving`).
            guard let self else { return }
            if problems.isEmpty {
                Haptics.play(.renamed)
                Toasts.show(paths.count == 1 ? Strings.Bible.savedAs((paths[0] as NSString).lastPathComponent) : Strings.Bible.saved, tone: .confirmation, on: self)
            } else {
                Toasts.show(([Strings.Bible.notSavedTitle] + problems).joined(separator: "\n"), tone: .warning, on: self)
            }
        }
    }

    /// What a refused save says to the person: the computer's own words
    /// when it said any; the phone's only for what the phone refused, or
    /// when the computer said nothing or couldn't be reached.
    static func message(_ error: Error, name: String, computer: String) -> String {
        typealias Text = Strings.Bible
        switch BibleInbox.Problem(error) {
        case .tooLarge: return Text.tooLarge(name)
        case .words(let words): return words
        case .forbidden: return Strings.forbidden
        case .notReady: return Text.notReady
        case .revoked, .refused: return Text.refused(computer)
        case .unreachable: return Text.unreachable(computer)
        }
    }
}

/// How the Bible's files are listed and opened on the phone.
enum BibleFiles {
    /// A file's media type, from its extension.
    static func mimeType(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        if ext == "md" || ext == "markdown" { return "text/markdown" }
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    static func kind(_ entry: BibleTreeEntry) -> VaultPreviewKind {
        guard entry.type == "file" else { return .other }
        return VaultPreviewKind(mediaType: mimeType(entry.name), name: entry.name, size: Int(entry.size))
    }

    /// Markdown, pictures and recordings open in the artifact viewer; the
    /// rest are listed by name and size only.
    static func opens(_ entry: BibleTreeEntry) -> Bool {
        switch kind(entry) {
        case .markdown, .image, .video: true
        case .app, .audio, .pdf, .text, .other: false
        }
    }

    static func file(_ entry: BibleTreeEntry) -> AgentWire.ArtifactVersion.File {
        AgentWire.ArtifactVersion.File(path: entry.path, mimeType: mimeType(entry.name), size: Double(entry.size))
    }

    static func icon(_ entry: BibleTreeEntry) -> (glyph: String, tile: SettingsRow.Tile) {
        if entry.isFolder { return ("folder-outline", .blue) }
        switch kind(entry) {
        case .markdown, .text: return ("document-text-outline", .gray)
        case .image: return ("image-outline", .orange)
        case .video: return ("film-outline", .purple)
        case .app, .audio, .pdf, .other: return ("document-outline", .gray)
        }
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
#endif
