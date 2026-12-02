#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

/// The New Project sheet (Hermit), which home's Projects "+" opens: in a
/// sheet with its own bar, three ways to a project on the computer.
///
/// - Choose a Folder: the computer's folders, from the person's home
///   there (`GET /v0/folders`), one page a folder; Use This Folder makes
///   it a project (`POST /v0/projects`). A folder that is a project
///   already says so and opens as that project.
/// - New Folder: the same folders, and New Folder Here names one that is
///   made in the folder shown and becomes a project
///   (`POST /v0/projects` with `create`).
/// - Clone from GitHub: `owner/name`, cloned by the computer
///   (`POST /v0/projects/clone`).
///
/// Whatever it made shows on home through home's own sync; the sheet
/// ends on the project, offering to start a chat in it. A refusal says
/// the computer's own words. A computer whose agent can't list its
/// folders keeps Clone alone.
@MainActor
enum ProjectAdding {
    /// `startChat` runs once the sheet has gone, for the project the
    /// person asked to start a chat in.
    static func present(session: Session, from host: UIViewController, startChat: @escaping (AddedProject) -> Void) {
        let flow = ProjectFlow(session: session, startChat: startChat)
        let navigation = UINavigationController(rootViewController: ProjectWaysViewController(flow: flow))
        AppCoordinator.applyAppearance(to: navigation.navigationBar)
        flow.navigation = navigation
        host.present(navigation, animated: true)
    }
}

/// What the sheet's pages share: the computer, how the sheet ends, and how
/// a refusal is said.
@MainActor
final class ProjectFlow {
    let session: Session
    private let startChat: (AddedProject) -> Void
    weak var navigation: UINavigationController?
    /// The computer's agent lists its folders: nil until asked.
    var listsFolders: Bool?

    init(session: Session, startChat: @escaping (AddedProject) -> Void) {
        self.session = session
        self.startChat = startChat
    }

    var client: AgentClient { session.client }

    /// The sheet goes; with a project, a chat starts in it once it has.
    func finish(startingChatIn project: AddedProject? = nil) {
        let start = startChat
        navigation?.dismiss(animated: true) { if let project { start(project) } }
    }

    func push(_ page: UIViewController) {
        navigation?.pushViewController(page, animated: true)
    }

    /// The computer's folders from its home, for `purpose`.
    func browse(_ purpose: ProjectFolderViewController.Purpose) {
        push(ProjectFolderViewController(flow: self, purpose: purpose, path: nil, cameFrom: nil))
    }

    /// The project made or found, and a chat to start in it.
    func done(_ project: AddedProject, _ kind: ProjectDoneViewController.Kind) {
        push(ProjectDoneViewController(flow: self, project: project, kind: kind))
    }

    /// The project folder `entry` already is, named as home names it.
    func existing(_ entry: FolderListing.Entry, projectId: String) -> AddedProject {
        let row = session.home.allRows.first { $0.targetKind == "project" && $0.workspaceId == projectId }
        return AddedProject(id: projectId, name: row?.label ?? entry.name, path: entry.path)
    }

    /// A refusal or a failure, in the computer's own words when it said any.
    func refused(_ error: Error, on page: UIViewController) {
        let words = Store.describe(error)
        let alert = UIAlertController(title: Strings.Projects.failedTitle, message: words.isEmpty ? Strings.Projects.noAnswer : words, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default))
        page.present(alert, animated: true)
    }

    static func spinner() -> UIView {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        return spinner
    }
}

// MARK: - The ways

/// The sheet's first page: the three ways, the computer's name over them.
final class ProjectWaysViewController: SettingsPageViewController {
    private let flow: ProjectFlow
    private var asking: Task<Void, Never>?

    init(flow: ProjectFlow) {
        self.flow = flow
        super.init(title: Strings.Projects.newProject)
    }

