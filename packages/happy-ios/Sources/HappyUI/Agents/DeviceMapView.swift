#if canImport(UIKit)
import HappyCore
import HappyIcons
import HappyLayout
import UIKit

/// Visual device map drawn with UIKit tiles and Core Animation (`CAShapeLayer`)
/// arrows. Layout comes strictly from `DeviceMapLayout` — this view performs
/// zero coordinate arithmetic of its own.
///
/// Motion: existing tiles keep their slots; a newly-appearing tile glides once
/// into its slot (skipped under Reduce Motion).
final class DeviceMapView: UIView, UIGestureRecognizerDelegate {
    enum DisplayState: Equatable {
        case loading
        case unavailable(String)
        case failed(String)
        case ready(DeviceGraph, canLink: Bool)
    }

    var onSelectPair: ((DeviceID, DeviceID) -> Void)?
    var onOpenTileSettings: ((DeviceTile) -> Void)?
    var onTapAddComputer: (() -> Void)?
    var onTapRetry: (() -> Void)?
    var onTapLinkOutside: ((DeviceTile) -> Void)?
    var onRetryFailedChange: ((PendingDeviceChange) -> Void)?
    var onCancelFailedChange: ((PendingDeviceChange) -> Void)?
    var now: () -> Date = { Date() }

    private(set) var displayState: DisplayState = .loading
    private(set) var selectedDeviceId: DeviceID?
    var highlightedDeviceId: DeviceID? {
        didSet {
            if highlightedDeviceId != oldValue { updateTileAppearances() }
        }
    }

    private var currentLayout: DeviceMapLayout?
    private let cardBackground = UIView()
    private let arrowsContainer = CALayer()
    private(set) var arrowLayers: [CAShapeLayer] = []
    private(set) var arrowHitButtons: [UIButton] = []
    private var badgeViews: [UIView] = []
    private var placeholderViews: [UIView] = []
    private var tileViews: [DeviceID: DeviceTileView] = [:]
    private var knownTileIds: Set<DeviceID> = []
    private var hasLaidOutReady = false
    var accessibilityTileViews: [UIControl] { Array(tileViews.values) + Array(stripTileViews.values) }

    private let messageLabel = StyledLabel(style: TextStyles.itemSubtitle, color: Palette.textSecondary, alignment: .center)
    private let ctaButton = RoundButton(title: Strings.Devices.addComputer, size: .normal, display: .filled)
    private let selectionBar = SelectionHintBar()
    private var bannerViews: [UIView] = []
    private let stripDivider = UIView()
    private let stripHeaderLabel = StyledLabel(style: TextStyles.groupHeader, color: Palette.groupedSectionTitle)
    private var stripTileViews: [DeviceID: DeviceTileView] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "device-map"

        cardBackground.backgroundColor = UIColor(Palette.surface)
        cardBackground.layer.cornerRadius = SettingsLayout.Metrics.radius
        cardBackground.layer.borderWidth = 1 / UIScreen.main.scale
        cardBackground.clipsToBounds = true
        addSubview(cardBackground)

        cardBackground.layer.addSublayer(arrowsContainer)

