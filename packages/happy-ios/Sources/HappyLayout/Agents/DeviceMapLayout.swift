import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Pure, deterministic manual frame layout for `DeviceMapView` (Settings › Devices).
/// Computes every tile frame, arrow endpoints/control point, arrowhead wings,
/// pending/failed badge centers, banners, and the "Not linked" outside-the-flow strip.
public struct DeviceMapLayout: Equatable, Sendable {
    public enum Metrics {
        public static let pad: CGFloat = 16
        public static let defaultTileWidth: CGFloat = 96
        public static let minTileWidth: CGFloat = 76
        public static let tileHeight: CGFloat = 76
        public static let tileCornerRadius: CGFloat = 14
        public static let phonesRowGap: CGFloat = 34
        public static let singleComputerGap: CGFloat = 56
        public static let pairTriangleGap: CGFloat = 64
        public static let ringThreeCenterOffset: CGFloat = 160
        public static let ringThreeBottomOffset: CGFloat = 284
        public static let arrowMargin: CGFloat = 5
        public static let minAnchorSpacing: CGFloat = 18
        public static let anchorEdgeInset: CGFloat = 10
        public static let arrowHeadLength: CGFloat = 8
        public static let arrowHeadAngle: CGFloat = 0.46 // ~26 degrees
        public static let arrowCurveOffset: CGFloat = 46
        public static let badgeSize: CGFloat = 20
        public static let arrowHitSize: CGFloat = 44
        public static let loadingHeight: CGFloat = 264
        public static let sectionGap: CGFloat = 12
        public static let bannerGap: CGFloat = 8
        public static let stripHeaderHeight: CGFloat = 18
        public static let stripItemWidth: CGFloat = 108
        public static let stripItemHeight: CGFloat = 106
        public static let stripItemGap: CGFloat = 10
        public static let ctaButtonHeight: CGFloat = 44
        public static let ctaButtonMaxWidth: CGFloat = 220
    }

    public enum Direction: Equatable, Sendable {
        case both
        case forward   // from -> to
        case backward  // to -> from
        case none
    }

    public struct ArrowInput: Equatable, Sendable {
        public var id: String
        public var fromId: String
        public var toId: String
        public var direction: Direction
        public var isPending: Bool
        public var isFailed: Bool
        public var isPhoneArrow: Bool

        public init(id: String, fromId: String, toId: String, direction: Direction,
                    isPending: Bool = false, isFailed: Bool = false, isPhoneArrow: Bool = false) {
            self.id = id
            self.fromId = fromId
            self.toId = toId
            self.direction = direction
            self.isPending = isPending
            self.isFailed = isFailed
            self.isPhoneArrow = isPhoneArrow
        }
    }

    public struct ReadyInput: Equatable, Sendable {
        public var thisDeviceId: String
        public var otherPhoneIds: [String]
        public var computerIds: [String]
        public var arrows: [ArrowInput]
        public var outsideFlowIds: [String]
        public var selectionBarHeight: CGFloat
        public var bannerHeights: [CGFloat]

        public init(thisDeviceId: String, otherPhoneIds: [String] = [], computerIds: [String] = [],
                    arrows: [ArrowInput] = [], outsideFlowIds: [String] = [],
                    selectionBarHeight: CGFloat = 0, bannerHeights: [CGFloat] = []) {
            self.thisDeviceId = thisDeviceId
            self.otherPhoneIds = otherPhoneIds
            self.computerIds = computerIds
            self.arrows = arrows
            self.outsideFlowIds = outsideFlowIds
            self.selectionBarHeight = selectionBarHeight
            self.bannerHeights = bannerHeights
        }
    }

    public enum Mode: Equatable, Sendable {
        case loading
        case unavailable(messageHeight: CGFloat)
        case failed(messageHeight: CGFloat)
        case onlyThisDevice(thisDeviceId: String, noteHeight: CGFloat)
        case ready(ReadyInput)
    }

    public struct TileFrame: Equatable, Sendable {
        public var id: String
        public var frame: CGRect
        public var isOutsideFlow: Bool

        public init(id: String, frame: CGRect, isOutsideFlow: Bool = false) {
            self.id = id; self.frame = frame; self.isOutsideFlow = isOutsideFlow
        }
    }

