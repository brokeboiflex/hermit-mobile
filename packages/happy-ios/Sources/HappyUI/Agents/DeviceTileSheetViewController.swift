#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

/// Sheet for one device tile on the Device Map: name, platform, online status,
/// hardware details, Wake (when offline & wakeable), Unlink from everything,
/// and Remove phone (self-revocation for this phone; explanatory note for other
/// phones).
final class DeviceTileSheetViewController: SettingsPageViewController {
    enum Action {
        case wake(nodeId: String)
        case unlinkAll(nodeId: String)
        case removePhone(connectionId: String, computerName: String)
    }

    private let tile: DeviceTile
    private let graph: DeviceGraph
    private let now: () -> Date
    private let onAction: (Action) -> Void

    init(tile: DeviceTile, graph: DeviceGraph, now: @escaping () -> Date = { Date() }, onAction: @escaping (Action) -> Void) {
        self.tile = tile
        self.graph = graph
        self.now = now
        self.onAction = onAction
        super.init(title: tile.name)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "device-tile-sheet"
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(handleDone)
        )
    }

    @objc private func handleDone() {
        dismiss(animated: true)
    }

    override func makeRows() -> [[SettingsRow]] {
        typealias Text = Strings.Devices
        var cards: [[SettingsRow]] = []

        // Card 1: identity & hardware details
        var info: [SettingsRow] = []
        let platformName: String
        switch tile.kind {
        case .phone(let platform):
            platformName = tile.isThisDevice
                ? (UIDevice.current.userInterfaceIdiom == .pad ? Text.thisTablet : Text.thisPhone)
                : Text.phoneKind(platform: platform)
        case .computer(let kind):
            if let hostname = tile.meshNode?.record?.hostname {
                platformName = "\(Text.kind(kind)) · \(hostname)"
            } else {
                platformName = Text.kind(kind)
            }
        }
        var platformRow = SettingsRow(id: "tile-info-platform", title: Text.platform, value: platformName, accessory: .none)
        if !tile.id.isPhone {
            platformRow.subtitle = statusDetail()
            platformRow.subtitleLines = 0
        }
        info.append(platformRow)

        if let record = tile.meshNode?.record {
            let graphics = record.gpus.map { card in
                card.vramBytes.map { "\(card.name) · \(DevicesViewController.bytes($0))" } ?? card.name
            }
            info.append(detailRow("tile-info-processor", Text.processor, "\(record.cpu.model) · \(Text.cores(record.cpu.cores))"))
            info.append(detailRow("tile-info-memory", Text.memory, DevicesViewController.bytes(record.memoryBytes)))
            info.append(detailRow("tile-info-graphics", Text.graphics, graphics.isEmpty ? Text.noGraphics : graphics.joined(separator: "\n")))
            if !record.services.isEmpty {
                info.append(detailRow("tile-info-services", Text.services, record.services.keys.sorted().joined(separator: ", ")))
            }
        }

        // Other phone explanatory footer
        if tile.id.isPhone && !tile.isThisDevice {
            let linkedComputers = graph.arrows.compactMap { arrow -> String? in
                guard case .phoneToComputer(let pId, let cId) = arrow.kind, pId == tile.id else { return nil }
                return graph.device(cId)?.name
            }
            if !linkedComputers.isEmpty {
                info[info.count - 1].footer = Text.removeOtherPhoneNote(Text.joinNames(linkedComputers))
            }
        }
        cards.append(info)

        // Card 2: actions for computers (including fresh unkeyed daemons)
        if !tile.id.isPhone {
            var actions: [SettingsRow] = []
            if case .computer(let nodeId) = tile.id {
                if !tile.online && tile.wakeable {
                    var wake = SettingsRow(id: "tile-action-wake", title: Text.wake, icon: ("flash-outline", .action), accessory: .none)
                    wake.action = { [weak self] in
                        guard let self else { return }
                        let callback = self.onAction
                        self.dismiss(animated: true) { callback(.wake(nodeId: nodeId)) }
                    }
                    actions.append(wake)
                }
                if tile.hasRemovableLinks {
                    var unlink = SettingsRow(id: "tile-action-unlink-all", title: Text.unlinkAll, accessory: .none)
                    unlink.destructive = true
                    unlink.action = { [weak self] in self?.confirmUnlinkAll(nodeId: nodeId) }
                    actions.append(unlink)
                }
            }
            if let connectionId = tile.pairedConnectionId {
                var remove = SettingsRow(id: "tile-action-remove-phone", title: Text.removePhone, accessory: .none)
                remove.destructive = true
                remove.dimmed = !tile.online
                if tile.online {
                    remove.action = { [weak self] in self?.confirmRemovePhone(connectionId: connectionId) }
                } else {
                    remove.footer = Text.waitsForOnline(tile.name)
                }
                actions.append(remove)
            }
            if !actions.isEmpty {
                cards.append(actions)
            }
        }

        return cards
    }

    private func statusDetail() -> String {
        typealias Text = Strings.Devices
        let status = Text.status(online: tile.online)
        guard let since = tile.since else { return status }
        let age = Strings.UserProfile.ago(DetailFormat.age(since: Double(since), now: now().timeIntervalSince1970 * 1000)).lowercased()
        let line = tile.online ? Text.connectedSince(age) : Text.lastSeen(age)
        return "\(status) · \(line)"
    }

    private func detailRow(_ id: String, _ title: String, _ value: String) -> SettingsRow {
        var row = SettingsRow(id: id, title: title, accessory: .none)
        row.subtitle = value
        row.subtitleLines = 0
        return row
    }

    private func confirmUnlinkAll(nodeId: String) {
        typealias Text = Strings.Devices
        let alert = UIAlertController(
            title: Text.unlinkAllConfirmTitle(tile.name),
            message: Text.unlinkAllConfirmBody(tile.name),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: Text.cancelChange, style: .cancel))
        alert.addAction(UIAlertAction(title: Text.unlinkAll, style: .destructive) { [weak self] _ in
            guard let self else { return }
            let callback = self.onAction
            self.dismiss(animated: true) { callback(.unlinkAll(nodeId: nodeId)) }
        })
        present(alert, animated: true)
    }

    private func confirmRemovePhone(connectionId: String) {
        typealias Text = Strings.Devices
        let computerName = tile.name
        let alert = UIAlertController(
            title: Text.removePhoneConfirmTitle(computerName),
            message: Text.removePhoneConfirmBody(computerName),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: Text.cancelChange, style: .cancel))
        alert.addAction(UIAlertAction(title: Text.removePhone, style: .destructive) { [weak self] _ in
            guard let self else { return }
            let callback = self.onAction
            self.dismiss(animated: true) { callback(.removePhone(connectionId: connectionId, computerName: computerName)) }
        })
        present(alert, animated: true)
    }
}
#endif