        let bgTap = UITapGestureRecognizer(target: self, action: #selector(handleBackgroundTap))
        bgTap.cancelsTouchesInView = false
        bgTap.delegate = self
        cardBackground.addGestureRecognizer(bgTap)

        messageLabel.isHidden = true
        cardBackground.addSubview(messageLabel)

        ctaButton.isHidden = true
        ctaButton.accessibilityIdentifier = "device-map-cta"
        ctaButton.onTap = { [weak self] in self?.handleCTA() }
        cardBackground.addSubview(ctaButton)

        selectionBar.isHidden = true
        selectionBar.onTapDetails = { [weak self] in
            guard let self, let id = self.selectedDeviceId, case .ready(let graph, _) = self.displayState,
                  let tile = graph.device(id) else { return }
            self.selectedDeviceId = nil
            self.updateTileAppearances()
            self.onOpenTileSettings?(tile)
        }
        cardBackground.addSubview(selectionBar)

        stripDivider.backgroundColor = UIColor(Palette.itemDivider)
        stripDivider.isHidden = true
        cardBackground.addSubview(stripDivider)

        stripHeaderLabel.string = Strings.Devices.notLinkedStrip
        stripHeaderLabel.isHidden = true
        cardBackground.addSubview(stripHeaderLabel)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.applyDynamicColors()
        }
        applyDynamicColors()
        apply(state: .loading)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func apply(state: DisplayState) {
        guard state != displayState || currentLayout == nil else { return }
        displayState = state
        if case .ready(let graph, _) = state {
            if let sel = selectedDeviceId, graph.device(sel) == nil {
                selectedDeviceId = nil
            }
        } else {
            selectedDeviceId = nil
        }
        rebuildSubviews()
        setNeedsLayout()
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        computeLayout(forWidth: width).totalHeight
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: preferredHeight(forWidth: size.width))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        guard width > 0 else { return }
        cardBackground.frame = bounds
        let layout = computeLayout(forWidth: width)
        currentLayout = layout
        applyLayout(layout)
    }

    // MARK: Building & Layout

    private func rebuildSubviews() {
        // Clear dynamic banners.
        for view in bannerViews { view.removeFromSuperview() }
        bannerViews.removeAll()

        switch displayState {
        case .loading:
            clearTilesAndArrows()
            messageLabel.isHidden = true
            ctaButton.isHidden = true
            selectionBar.isHidden = true
            stripDivider.isHidden = true
            stripHeaderLabel.isHidden = true
            ensurePlaceholders(count: 3)

        case .unavailable(let text):
            clearTilesAndArrows()
            clearPlaceholders()
            messageLabel.string = text
            messageLabel.isHidden = false
            ctaButton.isHidden = true
            selectionBar.isHidden = true
            stripDivider.isHidden = true
            stripHeaderLabel.isHidden = true

        case .failed(let text):
            clearTilesAndArrows()
            clearPlaceholders()
            messageLabel.string = text
            messageLabel.isHidden = false
            ctaButton.title = Strings.Devices.retry
            ctaButton.isHidden = false
            selectionBar.isHidden = true
            stripDivider.isHidden = true
            stripHeaderLabel.isHidden = true

        case .ready(let graph, let canLink):
            clearPlaceholders()
            let onlyThis = graph.computersInFlow.isEmpty && graph.otherPhonesInFlow.isEmpty && graph.outsideFlow.isEmpty
            if onlyThis {
                clearStripTiles()
                clearArrows()
                if let thisTile = graph.thisDevice {
                    syncFlowTiles([thisTile])
                }
                messageLabel.string = Strings.Devices.onlyThisDeviceNote
                messageLabel.isHidden = false
                ctaButton.title = Strings.Devices.addComputer
                ctaButton.isHidden = false
                selectionBar.isHidden = true
                stripDivider.isHidden = true
                stripHeaderLabel.isHidden = true
            } else {
                messageLabel.isHidden = true
                ctaButton.isHidden = true
                var flowDevices: [DeviceTile] = []
                if let thisTile = graph.thisDevice { flowDevices.append(thisTile) }
                flowDevices.append(contentsOf: graph.otherPhonesInFlow)
                flowDevices.append(contentsOf: graph.computersInFlow)
                syncFlowTiles(flowDevices)
                syncStripTiles(graph.outsideFlow)

                if let selectedId = selectedDeviceId, let selectedTile = graph.device(selectedId) {
                    selectionBar.configure(deviceName: selectedTile.name)
                    selectionBar.isHidden = false
                } else {
                    selectionBar.isHidden = true
                }

                // Banners: agent cannot link, pending changes, failed changes.
                if !canLink {
                    let banner = MapInfoBannerView(
                        icon: .ionicons("alert-circle-outline"),
                        tint: Palette.warningText,
                        text: Strings.Devices.cantLink
                    )
                    banner.accessibilityIdentifier = "device-map-cant-link"
                    cardBackground.addSubview(banner)
                    bannerViews.append(banner)
                }

                for failed in graph.failedChanges {
                    let nameA = graph.computer(failed.a)?.name ?? failed.a
                    let nameB = graph.computer(failed.b)?.name ?? failed.b
                    let reasonText = Strings.Devices.linkFailureReason(failed.failure?.reason ?? "failed")
                    let banner = MapFailedBannerView(
                        title: Strings.Devices.failTitle(nameA, nameB),
                        reason: reasonText,
                        onRetry: { [weak self] in self?.onRetryFailedChange?(failed) },
                        onCancel: { [weak self] in self?.onCancelFailedChange?(failed) }
                    )
                    banner.accessibilityIdentifier = "device-map-failed:\(failed.a):\(failed.b)"
                    cardBackground.addSubview(banner)
                    bannerViews.append(banner)
                }

                let waitingChanges = graph.pending.filter { $0.failure == nil && !$0.waitingFor.isEmpty }
                if !waitingChanges.isEmpty {
                    let waitingIds = Array(Set(waitingChanges.flatMap(\.waitingFor))).sorted()
                    let names = waitingIds.map { graph.computer($0)?.name ?? $0 }
                    let banner = MapInfoBannerView(
                        icon: .ionicons("time-outline"),
                        tint: Palette.warningText,
                        text: Strings.Devices.waitsForOnline(Strings.Devices.joinNames(names))
                    )
                    banner.accessibilityIdentifier = "device-map-pending-banner"
                    cardBackground.addSubview(banner)
                    bannerViews.append(banner)
                }

                let hasStrip = !graph.outsideFlow.isEmpty
                stripDivider.isHidden = !hasStrip
                stripHeaderLabel.isHidden = !hasStrip
            }
        }
        updateTileAppearances()
    }

    private func computeLayout(forWidth width: CGFloat) -> DeviceMapLayout {
        let innerW = max(0, width - 2 * DeviceMapLayout.Metrics.pad)
        switch displayState {
        case .loading:
            return DeviceMapLayout(width: width, mode: .loading)
        case .unavailable:
            let h = messageLabel.measurable.height(fitting: innerW)
            return DeviceMapLayout(width: width, mode: .unavailable(messageHeight: h))
        case .failed:
            let h = messageLabel.measurable.height(fitting: innerW)
            return DeviceMapLayout(width: width, mode: .failed(messageHeight: h))
        case .ready(let graph, _):
            let onlyThis = graph.computersInFlow.isEmpty && graph.otherPhonesInFlow.isEmpty && graph.outsideFlow.isEmpty
            if onlyThis, let thisTile = graph.thisDevice {
                let noteH = messageLabel.measurable.height(fitting: innerW)
                return DeviceMapLayout(width: width, mode: .onlyThisDevice(thisDeviceId: thisTile.id.stableKey, noteHeight: noteH))
            }
            let arrowInputs: [DeviceMapLayout.ArrowInput] = graph.arrows.compactMap { arrow in
                guard arrow.isVisibleOnMap else { return nil }
                let dir: DeviceMapLayout.Direction
                let isPhone: Bool
                switch arrow.kind {
                case .phoneToComputer:
                    dir = .forward
                    isPhone = true
                case .computerPair:
                    isPhone = false
                    switch arrow.drawnDirection {
                    case .both: dir = .both
                    case .aControlsB: dir = .forward
                    case .bControlsA: dir = .backward
                    case .none: dir = .both // dashed pending unlink shows both-end dashed line
                    }
                }
                return DeviceMapLayout.ArrowInput(
                    id: "\(arrow.from.stableKey)->\(arrow.to.stableKey)",
                    fromId: arrow.from.stableKey,
                    toId: arrow.to.stableKey,
                    direction: dir,
                    isPending: arrow.isPending,
                    isFailed: arrow.failure != nil,
                    isPhoneArrow: isPhone
                )
            }
            let selH: CGFloat = selectionBar.isHidden ? 0 : selectionBar.sizeThatFits(CGSize(width: innerW, height: .greatestFiniteMagnitude)).height
            let bannerHs = bannerViews.map { $0.sizeThatFits(CGSize(width: innerW, height: .greatestFiniteMagnitude)).height }
            let input = DeviceMapLayout.ReadyInput(
                thisDeviceId: graph.thisDeviceId.stableKey,
                otherPhoneIds: graph.otherPhonesInFlow.map(\.id.stableKey),
                computerIds: graph.computersInFlow.map(\.id.stableKey),
                arrows: arrowInputs,
                outsideFlowIds: graph.outsideFlow.map(\.id.stableKey),
                selectionBarHeight: selH,
                bannerHeights: bannerHs
            )
            return DeviceMapLayout(width: width, mode: .ready(input))
        }
    }

    private func applyLayout(_ layout: DeviceMapLayout) {
        for (idx, rect) in layout.placeholders.enumerated() where idx < placeholderViews.count {
            placeholderViews[idx].frame = rect
        }

        if let msgRect = layout.messageFrame { messageLabel.frame = msgRect }
        if let ctaRect = layout.ctaButtonFrame { ctaButton.frame = ctaRect }
        if let selRect = layout.selectionBarFrame { selectionBar.frame = selRect }
        for (idx, rect) in layout.bannerFrames.enumerated() where idx < bannerViews.count {
            bannerViews[idx].frame = rect
        }
        if let divRect = layout.stripDividerFrame { stripDivider.frame = divRect }
        if let hdrRect = layout.stripHeaderFrame { stripHeaderLabel.frame = hdrRect }

        // Place flow tiles; newly added tiles glide once into place (nothing jumps).
        let shouldAnimateNew = hasLaidOutReady && !UIAccessibility.isReduceMotionEnabled
        for tileFrame in layout.tiles {
            guard let (id, view) = tileViews.first(where: { $0.key.stableKey == tileFrame.id }) else { continue }
            let isNew = !knownTileIds.contains(id)
            knownTileIds.insert(id)
            if isNew && shouldAnimateNew {
                view.frame = tileFrame.frame
                view.alpha = 0
                view.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
                UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0.2) {
                    view.alpha = 1
                    view.transform = .identity
                }
            } else {
                view.frame = tileFrame.frame
            }
        }
        if case .ready = displayState { hasLaidOutReady = true }

        // Place outside-the-flow strip tiles.
        for tileFrame in layout.stripTiles {
            guard let (_, view) = stripTileViews.first(where: { $0.key.stableKey == tileFrame.id }) else { continue }
            view.frame = tileFrame.frame
        }

        // Draw arrows with Core Animation layers.
        drawArrows(layout.arrows)
    }

    private func drawArrows(_ geometries: [DeviceMapLayout.ArrowGeometry]) {
        clearArrows()
        guard case .ready(let graph, _) = displayState else { return }

        for geom in geometries {
            let color: UIColor
            if geom.isFailed {
                color = UIColor(Palette.textDestructive)
            } else if geom.isPending {
                color = UIColor(Palette.warningText)
            } else if geom.isPhoneArrow {
                color = UIColor.secondaryLabel
            } else {
                color = UIColor(Palette.radioActive)
            }
            let strokeCGColor = color.resolvedColor(with: traitCollection).cgColor

            let linePath = UIBezierPath()
            linePath.move(to: geom.start)
            if let ctrl = geom.control {
                linePath.addQuadCurve(to: geom.end, controlPoint: ctrl)
            } else {
                linePath.addLine(to: geom.end)
            }

            let shaftLayer = CAShapeLayer()
            shaftLayer.path = linePath.cgPath
            shaftLayer.fillColor = nil
            shaftLayer.strokeColor = strokeCGColor
            shaftLayer.lineWidth = 2.2
            shaftLayer.lineCap = .round
            if geom.isPending || geom.isFailed {
                shaftLayer.lineDashPattern = [5, 4]
            }
            arrowsContainer.addSublayer(shaftLayer)
            arrowLayers.append(shaftLayer)

            // Arrowheads as crisp solid strokes (never dashed even on pending arrows).
            if geom.headAtEnd != nil || geom.headAtStart != nil {
                let headPath = UIBezierPath()
                if let head = geom.headAtEnd {
                    headPath.move(to: head.0)
                    headPath.addLine(to: geom.end)
                    headPath.addLine(to: head.1)
                }
                if let head = geom.headAtStart {
                    headPath.move(to: head.0)
                    headPath.addLine(to: geom.start)
                    headPath.addLine(to: head.1)
                }
                let headLayer = CAShapeLayer()
                headLayer.path = headPath.cgPath
                headLayer.fillColor = nil
                headLayer.strokeColor = strokeCGColor
                headLayer.lineWidth = 2.2
                headLayer.lineCap = .round
                headLayer.lineJoin = .round
                arrowsContainer.addSublayer(headLayer)
                arrowLayers.append(headLayer)
            }

            // Pending clock or failed alert badge at midpoint.
            if geom.isPending || geom.isFailed {
                let badge = UIView(frame: geom.badge)
                badge.backgroundColor = UIColor(Palette.surface)
                badge.layer.cornerRadius = geom.badge.width / 2
                badge.layer.borderWidth = 1.2
                badge.layer.borderColor = strokeCGColor
                badge.isUserInteractionEnabled = false
                let iconName = geom.isFailed ? "alert-circle-outline" : "time-outline"
                let glyph = IconView(.ionicons(iconName), size: 12, tint: geom.isFailed ? Palette.textDestructive : Palette.warningText)
                glyph.frame = CGRect(x: 4, y: 4, width: 12, height: 12)
                badge.addSubview(glyph)
                cardBackground.addSubview(badge)
                badgeViews.append(badge)
            }

            // Accessible tap target at arrow midpoint (announces pair, direction, and pending/failed state).
            if let fromTile = graph.devices.first(where: { $0.id.stableKey == geom.fromId }),
               let toTile = graph.devices.first(where: { $0.id.stableKey == geom.toId }) {
                let hit = UIButton(type: .custom)
                hit.frame = geom.hitFrame
                hit.backgroundColor = .clear
                let aKey = fromTile.id.computerKey ?? fromTile.id.stableKey
                let bKey = toTile.id.computerKey ?? toTile.id.stableKey
                let matchingArrow = graph.arrows.first { $0.from == fromTile.id && $0.to == toTile.id }
                let summary = matchingArrow.map {
                    Strings.Devices.arrowSummary($0, fromName: fromTile.name, toName: toTile.name)
                } ?? Strings.Devices.linked
                hit.accessibilityIdentifier = "device-map-arrow:\(aKey):\(bKey)"
                hit.accessibilityLabel = "\(fromTile.name) & \(toTile.name), \(summary)"
                hit.accessibilityTraits = .button
                hit.addAction(UIAction { [weak self] _ in
                    self?.selectedDeviceId = nil
                    self?.updateTileAppearances()
                    self?.onSelectPair?(fromTile.id, toTile.id)
                }, for: .touchUpInside)
                cardBackground.addSubview(hit)
                arrowHitButtons.append(hit)
            }
        }
    }

    // MARK: Subview synchronization

    private func syncFlowTiles(_ tiles: [DeviceTile]) {
        let validIds = Set(tiles.map(\.id))
        for (id, view) in tileViews where !validIds.contains(id) {
            view.removeFromSuperview()
            tileViews.removeValue(forKey: id)
        }
        for tile in tiles {
            let view: DeviceTileView
            if let existing = tileViews[tile.id] {
                view = existing
            } else {
                view = DeviceTileView(showsLinkButton: false)
                view.onTap = { [weak self] in self?.handleTileTap(tile) }
                cardBackground.addSubview(view)
                tileViews[tile.id] = view
            }
            view.onTap = { [weak self] in self?.handleTileTap(tile) }
            view.configure(tile: tile, statusText: statusLine(for: tile))
        }
    }

    private func syncStripTiles(_ tiles: [DeviceTile]) {
        let validIds = Set(tiles.map(\.id))
        for (id, view) in stripTileViews where !validIds.contains(id) {
            view.removeFromSuperview()
            stripTileViews.removeValue(forKey: id)
        }
        for tile in tiles {
            let view: DeviceTileView
            if let existing = stripTileViews[tile.id] {
                view = existing
            } else {
                view = DeviceTileView(showsLinkButton: true)
                cardBackground.addSubview(view)
                stripTileViews[tile.id] = view
            }
            view.onTap = { [weak self] in self?.onOpenTileSettings?(tile) }
            view.onTapLink = { [weak self] in self?.onTapLinkOutside?(tile) }
            view.configure(tile: tile, statusText: statusLine(for: tile))
        }
    }

    private func handleTileTap(_ tile: DeviceTile) {
        guard case .ready(let graph, _) = displayState else { return }
        if graph.devices.count <= 1 {
            onOpenTileSettings?(tile)
            return
        }
        if let first = selectedDeviceId {
            selectedDeviceId = nil
            rebuildSubviews()
            setNeedsLayout()
            superview?.setNeedsLayout()
            if first == tile.id {
                onOpenTileSettings?(tile)
            } else {
                onSelectPair?(first, tile.id)
            }
        } else {
            selectedDeviceId = tile.id
            rebuildSubviews()
            setNeedsLayout()
            superview?.setNeedsLayout()
        }
    }

    @objc private func handleBackgroundTap() {
        guard selectedDeviceId != nil else { return }
        selectedDeviceId = nil
        rebuildSubviews()
        setNeedsLayout()
        superview?.setNeedsLayout()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view, current !== cardBackground {
            if current is UIControl { return false }
            view = current.superview
        }
        return true
    }

    private func handleCTA() {
        switch displayState {
        case .failed: onTapRetry?()
        default: onTapAddComputer?()
        }
    }

    private func updateTileAppearances() {
        for (id, view) in tileViews {
            view.isSelectedTile = (id == selectedDeviceId) || (id == highlightedDeviceId)
        }
    }

    private func applyDynamicColors() {
        cardBackground.layer.borderColor = UIColor(Palette.itemDivider).cgColor
        for view in tileViews.values { view.applyDynamicColors() }
        for view in stripTileViews.values { view.applyDynamicColors() }
        if let layout = currentLayout {
            drawArrows(layout.arrows)
        }
    }

    private func statusLine(for tile: DeviceTile) -> String {
        if tile.isThisDevice {
            return UIDevice.current.userInterfaceIdiom == .pad ? Strings.Devices.thisTablet : Strings.Devices.thisPhone
        }
        if tile.id.isPhone {
            return Strings.Devices.phoneKind(platform: {
                if case .phone(let p) = tile.kind { return p }
                return "other"
            }())
        }
        if tile.online {
            return Strings.Devices.status(online: true)
        }
        if let since = tile.since {
            let age = DetailFormat.age(since: Double(since), now: now().timeIntervalSince1970 * 1000)
            return Strings.Devices.seenAgo(Strings.UserProfile.ago(age).lowercased())
        }
        return Strings.Devices.status(online: false)
    }

    private func ensurePlaceholders(count: Int) {
        while placeholderViews.count < count {
            let box = UIView()
            box.backgroundColor = UIColor(Palette.surfaceHigh)
            box.layer.cornerRadius = DeviceMapLayout.Metrics.tileCornerRadius
            cardBackground.addSubview(box)
            placeholderViews.append(box)
        }
    }

    private func clearPlaceholders() {
        for view in placeholderViews { view.removeFromSuperview() }
        placeholderViews.removeAll()
    }

    private func clearArrows() {
        for layer in arrowLayers { layer.removeFromSuperlayer() }
        arrowLayers.removeAll()
        for btn in arrowHitButtons { btn.removeFromSuperview() }
        arrowHitButtons.removeAll()
        for badge in badgeViews { badge.removeFromSuperview() }
        badgeViews.removeAll()
    }

    private func clearStripTiles() {
        for view in stripTileViews.values { view.removeFromSuperview() }
        stripTileViews.removeAll()
    }

    private func clearTilesAndArrows() {
        clearArrows()
        clearStripTiles()
        for view in tileViews.values { view.removeFromSuperview() }
        tileViews.removeAll()
    }
}