    /// Sub-frames inside one tile (in the tile's own coordinate space).
    public struct TileParts: Equatable, Sendable {
        public var icon: CGRect
        public var name: CGRect
        public var status: CGRect
        public var linkButton: CGRect?

        public init(size: CGSize, showsLinkButton: Bool = false) {
            let iconSide: CGFloat = 24
            icon = CGRect(x: ((size.width - iconSide) / 2).rounded(), y: 8, width: iconSide, height: iconSide)
            let inset: CGFloat = 6
            let textW = max(0, size.width - 2 * inset)
            name = CGRect(x: inset, y: 36, width: textW, height: 17)
            status = CGRect(x: inset, y: 54, width: textW, height: 15)
            if showsLinkButton {
                let buttonH: CGFloat = 24
                linkButton = CGRect(x: inset, y: size.height - buttonH - 8, width: textW, height: buttonH)
            } else {
                linkButton = nil
            }
        }
    }

    /// Geometry for one arrow in the map view's coordinate space.
    public struct ArrowGeometry: Equatable, Sendable {
        public var id: String
        public var fromId: String
        public var toId: String
        public var start: CGPoint
        public var end: CGPoint
        /// Non-nil when the arrow curves around an intervening tile (quadratic Bezier).
        public var control: CGPoint?
        /// Two wing endpoints for the arrowhead at `end`, when `direction` includes forward.
        public var headAtEnd: (CGPoint, CGPoint)?
        /// Two wing endpoints for the arrowhead at `start`, when `direction` includes backward.
        public var headAtStart: (CGPoint, CGPoint)?
        public var midpoint: CGPoint
        public var badge: CGRect
        public var hitFrame: CGRect
        public var isPending: Bool
        public var isFailed: Bool
        public var isPhoneArrow: Bool

        public static func == (lhs: ArrowGeometry, rhs: ArrowGeometry) -> Bool {
            lhs.id == rhs.id && lhs.fromId == rhs.fromId && lhs.toId == rhs.toId &&
            lhs.start == rhs.start && lhs.end == rhs.end && lhs.control == rhs.control &&
            lhs.headAtEnd?.0 == rhs.headAtEnd?.0 && lhs.headAtEnd?.1 == rhs.headAtEnd?.1 &&
            lhs.headAtStart?.0 == rhs.headAtStart?.0 && lhs.headAtStart?.1 == rhs.headAtStart?.1 &&
            lhs.midpoint == rhs.midpoint && lhs.badge == rhs.badge && lhs.hitFrame == rhs.hitFrame &&
            lhs.isPending == rhs.isPending && lhs.isFailed == rhs.isFailed && lhs.isPhoneArrow == rhs.isPhoneArrow
        }
    }

    public var width: CGFloat
    public var canvasFrame: CGRect
    public var tiles: [TileFrame]
    public var placeholders: [CGRect]
    public var arrows: [ArrowGeometry]
    public var messageFrame: CGRect?
    public var ctaButtonFrame: CGRect?
    public var selectionBarFrame: CGRect?
    public var bannerFrames: [CGRect]
    public var stripDividerFrame: CGRect?
    public var stripHeaderFrame: CGRect?
    public var stripTiles: [TileFrame]
    public var totalHeight: CGFloat

