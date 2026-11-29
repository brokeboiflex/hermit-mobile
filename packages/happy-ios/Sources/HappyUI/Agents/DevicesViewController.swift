#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

/// Settings › Devices, on a computer that keeps the computers linked with
/// it: the one the phone is connected to, then each linked one, a card
/// apiece. A card says what kind of machine it is, whether it is online
/// and since when, and what it offers (processor, memory, graphics cards,
/// services); an offline one that can be woken has Wake, and the line
/// under its card says what waking would do, is doing, or did.
///
/// The page draws what `DevicesMonitor` hands it and asks nothing itself:
/// a computer turns online when the computer's event stream says its link
/// is back, never because Wake was tapped.
final class DevicesViewController: SettingsPageViewController {
    private let session: Session
    private let monitor: DevicesMonitor
    /// What the page shows, as the monitor last said.
    private(set) var devices = Devices()
    private var following: Task<Void, Never>?
    /// Says "5 minutes ago" again as the minutes pass.
    private var clock: Task<Void, Never>?
    /// The time "5 minutes ago" is said against; a test gives its own.
    var now: () -> Date = { Date() }

    init(session: Session) {
        self.session = session
        monitor = DevicesMonitor(client: session.client, store: session.store)
        super.init(title: Strings.Devices.title)
    }

    deinit {
        following?.cancel()
        clock?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "devices"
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
    private func apply(_ next: Devices) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard next != devices else { return }
        devices = next
        reload()
    }

    /// Asks for a wake of the linked computer `nodeId`, as a tap on its Wake row does.
    func wake(_ nodeId: String) {
        Task { [monitor] in await monitor.wake(nodeId) }
    }

    private func retry() {
        Task { [monitor] in await monitor.refresh() }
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