    deinit { asking?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "new-project"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.flow.finish() })
        askListsFolders()
    }

    /// Whether the computer's agent lists its folders: one that answers
    /// the listing of home with anything but its folders is too old to.
    /// No answer at all says nothing; the folders' page says that.
    private func askListsFolders() {
        guard flow.listsFolders == nil else { return }
        asking = Task { [weak self, client = flow.client] in
            do {
                _ = try await client.folders(in: nil)
                self?.flow.listsFolders = true
            } catch AgentClientError.status {
                self?.flow.listsFolders = false
            } catch {
                return
            }
            self?.reload()
        }
    }

    override func makeRows() -> [[SettingsRow]] {
        typealias Text = Strings.Projects
        let unavailable = flow.listsFolders == false
        var choose = SettingsRow(id: "project-choose", title: Text.chooseFolder, icon: ("folder-open-outline", .blue))
        choose.subtitle = Text.chooseFolderNote
        choose.subtitleLines = 0
        choose.header = Text.on(flow.session.computerName)
        var create = SettingsRow(id: "project-new-folder", title: Text.newFolder, icon: ("add", .green))
        create.subtitle = Text.newFolderNote
        create.subtitleLines = 0
        if unavailable {
            choose.dimmed = true
            choose.accessory = .none
            choose.hint = Text.foldersUnavailable
            create.dimmed = true
            create.accessory = .none
            create.hint = Text.foldersUnavailable
            create.footer = Text.foldersUnavailable
        } else {
            choose.action = { [weak self] in self?.flow.browse(.choose) }
            create.action = { [weak self] in self?.flow.browse(.create) }
        }
        var clone = SettingsRow(id: "project-clone", title: Text.clone, icon: ("logo-github", .gray))
        clone.subtitle = Text.cloneNote
        clone.subtitleLines = 0
        clone.action = { [weak self] in
            guard let self else { return }
            flow.push(ProjectNameViewController(flow: flow, purpose: .clone))
        }
        return [[choose, create], [clone]]
    }
}

// MARK: - A folder

/// One folder on the computer and the folders in it. Use This Folder
/// (choosing) or New Folder Here (making one) heads it; each folder in it
/// opens its own page, and one that is a project already opens as that
/// project. Back goes where the person came from; the enclosing folder is
/// a row of its own where Back doesn't lead there.
final class ProjectFolderViewController: SettingsPageViewController {
    enum Purpose {
        case choose
        case create
    }

    private enum State {
        case loading
        /// The computer's words, when it said any.
        case failed(String?)
        case listed(FolderListing)
    }

    private let flow: ProjectFlow
    let purpose: Purpose
    /// Nil: the person's home on the computer.
    private let path: String?
    /// The folder of the page this one was opened from.
    private let cameFrom: String?
    private var state = State.loading
    private var listing: Task<Void, Never>?
    /// Making the folder a project, on its way.
    private var working = false

    init(flow: ProjectFlow, purpose: Purpose, path: String?, cameFrom: String?) {
        self.flow = flow
        self.purpose = purpose
        self.path = path
        self.cameFrom = cameFrom
        super.init(title: path.map { ($0 as NSString).lastPathComponent } ?? Strings.Projects.folders)
    }

    deinit { listing?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "project-folders"
        list()
    }

    private func list() {
        state = .loading
        reload()
        listing?.cancel()
        listing = Task { [weak self, client = flow.client, path] in
            do {
                let folders = try await client.folders(in: path)
                guard !Task.isCancelled else { return }
                self?.show(.listed(folders))
            } catch {
                guard !Task.isCancelled else { return }
                let words = Store.describe(error)
                self?.show(.failed(words.isEmpty ? nil : words))
            }
        }
    }

    private func show(_ next: State) {
        state = next
        if case .listed(let folders) = next { title = folders.folder.name }
        reload()
    }

    override func makeRows() -> [[SettingsRow]] {
        typealias Text = Strings.Projects
        switch state {
        case .loading:
            var row = SettingsRow(id: "folders-loading", title: Text.loading, accessory: .none)
            row.valueView = ProjectFlow.spinner()
            row.dimmed = true
            return [[row]]
        case .failed(let words):
            var row = SettingsRow(id: "folders-failed", title: Text.failed, icon: ("alert-circle-outline", .red), accessory: .none)
            row.subtitle = words
            row.subtitleLines = 0
            row.action = { [weak self] in self?.list() }
            return [[row]]
        case .listed(let folders):
            return [[head(folders.folder)], contents(folders)]
        }
    }

    /// What this page does with its folder.
    private func head(_ folder: FolderListing.Folder) -> SettingsRow {
        typealias Text = Strings.Projects
        var row: SettingsRow
        switch purpose {
        case .choose:
            row = SettingsRow(id: "folder-use", title: Text.useFolder, icon: ("checkmark-circle-outline", .action), accessory: .none)
            if working {
                row.valueView = ProjectFlow.spinner()
            } else {
                row.action = { [weak self] in self?.use(folder) }
            }
        case .create:
            row = SettingsRow(id: "folder-new", title: Text.newFolderHere, icon: ("add", .action), accessory: .none)
            row.action = { [weak self] in
                guard let self else { return }
                flow.push(ProjectNameViewController(flow: flow, purpose: .folder(in: folder.path)))
            }
        }
        row.subtitle = folder.path
        return row
    }