    public init(width: CGFloat, mode: Mode) {
        typealias M = Metrics
        self.width = width
        let innerWidth = max(0, width - 2 * M.pad)
        let tileW = min(M.defaultTileWidth, max(M.minTileWidth, floor((innerWidth - 16) / 3)))
        let tileSize = CGSize(width: tileW, height: M.tileHeight)

        var tiles: [TileFrame] = []
        var placeholders: [CGRect] = []
        var arrows: [ArrowGeometry] = []
        var messageFrame: CGRect?
        var ctaButtonFrame: CGRect?
        var selectionBarFrame: CGRect?
        var bannerFrames: [CGRect] = []
        var stripDividerFrame: CGRect?
        var stripHeaderFrame: CGRect?
        var stripTiles: [TileFrame] = []
        var y: CGFloat = 0

        switch mode {
        case .loading:
            // Reserve full map height with 3 calm placeholder tile slots (triangle) so nothing jumps when data lands.
            let topX = ((width - tileSize.width) / 2).rounded()
            let leftX = (M.pad + 8).rounded()
            let rightX = (width - M.pad - 8 - tileSize.width).rounded()
            let bottomY = M.pad + tileSize.height + M.pairTriangleGap
            placeholders = [
                CGRect(x: topX, y: M.pad, width: tileSize.width, height: tileSize.height),
                CGRect(x: leftX, y: bottomY, width: tileSize.width, height: tileSize.height),
                CGRect(x: rightX, y: bottomY, width: tileSize.width, height: tileSize.height),
            ]
            canvasFrame = CGRect(x: 0, y: 0, width: width, height: max(M.loadingHeight, bottomY + tileSize.height + M.pad))
            y = canvasFrame.maxY

        case .unavailable(let msgH):
            let textH = max(22, msgH)
            let boxH = max(120, textH + 48)
            canvasFrame = CGRect(x: 0, y: 0, width: width, height: boxH)
            messageFrame = CGRect(x: M.pad, y: ((boxH - textH) / 2).rounded(), width: innerWidth, height: textH)
            y = canvasFrame.maxY

        case .failed(let msgH):
            let textH = max(22, msgH)
            let btnW = min(M.ctaButtonMaxWidth, innerWidth)
            let contentH = textH + 16 + M.ctaButtonHeight
            let boxH = max(150, contentH + 40)
            let top = ((boxH - contentH) / 2).rounded()
            canvasFrame = CGRect(x: 0, y: 0, width: width, height: boxH)
            messageFrame = CGRect(x: M.pad, y: top, width: innerWidth, height: textH)
            ctaButtonFrame = CGRect(x: ((width - btnW) / 2).rounded(), y: top + textH + 16, width: btnW, height: M.ctaButtonHeight)
            y = canvasFrame.maxY

        case .onlyThisDevice(let thisId, let noteH):
            let topY = M.pad + 8
            let tileRect = CGRect(x: ((width - tileSize.width) / 2).rounded(), y: topY, width: tileSize.width, height: tileSize.height)
            tiles = [TileFrame(id: thisId, frame: tileRect)]
            let noteY = tileRect.maxY + 14
            let textH = max(20, noteH)
            messageFrame = CGRect(x: M.pad, y: noteY, width: innerWidth, height: textH)
            let btnW = min(M.ctaButtonMaxWidth, innerWidth)
            let btnY = noteY + textH + 16
            ctaButtonFrame = CGRect(x: ((width - btnW) / 2).rounded(), y: btnY, width: btnW, height: M.ctaButtonHeight)
            canvasFrame = CGRect(x: 0, y: 0, width: width, height: max(M.loadingHeight, btnY + M.ctaButtonHeight + M.pad + 8))
            y = canvasFrame.maxY

        case .ready(let input):
            var tileById: [String: CGRect] = [:]
            var ringTop = M.pad

            // 1. Phones row above (other phones in flow).
            if !input.otherPhoneIds.isEmpty {
                let count = input.otherPhoneIds.count
                let gap: CGFloat = 12
                let phoneW = min(tileSize.width, max(M.minTileWidth, floor((innerWidth - CGFloat(max(0, count - 1)) * gap) / CGFloat(count))))
                let rowW = CGFloat(count) * phoneW + CGFloat(max(0, count - 1)) * gap
                let startX = ((width - rowW) / 2).rounded()
                for (index, phoneId) in input.otherPhoneIds.enumerated() {
                    let rect = CGRect(x: startX + CGFloat(index) * (phoneW + gap), y: M.pad, width: phoneW, height: tileSize.height)
                    tiles.append(TileFrame(id: phoneId, frame: rect))
                    tileById[phoneId] = rect
                }
                ringTop = M.pad + tileSize.height + M.phonesRowGap
            }

            // 2. Center (this device) + computers in a ring/formation around it.
            let computers = input.computerIds
            let centerX = width / 2
            var canvasBottom: CGFloat

            switch computers.count {
            case 0:
                let thisRect = Self.centered(at: CGPoint(x: centerX, y: ringTop + tileSize.height / 2), size: tileSize)
                tiles.append(TileFrame(id: input.thisDeviceId, frame: thisRect))
                tileById[input.thisDeviceId] = thisRect
                canvasBottom = thisRect.maxY + M.pad

            case 1:
                let thisRect = Self.centered(at: CGPoint(x: centerX, y: ringTop + tileSize.height / 2), size: tileSize)
                let c0Rect = Self.centered(at: CGPoint(x: centerX, y: thisRect.maxY + M.singleComputerGap + tileSize.height / 2), size: tileSize)
                tiles.append(TileFrame(id: input.thisDeviceId, frame: thisRect))
                tiles.append(TileFrame(id: computers[0], frame: c0Rect))
                tileById[input.thisDeviceId] = thisRect
                tileById[computers[0]] = c0Rect
                canvasBottom = c0Rect.maxY + M.pad

            case 2:
                let thisRect = Self.centered(at: CGPoint(x: centerX, y: ringTop + tileSize.height / 2), size: tileSize)
                let bottomY = thisRect.maxY + M.pairTriangleGap + tileSize.height / 2
                let sideInset = M.pad + 8 + tileSize.width / 2
                let c0Rect = Self.centered(at: CGPoint(x: sideInset, y: bottomY), size: tileSize)
                let c1Rect = Self.centered(at: CGPoint(x: width - sideInset, y: bottomY), size: tileSize)
                tiles.append(TileFrame(id: input.thisDeviceId, frame: thisRect))
                tiles.append(TileFrame(id: computers[0], frame: c0Rect))
                tiles.append(TileFrame(id: computers[1], frame: c1Rect))
                tileById[input.thisDeviceId] = thisRect
                tileById[computers[0]] = c0Rect
                tileById[computers[1]] = c1Rect
                canvasBottom = c0Rect.maxY + M.pad

            case 3:
                let c0Rect = Self.centered(at: CGPoint(x: centerX, y: ringTop + tileSize.height / 2), size: tileSize)
                let thisRect = Self.centered(at: CGPoint(x: centerX, y: ringTop + M.ringThreeCenterOffset), size: tileSize)
                let bottomCenterY = ringTop + M.ringThreeBottomOffset
                let sideInset = M.pad + 4 + tileSize.width / 2
                let c1Rect = Self.centered(at: CGPoint(x: sideInset, y: bottomCenterY), size: tileSize)
                let c2Rect = Self.centered(at: CGPoint(x: width - sideInset, y: bottomCenterY), size: tileSize)
                tiles.append(TileFrame(id: input.thisDeviceId, frame: thisRect))
                tiles.append(TileFrame(id: computers[0], frame: c0Rect))
                tiles.append(TileFrame(id: computers[1], frame: c1Rect))
                tiles.append(TileFrame(id: computers[2], frame: c2Rect))
                tileById[input.thisDeviceId] = thisRect
                tileById[computers[0]] = c0Rect
                tileById[computers[1]] = c1Rect
                tileById[computers[2]] = c2Rect
                canvasBottom = c1Rect.maxY + M.pad

            default:
                let rx = max(92, (innerWidth - tileSize.width) / 2)
                let ry = max(124, rx * 0.94)
                let centerY = ringTop + tileSize.height / 2 + ry
                let thisRect = Self.centered(at: CGPoint(x: centerX, y: centerY), size: tileSize)
                tiles.append(TileFrame(id: input.thisDeviceId, frame: thisRect))
                tileById[input.thisDeviceId] = thisRect
                let n = CGFloat(computers.count)
                for (index, compId) in computers.enumerated() {
                    let angle = -.pi / 2 + (2 * .pi * CGFloat(index) / n)
                    let cx = centerX + rx * cos(angle)
                    let cy = centerY + ry * sin(angle)
                    let rect = Self.centered(at: CGPoint(x: cx, y: cy), size: tileSize)
                    tiles.append(TileFrame(id: compId, frame: rect))
                    tileById[compId] = rect
                }
                canvasBottom = centerY + ry + tileSize.height / 2 + M.pad
            }

            canvasFrame = CGRect(x: 0, y: 0, width: width, height: max(M.loadingHeight, canvasBottom))
            let canvasCenter = CGPoint(x: width / 2, y: canvasFrame.midY)

            // 3. Arrow geometry with tile-edge clipping, obstacle curving, and distinct per-edge anchors.
            var drafts: [ArrowDraft] = []
            for arrow in input.arrows {
                guard arrow.direction != .none,
                      let fromRect = tileById[arrow.fromId],
                      let toRect = tileById[arrow.toId] else { continue }
                let obstacles = tileById.filter { $0.key != arrow.fromId && $0.key != arrow.toId }.map(\.value)
                drafts.append(Self.makeArrowDraft(
                    arrow,
                    fromRect: fromRect,
                    toRect: toRect,
                    obstacles: obstacles,
                    canvasCenter: canvasCenter
                ))
            }
            Self.spreadSharedEdgeAnchors(&drafts, tileById: tileById)
            arrows = drafts.map(Self.finalizeArrow)

            y = canvasFrame.maxY

            // 4. Selection bar (when user tapped one tile to pick a second).
            if input.selectionBarHeight > 0 {
                selectionBarFrame = CGRect(x: M.pad, y: y, width: innerWidth, height: input.selectionBarHeight)
                y = selectionBarFrame!.maxY + M.bannerGap
            }

            // 5. Banners (can't link, pending summary, failed changes with Try again / Cancel).
            for bannerH in input.bannerHeights where bannerH > 0 {
                let frame = CGRect(x: M.pad, y: y, width: innerWidth, height: bannerH)
                bannerFrames.append(frame)
                y = frame.maxY + M.bannerGap
            }

            // 6. Outside-the-flow "Not linked" strip.
            if !input.outsideFlowIds.isEmpty {
                y += 4
                stripDividerFrame = CGRect(x: M.pad, y: y, width: innerWidth, height: 1 / 3)
                y += 12
                stripHeaderFrame = CGRect(x: M.pad, y: y, width: innerWidth, height: M.stripHeaderHeight)
                y = stripHeaderFrame!.maxY + 10

                let columns = max(1, Int(floor((innerWidth + M.stripItemGap) / (M.stripItemWidth + M.stripItemGap))))
                let itemW = min(132, floor((innerWidth - CGFloat(columns - 1) * M.stripItemGap) / CGFloat(columns)))
                for (index, devId) in input.outsideFlowIds.enumerated() {
                    let row = index / columns
                    let col = index % columns
                    let x = M.pad + CGFloat(col) * (itemW + M.stripItemGap)
                    let itemY = y + CGFloat(row) * (M.stripItemHeight + M.stripItemGap)
                    stripTiles.append(TileFrame(
                        id: devId,
                        frame: CGRect(x: x, y: itemY, width: itemW, height: M.stripItemHeight),
                        isOutsideFlow: true
                    ))
                }
                let totalRows = (input.outsideFlowIds.count + columns - 1) / columns
                y += CGFloat(totalRows) * M.stripItemHeight + CGFloat(max(0, totalRows - 1)) * M.stripItemGap + M.pad
            } else if !bannerFrames.isEmpty || selectionBarFrame != nil {
                y += M.pad - M.bannerGap
            }
        }

        self.tiles = tiles
        self.placeholders = placeholders
        self.arrows = arrows
        self.messageFrame = messageFrame
        self.ctaButtonFrame = ctaButtonFrame
        self.selectionBarFrame = selectionBarFrame
        self.bannerFrames = bannerFrames
        self.stripDividerFrame = stripDividerFrame
        self.stripHeaderFrame = stripHeaderFrame
        self.stripTiles = stripTiles
        self.totalHeight = y
    }