// MARK: Tile View

private final class DeviceTileView: UIControl {
    var onTap: (() -> Void)?
    var onTapLink: (() -> Void)?
    var isSelectedTile: Bool = false {
        didSet {
            accessibilityTraits = isSelectedTile ? [.button, .selected] : .button
            applyDynamicColors()
        }
    }

    private let showsLinkButton: Bool
    private let iconView = IconView(nil, size: 22)
    private let nameLabel = UILabel()
    private let statusLabel = UILabel()
    private var linkButton: UIButton?
    private var isOnline = false
    private var isThisDevice = false
    private var isPhone = false

    init(showsLinkButton: Bool) {
        self.showsLinkButton = showsLinkButton
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .button
        backgroundColor = UIColor(Palette.surfaceHigh)
        layer.cornerRadius = DeviceMapLayout.Metrics.tileCornerRadius
        layer.borderWidth = 1

        addSubview(iconView)

        nameLabel.font = LegacyFonts.font(.semiBold, size: 12)
        nameLabel.textColor = UIColor(Palette.text)
        nameLabel.textAlignment = .center
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.isUserInteractionEnabled = false
        addSubview(nameLabel)

        statusLabel.font = LegacyFonts.font(.regular, size: 10.5)
        statusLabel.textAlignment = .center
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.isUserInteractionEnabled = false
        addSubview(statusLabel)

        if showsLinkButton {
            let button = UIButton(type: .system)
            button.setTitle(Strings.Devices.linkAction, for: .normal)
            button.titleLabel?.font = LegacyFonts.font(.semiBold, size: 11)
            button.setTitleColor(UIColor(Palette.radioActive), for: .normal)
            button.backgroundColor = UIColor(Palette.surface)
            button.layer.cornerRadius = 8
            button.addAction(UIAction { [weak self] _ in self?.onTapLink?() }, for: .touchUpInside)
            addSubview(button)
            linkButton = button
            accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: Strings.Devices.linkAction) { [weak self] _ in
                    self?.onTapLink?()
                    return true
                },
            ]
        }

        addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)
        applyDynamicColors()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(tile: DeviceTile, statusText: String) {
        isOnline = tile.online
        isThisDevice = tile.isThisDevice
        isPhone = tile.id.isPhone
        nameLabel.text = tile.name
        statusLabel.text = statusText
        accessibilityIdentifier = "device-map-tile:\(tile.id.stableKey)"
        accessibilityLabel = "\(tile.name), \(statusText)"
        linkButton?.accessibilityIdentifier = "device-map-link:\(tile.id.stableKey)"

        switch tile.kind {
        case .phone:
            iconView.icon = .ionicons("phone-portrait-outline")
            iconView.tintColor = UIColor(tile.isThisDevice ? Palette.radioActive : Palette.textSecondary)
        case .computer(let kind):
            switch kind {
            case .mac: iconView.icon = .ionicons("laptop-outline")
            case .windows: iconView.icon = .ionicons("desktop-outline")
            case .linux: iconView.icon = .ionicons("terminal-outline")
            case .other: iconView.icon = .ionicons("hardware-chip-outline")
            }
            iconView.tintColor = UIColor(tile.online ? Palette.text : Palette.textSecondary)
        }
        applyDynamicColors()
    }

    func applyDynamicColors() {
        if isSelectedTile {
            layer.borderWidth = 2
            layer.borderColor = UIColor(Palette.radioActive).cgColor
        } else if isThisDevice {
            layer.borderWidth = 1.5
            layer.borderColor = UIColor(Palette.radioActive).withAlphaComponent(0.45).cgColor
        } else {
            layer.borderWidth = 1
            layer.borderColor = UIColor(Palette.itemDivider).cgColor
        }
        statusLabel.textColor = isThisDevice
            ? UIColor(Palette.radioActive)
            : (isPhone ? UIColor(Palette.textSecondary) : (isOnline ? UIColor(Palette.statusConnected) : UIColor(Palette.textSecondary)))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let parts = DeviceMapLayout.TileParts(size: bounds.size, showsLinkButton: showsLinkButton)
        iconView.frame = parts.icon
        nameLabel.frame = parts.name
        statusLabel.frame = parts.status
        if let rect = parts.linkButton { linkButton?.frame = rect }
    }
}

