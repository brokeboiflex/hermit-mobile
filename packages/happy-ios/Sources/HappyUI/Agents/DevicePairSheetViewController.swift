#if canImport(UIKit)
import HappyCore
import HappyIcons
import HappyLayout
import UIKit

/// Sheet for inspecting and changing the link between two devices (`first` and
/// `second`). Shows direction options, the full-trust warning whenever a new
/// computer-to-computer control arrow would be added, a plain status line
/// ("Done now", "Waits for … to come online", "Change this on …"), and Apply.
final class DevicePairSheetViewController: SettingsPageViewController {
    enum Action {
        case changeComputerPair(a: String, b: String, want: LinkWant)
        case cancelPending(a: String, b: String)
        case revokeSelf(connectionId: String, computerName: String)
        case openScanner
    }

    private let graph: DeviceGraph
    private let first: DeviceTile
    private let second: DeviceTile
    private let onAction: (Action) -> Void

    private var selected: LinkWant
    private let footerContainer = PairSheetFooterView()

    init(graph: DeviceGraph, first: DeviceTile, second: DeviceTile, onAction: @escaping (Action) -> Void) {
        self.graph = graph
        // Keep phone first when presenting a phone–computer pair so options read naturally.
        if !first.id.isPhone && second.id.isPhone {
            self.first = second
            self.second = first
        } else {
            self.first = first
            self.second = second
        }
        self.onAction = onAction

        if self.first.id.isPhone != self.second.id.isPhone {
            let linked = graph.isPhoneLinked(self.first.id, to: self.second.id)
            selected = linked ? .aControlsB : .none
        } else if case .computer(let aId) = self.first.id, case .computer(let bId) = self.second.id {
            let state = graph.computerLinkState(between: aId, and: bId)
            if let pending = state.pending {
                selected = pending.pair.orient(pending.want, first: aId, second: bId)
            } else {
                selected = state.current
            }
        } else {
            selected = .none
        }

        super.init(title: "\(self.first.name) & \(self.second.name)")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "device-pair-sheet"
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: Strings.Devices.cancelChange,
            style: .plain,
            target: self,
            action: #selector(handleCancel)
        )
        navigationItem.leftBarButtonItem?.accessibilityIdentifier = "pair-sheet-cancel"

        footerContainer.onTapApply = { [weak self] in self?.handleApply() }
        pageFooterView = footerContainer
        updateFooter()
    }

    override func pageFooterHeight(forWidth width: CGFloat) -> CGFloat {
        footerContainer.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }

    override func makeRows() -> [[SettingsRow]] {
        typealias Text = Strings.Devices
        let isPhoneComputer = first.id.isPhone != second.id.isPhone
        if isPhoneComputer {
            let rows: [SettingsRow] = [
                optionRow(id: "pair-option-linked", title: Text.linked, want: .aControlsB),
                optionRow(id: "pair-option-none", title: Text.notLinked, want: .none),
            ]
            return [rows]
        }

        let rows: [SettingsRow] = [
            optionRow(id: "pair-option-both", title: Text.bothWays, want: .both),
            optionRow(id: "pair-option-a-to-b", title: Text.onlyUses(first.name, second.name), want: .aControlsB),
            optionRow(id: "pair-option-b-to-a", title: Text.onlyUses(second.name, first.name), want: .bControlsA),
            optionRow(id: "pair-option-none", title: Text.notLinked, want: .none),
        ]
        return [rows]
    }

    private func optionRow(id: String, title: String, want: LinkWant) -> SettingsRow {
        var row = SettingsRow(id: id, title: title, accessory: .none)
        if selected == want {
            let check = IconView(.ionicons("checkmark"), size: 18, tint: Palette.radioActive)
            check.frame = CGRect(x: 0, y: 0, width: 18, height: 18)
            row.valueView = check
        }
        row.action = { [weak self] in
            guard let self else { return }
            self.selected = want
            self.updateFooter()
        }
        return row
    }

    private func updateFooter() {
        typealias Text = Strings.Devices
        let plan = graph.changePlan(first: first.id, second: second.id, want: selected)
        let showsTrust = graph.addsComputerControlArrow(first: first.id, second: second.id, want: selected)

        let statusText: String
        let applyTitle: String
        let applyEnabled: Bool
        let applyDestructive: Bool

        switch plan {
        case .alreadyCurrent:
            statusText = Text.currentSetting
            applyTitle = Text.apply
            applyEnabled = false
            applyDestructive = false
        case .cancelsPending:
            statusText = Text.cancelsPending
            applyTitle = Text.apply
            applyEnabled = true
            applyDestructive = false
        case .now:
            statusText = Text.doneNow
            applyTitle = Text.apply
            applyEnabled = true
            applyDestructive = (selected == .none)
        case .waits(let names):
            statusText = Text.waitsForOnline(Text.joinNames(names))
            applyTitle = Text.apply
            applyEnabled = true
            applyDestructive = (selected == .none)
        case .outOfReach(let places):
            statusText = Text.changeOn(Text.joinNames(places))
            applyTitle = Text.apply
            applyEnabled = false
            applyDestructive = false
        case .configuredInFile:
            statusText = Text.configuredInFile
            applyTitle = Text.apply
            applyEnabled = false
            applyDestructive = false
        case .requiresPairingScan:
            statusText = Text.requiresScan
            applyTitle = Text.addComputer
            applyEnabled = true
            applyDestructive = false
        case .revokesSelf(let online, let computerName):
            statusText = online ? Text.doneNow : Text.waitsForOnline(computerName)
            applyTitle = Text.removePhone
            applyEnabled = online
            applyDestructive = true
        case .changeOnOtherDevice(let places):
            statusText = Text.changeOn(Text.joinNames(places))
            applyTitle = Text.apply
            applyEnabled = false
            applyDestructive = false
        }

        footerContainer.configure(
            trustNote: showsTrust ? Text.fullTrustNote : nil,
            status: statusText,
            buttonTitle: applyTitle,
            enabled: applyEnabled,
            destructive: applyDestructive
        )
        view.setNeedsLayout()
    }

    @objc private func handleCancel() {
        dismiss(animated: true)
    }

    private func handleApply() {
        let plan = graph.changePlan(first: first.id, second: second.id, want: selected)
        switch plan {
        case .alreadyCurrent, .outOfReach, .configuredInFile, .changeOnOtherDevice:
            return
        case .requiresPairingScan:
            dismiss(animated: true) { [onAction] in onAction(.openScanner) }
        case .revokesSelf(_, let computerName):
            let computer = first.id.isPhone ? second : first
            guard let connectionId = computer.pairedConnectionId else { return }
            let alert = UIAlertController(
                title: Strings.Devices.removePhoneConfirmTitle(computerName),
                message: Strings.Devices.removePhoneConfirmBody(computerName),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: Strings.Devices.cancelChange, style: .cancel))
            alert.addAction(UIAlertAction(title: Strings.Devices.removePhone, style: .destructive) { [weak self] _ in
                guard let self else { return }
                let action = self.onAction
                self.dismiss(animated: true) {
                    action(.revokeSelf(connectionId: connectionId, computerName: computerName))
                }
            })
            present(alert, animated: true)
        case .cancelsPending:
            guard case .computer(let aId) = first.id, case .computer(let bId) = second.id else { return }
            let action = onAction
            dismiss(animated: true) {
                action(.cancelPending(a: aId, b: bId))
            }
        case .now, .waits:
            guard case .computer(let aId) = first.id, case .computer(let bId) = second.id else { return }
            let want = selected
            let action = onAction
            dismiss(animated: true) {
                action(.changeComputerPair(a: aId, b: bId, want: want))
            }
        }
    }
}