    // MARK: Geometry helpers

    private static func centered(at center: CGPoint, size: CGSize) -> CGRect {
        CGRect(
            x: (center.x - size.width / 2).rounded(),
            y: (center.y - size.height / 2).rounded(),
            width: size.width,
            height: size.height
        )
    }

    private enum TileEdge: Hashable {
        case top, bottom, left, right
    }

    private struct AnchorKey: Hashable {
        var tileId: String
        var edge: TileEdge
    }

    private struct ArrowDraft {
        var input: ArrowInput
        var start: CGPoint
        var end: CGPoint
        var control: CGPoint?
    }

    private static func makeArrowDraft(
        _ input: ArrowInput,
        fromRect: CGRect,
        toRect: CGRect,
        obstacles: [CGRect],
        canvasCenter: CGPoint
    ) -> ArrowDraft {
        typealias M = Metrics
        let p0 = CGPoint(x: fromRect.midX, y: fromRect.midY)
        let p1 = CGPoint(x: toRect.midX, y: toRect.midY)

        // Curve gently if the straight segment cuts across another tile.
        let blocked = obstacles.contains { rect in
            segmentIntersectsRect(p0, p1, rect.insetBy(dx: -6, dy: -6))
        }

        let control: CGPoint?
        let startTarget: CGPoint
        let endTarget: CGPoint

        if blocked {
            let mid = CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
            let dx = p1.x - p0.x, dy = p1.y - p0.y
            let len = max(1, hypot(dx, dy))
            let nx = -dy / len, ny = dx / len
            // Bow away from canvas center when possible; default downward/rightward if symmetric.
            let probeA = CGPoint(x: mid.x + nx * M.arrowCurveOffset, y: mid.y + ny * M.arrowCurveOffset)
            let probeB = CGPoint(x: mid.x - nx * M.arrowCurveOffset, y: mid.y - ny * M.arrowCurveOffset)
            let sign: CGFloat = hypot(probeA.x - canvasCenter.x, probeA.y - canvasCenter.y) >= hypot(probeB.x - canvasCenter.x, probeB.y - canvasCenter.y) ? 1 : -1

            // Grow the bow until sample points along the Bezier clear every intervening tile.
            let paddedObstacles = obstacles.map { $0.insetBy(dx: -6, dy: -6) }
            let samples: [CGFloat] = [0.2, 0.35, 0.5, 0.65, 0.8]
            let scales: [CGFloat] = [1.0, 1.5, 2.0, 2.5]
            var chosen = CGPoint(x: mid.x + sign * nx * M.arrowCurveOffset, y: mid.y + sign * ny * M.arrowCurveOffset)
            for scale in scales {
                let offset = sign * M.arrowCurveOffset * scale
                let candidate = CGPoint(x: mid.x + nx * offset, y: mid.y + ny * offset)
                let s = clipPoint(from: fromRect, toward: candidate, margin: M.arrowMargin)
                let e = clipPoint(from: toRect, toward: candidate, margin: M.arrowMargin)
                var hitsObstacle = false
                for t in samples {
                    let u: CGFloat = 1 - t
                    let x = u * u * s.x + 2 * u * t * candidate.x + t * t * e.x
                    let y = u * u * s.y + 2 * u * t * candidate.y + t * t * e.y
                    let pt = CGPoint(x: x, y: y)
                    if paddedObstacles.contains(where: { $0.contains(pt) }) {
                        hitsObstacle = true
                        break
                    }
                }
                chosen = candidate
                if !hitsObstacle { break }
            }
            control = chosen
            startTarget = chosen
            endTarget = chosen
        } else {
            control = nil
            startTarget = p1
            endTarget = p0
        }

        let start = clipPoint(from: fromRect, toward: startTarget, margin: M.arrowMargin)
        let end = clipPoint(from: toRect, toward: endTarget, margin: M.arrowMargin)
        return ArrowDraft(input: input, start: start, end: end, control: control)
    }

