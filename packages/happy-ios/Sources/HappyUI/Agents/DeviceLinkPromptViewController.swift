#if canImport(UIKit)
import HappyCore
import HappyIcons
import HappyLayout
import UIKit

/// Shown once after pairing a new computer when the phone already knows other
/// computers (design Flow A):
///   - "Phone only" (default; dismissing also means Phone only)
///   - "Phone and my other computers" (links both ways with every other computer
///     on the phone, then opens Settings › Devices with the new computer highlighted)
@MainActor
final class DeviceLinkPromptViewController: UIViewController {
    enum Choice {
        case phoneOnly
        case phoneAndOtherComputers
    }

    private let computerName: String
    private let otherComputerNames: [String]
    private let onChoice: (Choice) -> Void
    private var decided = false

    private let scroll = UIScrollView()
    private let iconWrap = UIView()
    private let iconView = IconView(.ionicons("link-outline"), size: 30, tint: Palette.radioActive)
    private let titleLabel = StyledLabel(style: TextStyles.restoreInstruction, color: Palette.text, alignment: .center)
    private let phoneOnlyCard = UIView()
    private let phoneOnlyTitle = StyledLabel(style: TextStyles.itemTitle, color: Palette.text)
    private let phoneOnlyBody = StyledLabel(style: TextStyles.itemSubtitle, color: Palette.textSecondary)
    private let allCard = UIView()
    private let allTitle = StyledLabel(style: TextStyles.itemTitle, color: Palette.text)
    private let allBody = StyledLabel(style: TextStyles.itemSubtitle, color: Palette.textSecondary)
    private let trustBody = StyledLabel(style: TextStyles.groupFooter, color: Palette.textSecondary)
    private let phoneOnlyButton: RoundButton
    private let allComputersButton: RoundButton

    init(computerName: String, otherComputerNames: [String], onChoice: @escaping (Choice) -> Void) {
        self.computerName = computerName
        self.otherComputerNames = otherComputerNames
        self.onChoice = onChoice
        phoneOnlyButton = RoundButton(title: Strings.Devices.linkPhoneOnly, size: .large, display: .filled)
        allComputersButton = RoundButton(title: Strings.Devices.linkPhoneAndComputers, size: .large, display: .inverted)
        super.init(nibName: nil, bundle: nil)
        followsTextSize()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(Palette.settingsGround)
        view.accessibilityIdentifier = "device-link-prompt"
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(dismissPhoneOnly))

        scroll.alwaysBounceVertical = true
        view.addSubview(scroll)

        iconWrap.backgroundColor = UIColor(Palette.surface)
        iconWrap.layer.cornerRadius = 28
        iconWrap.addSubview(iconView)
        scroll.addSubview(iconWrap)

        titleLabel.string = Strings.Devices.linkQuestionTitle(computerName)
        titleLabel.accessibilityIdentifier = "device-link-prompt-title"
        scroll.addSubview(titleLabel)

        styleCard(phoneOnlyCard)
        phoneOnlyTitle.string = Strings.Devices.linkPhoneOnly
        phoneOnlyBody.string = Strings.Devices.linkPhoneOnlyBody
        phoneOnlyCard.addSubview(phoneOnlyTitle)
        phoneOnlyCard.addSubview(phoneOnlyBody)
        scroll.addSubview(phoneOnlyCard)

        styleCard(allCard)
        allTitle.string = Strings.Devices.linkPhoneAndComputers
        allBody.string = Strings.Devices.linkPhoneAndComputersBody(Strings.Devices.joinNames(otherComputerNames))
        trustBody.string = Strings.Devices.fullTrustNote
        allCard.addSubview(allTitle)
        allCard.addSubview(allBody)
        allCard.addSubview(trustBody)
        scroll.addSubview(allCard)

