#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

/// Settings › Devices: the interactive Device Map above the list of computers.
///
/// The map merges what every paired computer reports (`DeviceMapMonitor`),
/// draws UIKit tiles and Core Animation arrows (`DeviceMapView`), and opens
/// the pair sheet (`DevicePairSheetViewController`) or tile settings
/// (`DeviceTileSheetViewController`). Below the map sit the existing computer
/// cards with hardware details and Wake. Nothing here polls.
final class DevicesViewController: SettingsPageViewController {
    private let session: Session
    private let monitor: DeviceMapMonitor
    /// What the page shows, as the monitor last said.
    private(set) var devices = Devices()
    /// The merged device graph backing the map and sheets.
    private(set) var graph: DeviceGraph?
    private(set) var canLink = true
    private var following: Task<Void, Never>?
    /// Says "5 minutes ago" again as the minutes pass.
    private var clock: Task<Void, Never>?
    /// The time "5 minutes ago" is said against; a test gives its own.
    var now: () -> Date = { Date() } {
        didSet { mapView.now = now }
    }

    let mapView = DeviceMapView()
    private let highlightedNodeId: String?

    init(session: Session, highlightedNodeId: String? = nil) {
        self.session = session
        self.highlightedNodeId = highlightedNodeId
        let connections = session.context?.account.agentConnections
        let fallbackPhone = ThisPhoneInfo(
            phoneId: "local-phone",
            name: UIDevice.current.name,
            platform: "ios"
        )
        monitor = DeviceMapMonitor(
            activeConnectionId: session.accountID,
            client: session.client,
            store: session.store,
            host: connections.map { AgentConnectionsDeviceHost(connections: $0) },
            changes: connections?.deviceChanges,
            reportsStore: connections?.meshReports ?? MeshReportsStore(directory: nil),
            fallbackPhone: fallbackPhone
        )
        super.init(title: Strings.Devices.title)
    }

    deinit {
        following?.cancel()
        clock?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "devices"

        if let highlightedNodeId {
            mapView.highlightedDeviceId = .computer(highlightedNodeId)
        }
        mapView.now = now
        mapView.onSelectPair = { [weak self] a, b in self?.openPairSheet(first: a, second: b) }
        mapView.onOpenTileSettings = { [weak self] tile in self?.openTileSheet(tile) }
        mapView.onTapAddComputer = { [weak self] in self?.openAddComputerScanner() }
        mapView.onTapRetry = { [weak self] in self?.retry() }
        mapView.onTapLinkOutside = { [weak self] tile in self?.linkOutsideTile(tile) }
        mapView.onRetryFailedChange = { [weak self] pending in
            guard let self else { return }
            Task { [monitor = self.monitor] in await monitor.retryChange(a: pending.a, b: pending.b) }
        }
        mapView.onCancelFailedChange = { [weak self] pending in
            guard let self else { return }
            Task { [monitor = self.monitor] in await monitor.cancelChange(a: pending.a, b: pending.b) }
        }
        pageHeaderView = mapView

        if session.context != nil {
            let add = UIBarButtonItem(
                image: UIImage(systemName: "plus"),
                style: .plain,
                target: self,
                action: #selector(handleAddComputer)
            )
            add.accessibilityIdentifier = "devices-add-computer"
            add.accessibilityLabel = Strings.Devices.addComputer
            navigationItem.rightBarButtonItem = add
        }
    }