    private static func edgeForPoint(_ point: CGPoint, on rect: CGRect, margin: CGFloat) -> TileEdge {
        let padded = rect.insetBy(dx: -margin, dy: -margin)
        let dTop = abs(point.y - padded.minY)
        let dBottom = abs(point.y - padded.maxY)
        let dLeft = abs(point.x - padded.minX)
        let dRight = abs(point.x - padded.maxX)
        let minVertical = min(dTop, dBottom)
        let minHorizontal = min(dLeft, dRight)
        if minVertical <= minHorizontal {
            return dTop <= dBottom ? .top : .bottom
        } else {
            return dLeft <= dRight ? .left : .right
        }
    }

    /// Ensures arrows sharing the same side of a tile never collide on the same anchor.
    private static func spreadSharedEdgeAnchors(_ drafts: inout [ArrowDraft], tileById: [String: CGRect]) {
        typealias M = Metrics
        struct EndpointRef {
            var draftIndex: Int
            var isStart: Bool
            var naturalCoord: CGFloat
            var tieBreaker: CGFloat
        }

        var groups: [AnchorKey: [EndpointRef]] = [:]
        for (idx, draft) in drafts.enumerated() {
            if let fromRect = tileById[draft.input.fromId] {
                let edge = edgeForPoint(draft.start, on: fromRect, margin: M.arrowMargin)
                let isHorizontal = (edge == .top || edge == .bottom)
                let other = draft.control ?? draft.end
                let ref = EndpointRef(
                    draftIndex: idx,
                    isStart: true,
                    naturalCoord: isHorizontal ? draft.start.x : draft.start.y,
                    tieBreaker: isHorizontal ? other.x : other.y
                )
                groups[AnchorKey(tileId: draft.input.fromId, edge: edge), default: []].append(ref)
            }
            if let toRect = tileById[draft.input.toId] {
                let edge = edgeForPoint(draft.end, on: toRect, margin: M.arrowMargin)
                let isHorizontal = (edge == .top || edge == .bottom)
                let other = draft.control ?? draft.start
                let ref = EndpointRef(
                    draftIndex: idx,
                    isStart: false,
                    naturalCoord: isHorizontal ? draft.end.x : draft.end.y,
                    tieBreaker: isHorizontal ? other.x : other.y
                )
                groups[AnchorKey(tileId: draft.input.toId, edge: edge), default: []].append(ref)
            }
        }

        for (key, refs) in groups where refs.count > 1 {
            guard let rect = tileById[key.tileId] else { continue }
            let sorted = refs.sorted { lhs, rhs in
                if abs(lhs.naturalCoord - rhs.naturalCoord) > 0.5 {
                    return lhs.naturalCoord < rhs.naturalCoord
                }
                if abs(lhs.tieBreaker - rhs.tieBreaker) > 0.5 {
                    return lhs.tieBreaker < rhs.tieBreaker
                }
                return lhs.draftIndex < rhs.draftIndex
            }

            // Only adjust when two or more anchors on this edge are closer than `minAnchorSpacing`.
            var crowded = false
            for i in 0..<(sorted.count - 1) {
                if sorted[i + 1].naturalCoord - sorted[i].naturalCoord < M.minAnchorSpacing {
                    crowded = true
                    break
                }
            }
            guard crowded else { continue }

            let isHorizontal = (key.edge == .top || key.edge == .bottom)
            let usableMin = (isHorizontal ? rect.minX : rect.minY) + M.anchorEdgeInset
            let usableMax = (isHorizontal ? rect.maxX : rect.maxY) - M.anchorEdgeInset
            let span = max(0, usableMax - usableMin)
            let count = sorted.count
            let needed = CGFloat(count - 1) * M.minAnchorSpacing

            var coords: [CGFloat]
            if needed >= span {
                let step = count > 1 ? span / CGFloat(count - 1) : 0
                coords = (0..<count).map { usableMin + CGFloat($0) * step }
            } else {
                let rawMean = sorted.map(\.naturalCoord).reduce(0, +) / CGFloat(count)
                coords = sorted.map(\.naturalCoord)
                for i in 1..<count {
                    if coords[i] < coords[i - 1] + M.minAnchorSpacing {
                        coords[i] = coords[i - 1] + M.minAnchorSpacing
                    }
                }
                let newMean = coords.reduce(0, +) / CGFloat(count)
                let shift = rawMean - newMean
                coords = coords.map { $0 + shift }
                if let first = coords.first, first < usableMin {
                    let delta = usableMin - first
                    coords = coords.map { $0 + delta }
                }
                if let last = coords.last, last > usableMax {
                    let delta = last - usableMax
                    coords = coords.map { $0 - delta }
                }
            }

            let padded = rect.insetBy(dx: -M.arrowMargin, dy: -M.arrowMargin)
            for (ref, coord) in zip(sorted, coords) {
                let adjusted: CGPoint
                switch key.edge {
                case .top: adjusted = CGPoint(x: coord, y: padded.minY)
                case .bottom: adjusted = CGPoint(x: coord, y: padded.maxY)
                case .left: adjusted = CGPoint(x: padded.minX, y: coord)
                case .right: adjusted = CGPoint(x: padded.maxX, y: coord)
                }
                if ref.isStart {
                    drafts[ref.draftIndex].start = adjusted
                } else {
                    drafts[ref.draftIndex].end = adjusted
                }
            }
        }
    }