// MARK: Inline Bars & Banners

private final class SelectionHintBar: UIView {
    var onTapDetails: (() -> Void)?
    private let label = StyledLabel(style: TextStyles.groupFooter, color: Palette.textSecondary)
    private let detailsButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(Palette.surfaceHigh)
        layer.cornerRadius = 12
        addSubview(label)
        detailsButton.setTitle(Strings.Devices.detailsButton, for: .normal)
        detailsButton.titleLabel?.font = LegacyFonts.font(.semiBold, size: 13)
        detailsButton.setTitleColor(UIColor(Palette.radioActive), for: .normal)
        detailsButton.accessibilityIdentifier = "device-map-tile-settings-button"
        detailsButton.addAction(UIAction { [weak self] _ in self?.onTapDetails?() }, for: .touchUpInside)
        addSubview(detailsButton)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(deviceName: String) {
        label.string = "\(deviceName) · \(Strings.Devices.tapAnotherHint)"
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let btnW = detailsButton.sizeThatFits(.zero).width + 16
        let textW = max(0, size.width - 24 - btnW - 8)
        let textH = label.measurable.height(fitting: textW)
        return CGSize(width: size.width, height: max(38, textH + 16))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let btnSize = detailsButton.sizeThatFits(.zero)
        let btnW = btnSize.width + 12
        detailsButton.frame = CGRect(x: bounds.width - 10 - btnW, y: (bounds.height - 30) / 2, width: btnW, height: 30)
        let textW = max(0, detailsButton.frame.minX - 18)
        let textH = label.measurable.height(fitting: textW)
        label.frame = CGRect(x: 12, y: (bounds.height - textH) / 2, width: textW, height: textH)
    }
}