    /// The enclosing folder where Back doesn't lead to it, then the
    /// folders in this one.
    private func contents(_ folders: FolderListing) -> [SettingsRow] {
        typealias Text = Strings.Projects
        var rows: [SettingsRow] = []
        let here = folders.folder.path
        if let parent = folders.folder.parent, parent != cameFrom {
            var up = SettingsRow(id: "folder-enclosing", title: Text.enclosing, icon: ("arrow-up-outline", .gray), value: (parent as NSString).lastPathComponent)
            up.action = { [weak self] in self?.open(parent, from: here) }
            rows.append(up)
        }
        for entry in folders.entries {
            let tile: (String, SettingsRow.Tile) = entry.projectId != nil ? (HomeProjects.folderGlyph, .blue)
                : entry.git ? (HomeProjects.worktreeGlyph, .orange) : (HomeProjects.folderGlyph, .gray)
            var row = SettingsRow(id: "folder:\(entry.path)", title: entry.name, icon: tile, value: entry.projectId != nil ? Text.isProject : entry.git ? Text.git : nil)
            if let projectId = entry.projectId {
                row.action = { [weak self] in
                    guard let self else { return }
                    flow.done(flow.existing(entry, projectId: projectId), .already)
                }
            } else {
                row.action = { [weak self] in self?.open(entry.path, from: here) }
            }
            rows.append(row)
        }
        if folders.entries.isEmpty {
            var none = SettingsRow(id: "folders-none", title: Text.noFolders, accessory: .none)
            none.dimmed = true
            rows.append(none)
        }
        rows[0].header = Text.folders
        if folders.truncated { rows[rows.count - 1].footer = Text.truncated }
        return rows
    }

    private func open(_ path: String, from here: String) {
        flow.push(ProjectFolderViewController(flow: flow, purpose: purpose, path: path, cameFrom: here))
    }

    /// Makes this folder a project; one that is already answers as itself.
    private func use(_ folder: FolderListing.Folder) {
        guard !working else { return }
        working = true
        reload()
        Task { [weak self, client = flow.client] in
            do {
                let project = try await client.addProject(path: folder.path)
                guard let self else { return }
                working = false
                reload()
                flow.done(project, .added)
            } catch {
                guard let self else { return }
                working = false
                reload()
                flow.refused(error, on: self)
            }
        }
    }
}

// MARK: - A name

/// A name typed: a new folder's, made in the folder it was asked from,
/// or the GitHub repository to clone. The bar's button sends it.
final class ProjectNameViewController: SettingsPageViewController, UITextFieldDelegate {
    enum Purpose {
        /// A new folder in this folder, by its path on the computer.
        case folder(in: String)
        case clone
    }

    private let flow: ProjectFlow
    private let purpose: Purpose
    private let field = UITextField()
    /// What was typed can't be sent: the line under it says why.
    private var problem = false
    private var working = false

