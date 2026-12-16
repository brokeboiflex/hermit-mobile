import HappyCore
import UIKit

/// Where what another app shared goes: Save to Bible (where the computer
/// keeps one), a new task, then the bots, the tasks and the recent chats
/// on the computer the app has open (`ShareTargets`), with a search over
/// their names. A row opens the send screen (`ShareSendViewController`).
/// An iPhone not paired, or nothing to share, says so instead.
final class ShareTargetsViewController: UITableViewController, UISearchResultsUpdating {
    private enum Content {
        case reading
        /// Nothing can be shared here: the words say why.
        case stopped(String)
        /// The computer didn't answer: the words say so, and Try Again asks again.
        case failed(String)
        case ready(ShareTargets)
    }

    private enum Row {
        case bible
        case newTask
        case target(ShareTarget)
    }

    private struct Section {
        var title: String?
        var rows: [Row]
    }

    private let session: ShareSession
    private var content = Content.reading
    private var sections: [Section] = []
    private var reading: Task<Void, Never>?
    private let search = UISearchController(searchResultsController: nil)

    init(session: ShareSession) {
        self.session = session
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    deinit { reading?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "share-targets"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.session.cancel() })
        navigationItem.leftBarButtonItem?.accessibilityIdentifier = "share-cancel"
        search.obscuresBackgroundDuringPresentation = false
        search.searchResultsUpdater = self
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        start()
    }

    private func start() {
        show(.reading)
        reading = Task { [weak self] in
            guard let session = self?.session else { return }
            let found = await session.read()
            guard let self, !Task.isCancelled else { return }
            title = session.words.title
            search.searchBar.placeholder = session.words.search
            switch found {
            case .unpaired: show(.stopped(session.words.unpaired))
            case .teamOnly: show(.stopped(session.words.teamOnly))
            case .computer:
                if session.things.isEmpty { show(.stopped(session.words.nothingToShare)) } else { load() }
            }
        }
    }

    private func load() {
        guard let client = session.client else { return }
        show(.reading)
        reading = Task { [weak self] in
            do {
                let targets = try await client.shareTargets()
                guard let self, !Task.isCancelled else { return }
                show(.ready(targets))
            } catch {
                guard let self, !Task.isCancelled else { return }
                show(.failed(session.words.unreachable(session.computer?.name ?? "")))
            }
        }
    }

    // MARK: Showing

    private func show(_ next: Content) {
        content = next
        switch next {
        case .reading:
            // The words aren't read yet the first time: a spinner alone.
            unavailable(UIContentUnavailableConfiguration.loading())
            navigationItem.searchController = nil
        case .stopped(let words):
            var stopped = UIContentUnavailableConfiguration.empty()
            stopped.text = words
            stopped.textProperties.font = .preferredFont(forTextStyle: .body)
            stopped.textProperties.color = .label
            unavailable(stopped)
            navigationItem.searchController = nil
        case .failed(let words):
            var failed = UIContentUnavailableConfiguration.empty()
            failed.text = words
            failed.textProperties.font = .preferredFont(forTextStyle: .body)
            failed.textProperties.color = .label
            var retry = UIButton.Configuration.borderless()
            retry.title = session.words.tryAgain
            failed.button = retry
            failed.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.load() }
            unavailable(failed)
            navigationItem.searchController = nil
        case .ready:
            unavailable(nil)
            navigationItem.searchController = search
        }
        filter()
    }

    /// The rows the search keeps: every one while nothing is typed; else
    /// the bots, tasks and chats whose name or project has the words.
    private func filter() {
        guard case .ready(let targets) = content else {
            sections = []
            tableView.reloadData()
            return
        }
        let words = session.words
        let query = (search.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        func kept(_ targets: [ShareTarget]) -> [Row] {
            targets.filter { target in
                query.isEmpty || [target.name ?? words.untitled, target.place ?? ""].contains { $0.localizedStandardContains(query) }
            }.map(Row.target)
        }
        var sections: [Section] = []
        if query.isEmpty { sections.append(Section(title: nil, rows: (targets.servesBible ? [.bible] : []) + [.newTask])) }
        for (title, rows) in [(words.bots, kept(targets.bots)), (words.tasks, kept(targets.tasks)), (words.chats, kept(targets.chats))] where !rows.isEmpty {
            sections.append(Section(title: title, rows: rows))
        }
        self.sections = sections
        if sections.isEmpty {
            var none = UIContentUnavailableConfiguration.search()
            none.text = words.noMatches
            unavailable(none)
        } else if case .ready = content {
            unavailable(nil)
        }
        tableView.reloadData()
    }

    func updateSearchResults(for searchController: UISearchController) { filter() }

    /// What stands in for the rows, behind the table where the system
    /// places it: a spinner, why nothing can be shared, or no matches.
    private func unavailable(_ configuration: UIContentUnavailableConfiguration?) {
        tableView.backgroundView = configuration.map { UIContentUnavailableView(configuration: $0) }
    }

    // MARK: The table

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        let words = session.words
        var configuration = UIListContentConfiguration.subtitleCell()
        configuration.secondaryTextProperties.color = .secondaryLabel
        switch sections[indexPath.section].rows[indexPath.row] {
        case .bible:
            configuration.text = words.saveToBible
            cell.accessibilityIdentifier = "share-target-bible"
        case .newTask:
            configuration.text = words.newTask
            configuration.secondaryText = words.newTaskNote
            cell.accessibilityIdentifier = "share-target-new-task"
        case .target(let target):
            configuration.text = target.name ?? words.untitled
            configuration.secondaryText = target.place
            cell.accessibilityIdentifier = "share-target:\(target.agentId)"
        }
        cell.contentConfiguration = configuration
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard case .ready(let targets) = content else { return }
        let destination: ShareSendViewController.Destination = switch sections[indexPath.section].rows[indexPath.row] {
        case .bible: .bible
        case .newTask: .newTask(settings: targets.settings)
        case .target(let target): .conversation(target, settings: targets.settings)
        }
        navigationController?.pushViewController(ShareSendViewController(session: session, destination: destination), animated: true)
    }
}