private final class MapInfoBannerView: UIView {
    private let iconView: IconView
    private let label = StyledLabel(style: TextStyles.groupFooter, color: Palette.text)

    init(icon: Icon, tint: ColorToken, text: String) {
        iconView = IconView(icon, size: 16, tint: tint)
        super.init(frame: .zero)
        backgroundColor = UIColor(Palette.surfaceHigh)
        layer.cornerRadius = 12
        label.string = text
        addSubview(iconView)
        addSubview(label)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let textW = max(0, size.width - 42)
        let textH = label.measurable.height(fitting: textW)
        return CGSize(width: size.width, height: max(38, textH + 16))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        iconView.frame = CGRect(x: 12, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let textW = max(0, bounds.width - 44)
        let textH = label.measurable.height(fitting: textW)
        label.frame = CGRect(x: 34, y: (bounds.height - textH) / 2, width: textW, height: textH)
    }
}

private final class MapFailedBannerView: UIView {
    private let iconView = IconView(.ionicons("alert-circle-outline"), size: 18, tint: Palette.textDestructive)
    private let titleLabel = StyledLabel(style: TextStyles.itemSubtitle, color: Palette.textDestructive)
    private let reasonLabel = StyledLabel(style: TextStyles.groupFooter, color: Palette.textSecondary)
    private let retryButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)