        phoneOnlyButton.accessibilityIdentifier = "device-link-phone-only"
        phoneOnlyButton.onTap = { [weak self] in self?.choose(.phoneOnly) }
        allComputersButton.accessibilityIdentifier = "device-link-all-computers"
        allComputersButton.onTap = { [weak self] in self?.choose(.phoneAndOtherComputers) }
        view.addSubview(phoneOnlyButton)
        view.addSubview(allComputersButton)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.updateBorders()
        }
        updateBorders()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed && !decided {
            decided = true
            onChoice(.phoneOnly)
        }
    }

    private func styleCard(_ card: UIView) {
        card.backgroundColor = UIColor(Palette.surface)
        card.layer.cornerRadius = 18
        card.layer.borderWidth = 1 / UIScreen.main.scale
    }

    private func updateBorders() {
        let border = UIColor(Palette.itemDivider).cgColor
        phoneOnlyCard.layer.borderColor = border
        allCard.layer.borderColor = border
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let pad: CGFloat = 20
        let safeBottom = max(view.safeAreaInsets.bottom, 16)
        let btnW = min(400, max(0, view.bounds.width - 2 * pad))
        let btnX = ((view.bounds.width - btnW) / 2).rounded()
        let btnH: CGFloat = 50
        let btnGap: CGFloat = 10

        let allBtnY = view.bounds.height - safeBottom - btnH
        let phoneOnlyBtnY = allBtnY - btnGap - btnH
        phoneOnlyButton.frame = CGRect(x: btnX, y: phoneOnlyBtnY, width: btnW, height: btnH)
        allComputersButton.frame = CGRect(x: btnX, y: allBtnY, width: btnW, height: btnH)

        let scrollBottom = phoneOnlyBtnY - 12
        scroll.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: max(0, scrollBottom))

        let colW = min(440, max(0, view.bounds.width - 2 * pad))
        let colX = ((view.bounds.width - colW) / 2).rounded()
        var y: CGFloat = 20

        iconWrap.frame = CGRect(x: ((view.bounds.width - 56) / 2).rounded(), y: y, width: 56, height: 56)
        iconView.frame = CGRect(x: 13, y: 13, width: 30, height: 30)
        y = iconWrap.frame.maxY + 14

        let titleH = titleLabel.measurable.height(fitting: colW)
        titleLabel.frame = CGRect(x: colX, y: y, width: colW, height: titleH)
        y = titleLabel.frame.maxY + 20

        let cardInset: CGFloat = 16
        let innerW = max(0, colW - 2 * cardInset)

        let pTitleH = phoneOnlyTitle.measurable.height(fitting: innerW)
        let pBodyH = phoneOnlyBody.measurable.height(fitting: innerW)
        phoneOnlyTitle.frame = CGRect(x: cardInset, y: cardInset, width: innerW, height: pTitleH)
        phoneOnlyBody.frame = CGRect(x: cardInset, y: phoneOnlyTitle.frame.maxY + 4, width: innerW, height: pBodyH)
        phoneOnlyCard.frame = CGRect(x: colX, y: y, width: colW, height: phoneOnlyBody.frame.maxY + cardInset)
        y = phoneOnlyCard.frame.maxY + 12

        let aTitleH = allTitle.measurable.height(fitting: innerW)
        let aBodyH = allBody.measurable.height(fitting: innerW)
        let tBodyH = trustBody.measurable.height(fitting: innerW)
        allTitle.frame = CGRect(x: cardInset, y: cardInset, width: innerW, height: aTitleH)
        allBody.frame = CGRect(x: cardInset, y: allTitle.frame.maxY + 4, width: innerW, height: aBodyH)
        trustBody.frame = CGRect(x: cardInset, y: allBody.frame.maxY + 10, width: innerW, height: tBodyH)
        allCard.frame = CGRect(x: colX, y: y, width: colW, height: trustBody.frame.maxY + cardInset)

        scroll.contentSize = CGSize(width: view.bounds.width, height: allCard.frame.maxY + 20)
    }

    @objc private func dismissPhoneOnly() {
        choose(.phoneOnly)
    }

    private func choose(_ choice: Choice) {
        guard !decided else { return }
        decided = true
        dismiss(animated: true) { [onChoice] in
            onChoice(choice)
        }
    }
}
#endif