    private static func finalizeArrow(_ draft: ArrowDraft) -> ArrowGeometry {
        typealias M = Metrics
        let input = draft.input
        let start = draft.start
        let end = draft.end
        let control = draft.control

        let midpoint: CGPoint
        if let c = control {
            // Quadratic Bezier at t = 0.5: 0.25*start + 0.5*c + 0.25*end
            midpoint = CGPoint(
                x: 0.25 * start.x + 0.5 * c.x + 0.25 * end.x,
                y: 0.25 * start.y + 0.5 * c.y + 0.25 * end.y
            )
        } else {
            midpoint = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        }

        let headAtEnd: (CGPoint, CGPoint)?
        if input.direction == .both || input.direction == .forward {
            let dirFrom = control ?? start
            headAtEnd = arrowHead(tip: end, from: dirFrom)
        } else {
            headAtEnd = nil
        }

        let headAtStart: (CGPoint, CGPoint)?
        if input.direction == .both || input.direction == .backward {
            let dirFrom = control ?? end
            headAtStart = arrowHead(tip: start, from: dirFrom)
        } else {
            headAtStart = nil
        }

        let badge = CGRect(
            x: (midpoint.x - M.badgeSize / 2).rounded(),
            y: (midpoint.y - M.badgeSize / 2).rounded(),
            width: M.badgeSize,
            height: M.badgeSize
        )
        let hitFrame = CGRect(
            x: (midpoint.x - M.arrowHitSize / 2).rounded(),
            y: (midpoint.y - M.arrowHitSize / 2).rounded(),
            width: M.arrowHitSize,
            height: M.arrowHitSize
        )

        return ArrowGeometry(
            id: input.id,
            fromId: input.fromId,
            toId: input.toId,
            start: start,
            end: end,
            control: control,
            headAtEnd: headAtEnd,
            headAtStart: headAtStart,
            midpoint: midpoint,
            badge: badge,
            hitFrame: hitFrame,
            isPending: input.isPending,
            isFailed: input.isFailed,
            isPhoneArrow: input.isPhoneArrow
        )
    }