    init(flow: ProjectFlow, purpose: Purpose) {
        self.flow = flow
        self.purpose = purpose
        let title: String = switch purpose {
        case .folder: Strings.Projects.newFolder
        case .clone: Strings.Projects.clone
        }
        super.init(title: title)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        typealias Text = Strings.Projects
        view.accessibilityIdentifier = "project-name"
        scroll.keyboardDismissMode = .interactive
        field.font = SettingsCardView.RowView.titleFont
        field.textColor = UIColor(Palette.settingsText)
        field.tintColor = UIColor(Palette.settingsPrimary)
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .go
        field.delegate = self
        field.addTarget(self, action: #selector(edited), for: .editingChanged)
        switch purpose {
        case .folder:
            field.placeholder = Text.namePlaceholder
            field.accessibilityLabel = Text.name
            field.autocapitalizationType = .none
            field.accessibilityIdentifier = "project-folder-name"
        case .clone:
            field.placeholder = Text.repositoryPlaceholder
            field.accessibilityLabel = Text.repository
            field.autocapitalizationType = .none
            field.keyboardType = .URL
            field.accessibilityIdentifier = "project-repository"
        }
        scroll.addSubview(field)
        showSend()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        field.becomeFirstResponder()
    }

    override func makeRows() -> [[SettingsRow]] {
        typealias Text = Strings.Projects
        var row = SettingsRow(id: "project-name", title: "", accessory: .none)
        switch purpose {
        case .folder(let parent):
            row.header = Text.name
            row.footer = problem ? Text.nameProblem : Text.madeIn(parent)
        case .clone:
            row.header = Text.repository
            row.footer = problem ? Text.repositoryProblem : Text.clonesOn(flow.session.computerName)
        }
        return [[row]]
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        field.frame = titleFrame("project-name") ?? .zero
    }

    /// The bar's Create or Clone, or the spinner while it goes.
    private func showSend() {
        typealias Text = Strings.Projects
        if working {
            navigationItem.rightBarButtonItem = UIBarButtonItem(customView: ProjectFlow.spinner())
            return
        }
        let title: String = switch purpose {
        case .folder: Text.create
        case .clone: Text.cloneAction
        }
        let item = UIBarButtonItem(title: title, primaryAction: UIAction { [weak self] _ in self?.send() })
        item.style = .done
        item.accessibilityIdentifier = "project-send"
        item.isEnabled = !(field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        navigationItem.rightBarButtonItem = item
    }

    @objc private func edited() {
        if problem {
            problem = false
            reload()
        }
        showSend()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        send()
        return false
    }

    private func send() {
        guard !working else { return }
        let typed = field.text ?? ""
        let made: (AgentClient) async throws -> AddedProject
        let kind: ProjectDoneViewController.Kind
        switch purpose {
        case .folder(let parent):
            guard let name = FolderName.valid(typed) else { return refuse() }
            let path = FolderName.path(name, in: parent)
            made = { try await $0.addProject(path: path, create: true) }
            kind = .added
        case .clone:
            guard let repository = GitHubRepository(typed) else { return refuse() }
            made = { try await $0.cloneProject(repository: repository.path, name: repository.name) }
            kind = .cloned
        }
        working = true
        field.isEnabled = false
        showSend()
        Task { [weak self, client = flow.client] in
            do {
                let project = try await made(client)
                guard let self else { return }
                working = false
                showSend()
                flow.done(project, kind)
            } catch {
                guard let self else { return }
                working = false
                field.isEnabled = true
                showSend()
                flow.refused(error, on: self)
            }
        }
    }

    /// What was typed can't be one: the line under the field says why.
    private func refuse() {
        Haptics.play(.pick)
        problem = true
        reload()
    }
}

// MARK: - Done

/// The project made, or the one a folder already was: where it is, and a
/// chat to start in it. A made one ends the sheet's way back; Done or a
/// chat close it.
final class ProjectDoneViewController: SettingsPageViewController {
    enum Kind {
        /// A folder made a project: its setup (Git's first read) may still
        /// run, and nothing waits on it.
        case added
        /// A clone, ready once it has landed.
        case cloned
        case already
    }

    private let flow: ProjectFlow
    private let project: AddedProject
    private let kind: Kind

    init(flow: ProjectFlow, project: AddedProject, kind: Kind) {
        self.flow = flow
        self.project = project
        self.kind = kind
        let title = switch kind {
        case .already: Strings.Projects.already
        case .added: Strings.Projects.added
        case .cloned: project.initializing ? Strings.Projects.cloning : Strings.Projects.added
        }
        super.init(title: title)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "project-done"
        if kind != .already { navigationItem.hidesBackButton = true }
        let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.flow.finish() })
        done.accessibilityIdentifier = "project-finish"
        navigationItem.rightBarButtonItem = done
    }

    override func makeRows() -> [[SettingsRow]] {
        typealias Text = Strings.Projects
        var head = SettingsRow(id: "project-made", title: project.name, icon: (HomeProjects.folderGlyph, .blue), accessory: .none)
        head.subtitle = project.path
        if let failure = project.failure {
            head.footer = Text.setupFailed + "\n" + failure
        } else if kind != .already {
            head.footer = kind == .cloned && project.initializing ? Text.cloningNote : Text.addedNote
        }
        let project = project
        var chat = SettingsRow(id: "project-start-chat", title: Text.startChat, icon: ("create-outline", .action), accessory: .none)
        chat.action = { [weak self] in self?.flow.finish(startingChatIn: project) }
        var rows = [chat]
        if kind == .already, let path = project.path {
            var inside = SettingsRow(id: "project-folders-inside", title: Text.foldersInside, icon: (HomeProjects.folderGlyph, .gray))
            inside.action = { [weak self] in
                guard let self else { return }
                flow.push(ProjectFolderViewController(flow: flow, purpose: .choose, path: path, cameFrom: nil))
            }
            rows.append(inside)
        }
        return [[head], rows]
    }
}
#endif