private final class PairSheetFooterView: UIView {
    var onTapApply: (() -> Void)?

    private let trustLabel = StyledLabel(style: TextStyles.groupFooter, color: Palette.textSecondary)
    private let statusLabel = StyledLabel(style: TextStyles.itemSubtitle, color: Palette.text, alignment: .center)
    private let applyButton = RoundButton(title: Strings.Devices.apply, size: .large, display: .filled)

    override init(frame: CGRect) {
        super.init(frame: frame)
        trustLabel.accessibilityIdentifier = "pair-sheet-trust"
        trustLabel.isHidden = true
        statusLabel.accessibilityIdentifier = "pair-sheet-status"
        applyButton.accessibilityIdentifier = "pair-sheet-apply"
        applyButton.onTap = { [weak self] in self?.onTapApply?() }
        addSubview(trustLabel)
        addSubview(statusLabel)
        addSubview(applyButton)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(trustNote: String?, status: String, buttonTitle: String, enabled: Bool, destructive: Bool) {
        if let trustNote {
            trustLabel.string = trustNote
            trustLabel.isHidden = false
        } else {
            trustLabel.string = ""
            trustLabel.isHidden = true
        }
        statusLabel.string = status
        applyButton.title = buttonTitle
        applyButton.isEnabled = enabled
        applyButton.alpha = enabled ? 1 : 0.45
        if destructive {
            applyButton.tintColor = UIColor(Palette.textDestructive)
        }
        setNeedsLayout()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let w = size.width
        var y: CGFloat = 0
        if !trustLabel.isHidden {
            y += trustLabel.measurable.height(fitting: max(0, w - 16)) + 14
        }
        y += statusLabel.measurable.height(fitting: max(0, w - 16)) + 14
        y += 50
        return CGSize(width: w, height: y)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        var y: CGFloat = 0
        if !trustLabel.isHidden {
            let h = trustLabel.measurable.height(fitting: max(0, w - 16))
            trustLabel.frame = CGRect(x: 8, y: y, width: max(0, w - 16), height: h)
            y = trustLabel.frame.maxY + 14
        }
        let statusH = statusLabel.measurable.height(fitting: max(0, w - 16))
        statusLabel.frame = CGRect(x: 8, y: y, width: max(0, w - 16), height: statusH)
        y = statusLabel.frame.maxY + 14
        applyButton.frame = CGRect(x: 0, y: y, width: w, height: 50)
    }
}
#endif