    /// Ray-box exit point from `rect`'s center toward `target`, pushed outward by `margin`.
    static func clipPoint(from rect: CGRect, toward target: CGPoint, margin: CGFloat) -> CGPoint {
        let cx = rect.midX, cy = rect.midY
        let dx = target.x - cx, dy = target.y - cy
        let dist = hypot(dx, dy)
        guard dist > 0.001 else { return CGPoint(x: cx, y: cy) }
        let hw = rect.width / 2 + margin
        let hh = rect.height / 2 + margin
        let tx = abs(dx) > 0.0001 ? hw / abs(dx) : .greatestFiniteMagnitude
        let ty = abs(dy) > 0.0001 ? hh / abs(dy) : .greatestFiniteMagnitude
        let t = min(tx, ty, 1.0)
        return CGPoint(x: cx + dx * t, y: cy + dy * t)
    }

    private static func arrowHead(tip: CGPoint, from source: CGPoint) -> (CGPoint, CGPoint) {
        typealias M = Metrics
        let angle = atan2(tip.y - source.y, tip.x - source.x)
        let left = CGPoint(
            x: tip.x - M.arrowHeadLength * cos(angle - M.arrowHeadAngle),
            y: tip.y - M.arrowHeadLength * sin(angle - M.arrowHeadAngle)
        )
        let right = CGPoint(
            x: tip.x - M.arrowHeadLength * cos(angle + M.arrowHeadAngle),
            y: tip.y - M.arrowHeadLength * sin(angle + M.arrowHeadAngle)
        )
        return (left, right)
    }

    /// Liang-Barsky segment-rect intersection check.
    static func segmentIntersectsRect(_ p0: CGPoint, _ p1: CGPoint, _ rect: CGRect) -> Bool {
        let dx = p1.x - p0.x, dy = p1.y - p0.y
        var t0: CGFloat = 0, t1: CGFloat = 1
        let checks: [(CGFloat, CGFloat)] = [
            (-dx, p0.x - rect.minX),
            (dx, rect.maxX - p0.x),
            (-dy, p0.y - rect.minY),
            (dy, rect.maxY - p0.y),
        ]
        for (p, q) in checks {
            if abs(p) < 1e-6 {
                if q < 0 { return false }
            } else {
                let r = q / p
                if p < 0 {
                    if r > t1 { return false }
                    if r > t0 { t0 = r }
                } else {
                    if r < t0 { return false }
                    if r < t1 { t1 = r }
                }
            }
        }
        return t0 <= t1
    }
}