    init(title: String, reason: String, onRetry: @escaping () -> Void, onCancel: @escaping () -> Void) {
        super.init(frame: .zero)
        backgroundColor = UIColor(Palette.surfaceHigh)
        layer.cornerRadius = 12
        layer.borderWidth = 1
        layer.borderColor = UIColor(Palette.textDestructive).withAlphaComponent(0.35).cgColor

        titleLabel.string = title
        reasonLabel.string = reason
        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(reasonLabel)

        retryButton.setTitle(Strings.Devices.tryAgain, for: .normal)
        retryButton.titleLabel?.font = LegacyFonts.font(.semiBold, size: 13)
        retryButton.setTitleColor(UIColor(Palette.radioActive), for: .normal)
        retryButton.accessibilityIdentifier = "device-map-failed-retry"
        retryButton.addAction(UIAction { _ in onRetry() }, for: .touchUpInside)
        addSubview(retryButton)

        cancelButton.setTitle(Strings.Devices.cancelChange, for: .normal)
        cancelButton.titleLabel?.font = LegacyFonts.font(.regular, size: 13)
        cancelButton.setTitleColor(UIColor(Palette.textSecondary), for: .normal)
        cancelButton.accessibilityIdentifier = "device-map-failed-cancel"
        cancelButton.addAction(UIAction { _ in onCancel() }, for: .touchUpInside)
        addSubview(cancelButton)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let textW = max(0, size.width - 46)
        let titleH = titleLabel.measurable.height(fitting: textW)
        let reasonH = reasonLabel.measurable.height(fitting: textW)
        return CGSize(width: size.width, height: 10 + titleH + 2 + reasonH + 8 + 28 + 10)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        iconView.frame = CGRect(x: 12, y: 12, width: 18, height: 18)
        let textW = max(0, bounds.width - 48)
        let titleH = titleLabel.measurable.height(fitting: textW)
        let reasonH = reasonLabel.measurable.height(fitting: textW)
        titleLabel.frame = CGRect(x: 36, y: 10, width: textW, height: titleH)
        reasonLabel.frame = CGRect(x: 36, y: titleLabel.frame.maxY + 2, width: textW, height: reasonH)
        let btnY = reasonLabel.frame.maxY + 8
        let retryW = retryButton.sizeThatFits(.zero).width + 4
        let cancelW = cancelButton.sizeThatFits(.zero).width + 4
        retryButton.frame = CGRect(x: 36, y: btnY, width: retryW, height: 28)
        cancelButton.frame = CGRect(x: retryButton.frame.maxX + 16, y: btnY, width: cancelW, height: 28)
    }
}
#endif