    override func pageHeaderHeight(forWidth width: CGFloat) -> CGFloat {
        mapView.preferredHeight(forWidth: width)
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
    private func apply(_ next: DeviceMapSnapshot) {
        dispatchPrecondition(condition: .onQueue(.main))
        let changed = next.devices != devices || next.graph != graph || next.canLink != canLink
        guard changed else { return }
        devices = next.devices
        graph = next.graph
        canLink = next.canLink
        updateMapView()
        reload()
    }

    private func updateMapView() {
        switch devices.state {
        case .loading:
            mapView.apply(state: .loading)
        case .unavailable:
            mapView.apply(state: .unavailable(Strings.Devices.unavailable))
        case .failed:
            mapView.apply(state: .failed(Strings.Devices.failed))
        case .ready:
            if let graph {
                mapView.apply(state: .ready(graph, canLink: canLink))
            } else {
                mapView.apply(state: .loading)
            }
        }
        view.setNeedsLayout()
    }

    /// Asks for a wake of the linked computer `nodeId`, as a tap on its Wake row does.
    func wake(_ nodeId: String) {
        Task { [monitor] in await monitor.wake(nodeId) }
    }

    private func retry() {
        Task { [monitor] in await monitor.refresh() }
    }

    @objc private func handleAddComputer() {
        openAddComputerScanner()
    }

    private func openAddComputerScanner() {
        guard let context = session.context else { return }
        AccountAdding.begin(context: context, from: self, intent: .connect)
    }

    // MARK: Sheets

    func openPairSheet(first firstId: DeviceID, second secondId: DeviceID) {
        guard let graph,
              let first = graph.device(firstId),
              let second = graph.device(secondId) else { return }
        let sheet = DevicePairSheetViewController(graph: graph, first: first, second: second) { [weak self] action in
            self?.handlePairAction(action)
        }
        let nav = UINavigationController(rootViewController: sheet)
        if let presentation = nav.sheetPresentationController {
            presentation.detents = [.medium(), .large()]
            presentation.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    func openTileSheet(_ tile: DeviceTile) {
        guard let graph else { return }
        let sheet = DeviceTileSheetViewController(tile: tile, graph: graph, now: now) { [weak self] action in
            self?.handleTileAction(action)
        }
        let nav = UINavigationController(rootViewController: sheet)
        if let presentation = nav.sheetPresentationController {
            presentation.detents = [.medium(), .large()]
            presentation.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    private func linkOutsideTile(_ tile: DeviceTile) {
        guard let graph else { return }
        let targets = graph.computersInFlow
        if targets.count == 1, let target = targets.first {
            openPairSheet(first: tile.id, second: target.id)
            return
        }
        if targets.isEmpty {
            openPairSheet(first: graph.thisDeviceId, second: tile.id)
            return
        }
        let chooser = UIAlertController(title: tile.name, message: nil, preferredStyle: .actionSheet)
        for target in targets {
            chooser.addAction(UIAlertAction(title: target.name, style: .default) { [weak self] _ in
                self?.openPairSheet(first: tile.id, second: target.id)
            })
        }
        chooser.addAction(UIAlertAction(title: Strings.Devices.cancelChange, style: .cancel))
        if let popover = chooser.popoverPresentationController {
            popover.sourceView = mapView
            popover.sourceRect = mapView.bounds
        }
        present(chooser, animated: true)
    }

    private func handlePairAction(_ action: DevicePairSheetViewController.Action) {
        switch action {
        case .changeComputerPair(let a, let b, let want):
            Task { [monitor] in await monitor.requestChange(a: a, b: b, want: want) }
        case .cancelPending(let a, let b):
            Task { [monitor] in await monitor.cancelChange(a: a, b: b) }
        case .revokeSelf(let connectionId, _):
            performRevokeSelf(connectionId: connectionId)
        case .openScanner:
            openAddComputerScanner()
        }
    }

    private func handleTileAction(_ action: DeviceTileSheetViewController.Action) {
        switch action {
        case .wake(let nodeId):
            wake(nodeId)
        case .unlinkAll(let nodeId):
            Task { [monitor] in await monitor.unlinkFromEverything(nodeId: nodeId) }
        case .removePhone(let connectionId, _):
            performRevokeSelf(connectionId: connectionId)
        }
    }

    private func performRevokeSelf(connectionId: String) {
        Task { [weak self, monitor] in
            do {
                try await monitor.revokeSelf(connectionId: connectionId)
            } catch {
                guard let self else { return }
                Alerts.show(Strings.Devices.removePhone, error.localizedDescription, on: self)
            }
        }
    }

    // MARK: Rows

    override func makeRows() -> [[SettingsRow]] {
        typealias Text = Strings.Devices
        switch devices.state {
        case .loading:
            return [[fact("devices-loading", Text.loading)]]
        case .unavailable:
            var row = fact("devices-unavailable", Text.unavailable)
            row.dimmed = true
            return [[row]]
        case .failed:
            var row = fact("devices-failed", Text.failed)
            row.action = { [weak self] in self?.retry() }
            return [[row]]
        case .ready(let nodes):
            let connected = nodes.first(where: \.isSelf)
            let linked = nodes.filter { !$0.isSelf }
            var cards: [[SettingsRow]] = []
            if let graph, !graph.arrows.isEmpty {
                var linkRows: [SettingsRow] = []
                for arrow in graph.arrows {
                    guard let fromTile = graph.device(arrow.from),
                          let toTile = graph.device(arrow.to) else { continue }
                    let id = "link-\(arrow.from.stableKey)-\(arrow.to.stableKey)"
                    var row = SettingsRow(id: id, title: "\(fromTile.name) & \(toTile.name)", accessory: .chevron)
                    row.subtitle = Text.arrowSummary(arrow, fromName: fromTile.name, toName: toTile.name)
                    row.subtitleLines = 0
                    row.action = { [weak self] in
                        self?.openPairSheet(first: arrow.from, second: arrow.to)
                    }
                    linkRows.append(row)
                }
                if !linkRows.isEmpty {
                    linkRows[0].header = Text.linksHeader
                    cards.append(linkRows)
                }
            }
            if let connected {
                var card = rows(connected)
                card[0].header = Text.connectedComputer
                cards.append(card)
            }
            if linked.isEmpty {
                var none = fact("devices-none", Text.noLinked)
                none.dimmed = true
                none.header = Text.linkedComputers
                none.footer = Text.noLinkedNote
                cards.append([none])
            }
            for (index, node) in linked.enumerated() {
                var card = rows(node)
                if index == 0 { card[0].header = Text.linkedComputers }
                card[card.count - 1].footer = wakeLine(node, connected: connected, nodes: nodes)
                cards.append(card)
            }
            return cards
        }
    }

    /// One computer's card: who it is, then what it offers, then Wake
    /// where it is offline and a signal can be aimed at it.
    private func rows(_ node: MeshNode) -> [SettingsRow] {
        typealias Text = Strings.Devices
        let key = Self.key(node)
        var head = SettingsRow(id: "device-\(key)", title: Self.name(node), icon: ("desktop-outline", Self.tile(node.record)),
                               value: Text.status(online: node.online), accessory: .none)
        let kind = node.record.map { "\(Text.kind(DeviceKind(platform: $0.platform))) · \($0.hostname)" } ?? Text.noDetails
        head.subtitle = [kind, since(node)].compactMap { $0 }.joined(separator: "\n")
        head.subtitleLines = 0
        var rows = [head]
        if let record = node.record {
            let graphics = record.gpus.map { card in
                card.vramBytes.map { "\(card.name) · \(Self.bytes($0))" } ?? card.name
            }
            rows.append(detail("device-\(key)-processor", Text.processor, "\(record.cpu.model) · \(Text.cores(record.cpu.cores))"))
            rows.append(detail("device-\(key)-memory", Text.memory, Self.bytes(record.memoryBytes)))
            // Always a row: a computer reports its cards a moment after it is first read.
            rows.append(detail("device-\(key)-graphics", Text.graphics, graphics.isEmpty ? Text.noGraphics : graphics.joined(separator: "\n")))
            if !record.services.isEmpty {
                rows.append(detail("device-\(key)-services", Text.services, record.services.keys.sorted().joined(separator: ", ")))
            }
        }
        guard !node.isSelf, !node.online, node.wakeable, let nodeId = node.nodeId else { return rows }
        var wake = SettingsRow(id: "device-\(key)-wake", title: Text.wake, icon: ("flash-outline", .action), accessory: .none)
        if devices.wakes[nodeId] == .pending {
            wake.valueView = Self.spinner()
            wake.dimmed = true
        } else {
            wake.action = { [weak self] in self?.wake(nodeId) }
        }
        rows.append(wake)
        return rows
    }

    /// Since when a computer has been as it is: the connected one since
    /// it started, a linked one since its link came up or went.
    private func since(_ node: MeshNode) -> String? {
        typealias Text = Strings.Devices
        let when = node.since.map { since in
            Strings.UserProfile.ago(DetailFormat.age(since: Double(since), now: now().timeIntervalSince1970 * 1000)).lowercased()
        }
        if node.isSelf { return when.map(Text.started) }
        if node.online { return when.map(Text.connectedSince) }
        return when.map(Text.lastSeen) ?? Text.neverSeen
    }

    /// What waking a linked computer would do, is doing, or did: one
    /// sentence or two under its card. A wake only speaks for a computer
    /// that is still offline.
    private func wakeLine(_ node: MeshNode, connected: MeshNode?, nodes: [MeshNode]) -> String {
        typealias Text = Strings.Devices
        let unwakeable = Text.unwakeable(detailsKnown: node.record != nil)
        if node.online { return node.wakeable ? Text.canWake : Text.cantWake(unwakeable) }
        switch node.nodeId.flatMap({ devices.wakes[$0] }) {
        case .pending:
            return Text.waking
        case .sent(let senders):
            let names = senders.map { sender in
                nodes.first { sender.isSelf ? $0.isSelf : $0.nodeId == sender.nodeId }.map(Self.name) ?? sender.nodeId
            }
            return Text.wakeSent(from: names.isEmpty ? nil : names.joined(separator: ", "))
        case .unsent(let refusal):
            return Text.wakeUnsent(Text.reason(refusal))
        case .failed(let failure):
            return Text.wakeUnsent(Text.reason(failure, computer: connected.map(Self.name) ?? session.computerName))
        case nil:
            return node.wakeable ? Text.asleep : Text.wakeUnavailable(unwakeable)
        }
    }

    // MARK: Pieces

    /// What a computer's rows are named by: its ID, which every linked
    /// one has; the connected one may have none.
    private static func key(_ node: MeshNode) -> String { node.nodeId ?? "self" }

    /// The name it gave itself; before it has said anything, the ID it is linked by.
    private static func name(_ node: MeshNode) -> String {
        node.record?.name ?? node.nodeId ?? Strings.Devices.kind(.other)
    }

    private static func tile(_ record: MeshNodeRecord?) -> SettingsRow.Tile {
        switch record.map({ DeviceKind(platform: $0.platform) }) {
        case .windows: .blue
        case .linux: .orange
        case .mac, .other, nil: .gray
        }
    }

    /// A fact of a computer: what it is over the detail, which wraps, so
    /// a long processor or card name is read whole.
    private func detail(_ id: String, _ title: String, _ line: String) -> SettingsRow {
        var row = fact(id, title)
        row.subtitle = line
        row.subtitleLines = 0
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

    /// Memory as a person reads it: "64 GB".
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .binary)
    }
}
#endif
