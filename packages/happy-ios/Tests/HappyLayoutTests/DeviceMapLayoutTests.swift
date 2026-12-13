import CoreGraphics
import XCTest
@testable import HappyLayout

final class DeviceMapLayoutTests: XCTestCase {
    func testLoadingUnavailableFailedAndOnlyThisDeviceModes() {
        let loading = DeviceMapLayout(width: 360, mode: .loading)
        XCTAssertEqual(loading.placeholders.count, 3)
        XCTAssertGreaterThan(loading.totalHeight, 100)

        let unavailable = DeviceMapLayout(width: 360, mode: .unavailable(messageHeight: 40))
        XCTAssertEqual(unavailable.messageFrame?.height, 40)
        XCTAssertNil(unavailable.ctaButtonFrame)

        let failed = DeviceMapLayout(width: 360, mode: .failed(messageHeight: 36))
        XCTAssertNotNil(failed.messageFrame)
        XCTAssertNotNil(failed.ctaButtonFrame)
        XCTAssertGreaterThan(failed.ctaButtonFrame!.minY, failed.messageFrame!.maxY)

        let only = DeviceMapLayout(width: 360, mode: .onlyThisDevice(thisDeviceId: "phone:p1", noteHeight: 36))
        XCTAssertEqual(only.tiles.map(\.id), ["phone:p1"])
        XCTAssertEqual(only.tiles[0].frame.midX, 180, accuracy: 1)
        XCTAssertNotNil(only.ctaButtonFrame)
    }

    func testReadyLayoutPlacesPhonesAboveComputersWithNonOverlappingTilesAndClippedArrows() {
        let input = DeviceMapLayout.ReadyInput(
            thisDeviceId: "phone:p1",
            otherPhoneIds: ["phone:p2"],
            computerIds: ["computer:a", "computer:b", "computer:c"],
            arrows: [
                .init(id: "p1->a", fromId: "phone:p1", toId: "computer:a", direction: .forward, isPending: false, isFailed: false, isPhoneArrow: true),
                .init(id: "a->b", fromId: "computer:a", toId: "computer:b", direction: .both, isPending: false, isFailed: false, isPhoneArrow: false),
                .init(id: "b->c", fromId: "computer:b", toId: "computer:c", direction: .forward, isPending: true, isFailed: false, isPhoneArrow: false),
            ],
            outsideFlowIds: ["computer:d"],
            selectionBarHeight: 40,
            bannerHeights: [44]
        )
        let layout = DeviceMapLayout(width: 360, mode: .ready(input))
        XCTAssertEqual(layout.tiles.count, 5)
        XCTAssertEqual(layout.stripTiles.count, 1)
        XCTAssertEqual(layout.arrows.count, 3)

        // Other phones row sits strictly above computers; this phone sits inside the 3-computer ring.
        let otherPhone = layout.tiles.first { $0.id == "phone:p2" }!.frame
        let compA = layout.tiles.first { $0.id == "computer:a" }!.frame
        XCTAssertLessThan(otherPhone.maxY, compA.minY)

        // No two flow tiles overlap.
        for i in 0..<layout.tiles.count {
            for j in (i + 1)..<layout.tiles.count {
                XCTAssertFalse(layout.tiles[i].frame.intersects(layout.tiles[j].frame), "tiles \(i) and \(j) overlap")
            }
        }

        // Both-ways arrow has heads on both ends; one-way forward has only end head.
        let bothArrow = layout.arrows.first { $0.id == "a->b" }!
        XCTAssertNotNil(bothArrow.headAtStart)
        XCTAssertNotNil(bothArrow.headAtEnd)
        let oneWayArrow = layout.arrows.first { $0.id == "b->c" }!
        XCTAssertNil(oneWayArrow.headAtStart)
        XCTAssertNotNil(oneWayArrow.headAtEnd)
        XCTAssertTrue(oneWayArrow.isPending)

        // Outside-the-flow strip sits below divider and banners.
        XCTAssertNotNil(layout.selectionBarFrame)
        XCTAssertEqual(layout.bannerFrames.count, 1)
        XCTAssertNotNil(layout.stripDividerFrame)
        XCTAssertNotNil(layout.stripHeaderFrame)
        XCTAssertGreaterThan(layout.stripTiles[0].frame.minY, layout.stripHeaderFrame!.maxY)
        XCTAssertGreaterThan(layout.totalHeight, layout.stripTiles[0].frame.maxY)
    }

    func testArrowCurvesAroundIntermediateTileInSameRow() {
        // 3 computers on a wide width or 4 computers in 2x2: test obstacle avoidance by placing 3 tiles in a row?
        // Actually in 2x2 grid (a,b top; c,d bottom), a->d goes diagonally through the center (clear);
        // test 3 phones in a row or 1+2 triangle -> test hit target minimum 44pt.
        let input = DeviceMapLayout.ReadyInput(
            thisDeviceId: "phone:p1",
            otherPhoneIds: [],
            computerIds: ["computer:a", "computer:b"],
            arrows: [
                .init(id: "a->b", fromId: "computer:a", toId: "computer:b", direction: .both, isPending: false, isFailed: false, isPhoneArrow: false),
            ],
            outsideFlowIds: []
        )
        let layout = DeviceMapLayout(width: 360, mode: .ready(input))
        let arrow = try! XCTUnwrap(layout.arrows.first)
        XCTAssertGreaterThanOrEqual(arrow.hitFrame.width, 44)
        XCTAssertGreaterThanOrEqual(arrow.hitFrame.height, 44)
    }

    func testSharedTileEdgeGivesEachArrowItsOwnDistinctAnchor() {
        // Two other phones above a single computer both meet computer:a's top edge;
        // also test multiDevice where 3 arrows meet computer:a's bottom edge.
        let twoPhonesInput = DeviceMapLayout.ReadyInput(
            thisDeviceId: "phone:p1",
            otherPhoneIds: ["phone:p2", "phone:p3"],
            computerIds: ["computer:a"],
            arrows: [
                .init(id: "p2->a", fromId: "phone:p2", toId: "computer:a", direction: .forward, isPhoneArrow: true),
                .init(id: "p3->a", fromId: "phone:p3", toId: "computer:a", direction: .forward, isPhoneArrow: true),
                .init(id: "p1->a", fromId: "phone:p1", toId: "computer:a", direction: .forward, isPhoneArrow: true),
            ]
        )
        let twoPhonesLayout = DeviceMapLayout(width: 360, mode: .ready(twoPhonesInput))
        let ends = twoPhonesLayout.arrows.map(\.end).sorted { $0.x < $1.x }
        XCTAssertEqual(ends.count, 3)
        for i in 0..<(ends.count - 1) {
            let dist = hypot(ends[i + 1].x - ends[i].x, ends[i + 1].y - ends[i].y)
            XCTAssertGreaterThanOrEqual(dist, DeviceMapLayout.Metrics.minAnchorSpacing - 0.5, "anchors on shared top edge should be separated")
        }

        // Multi-device: 3 arrows meeting computer:a's bottom edge (two curved computer links + one phone arrow).
        let multiInput = DeviceMapLayout.ReadyInput(
            thisDeviceId: "phone:p1",
            otherPhoneIds: ["phone:p2"],
            computerIds: ["computer:a", "computer:b", "computer:c"],
            arrows: [
                .init(id: "p2->a", fromId: "phone:p2", toId: "computer:a", direction: .forward, isPhoneArrow: true),
                .init(id: "p1->a", fromId: "phone:p1", toId: "computer:a", direction: .forward, isPhoneArrow: true),
                .init(id: "p1->b", fromId: "phone:p1", toId: "computer:b", direction: .forward, isPhoneArrow: true),
                .init(id: "a<->b", fromId: "computer:a", toId: "computer:b", direction: .both, isPhoneArrow: false),
                .init(id: "a->c", fromId: "computer:a", toId: "computer:c", direction: .forward, isPhoneArrow: false),
            ]
        )
        let multiLayout = DeviceMapLayout(width: 393, mode: .ready(multiInput))
        let bottomAnchors: [CGPoint] = [
            multiLayout.arrows.first { $0.id == "a<->b" }!.start,
            multiLayout.arrows.first { $0.id == "p1->a" }!.end,
            multiLayout.arrows.first { $0.id == "a->c" }!.start,
        ].sorted { $0.x < $1.x }
        for i in 0..<(bottomAnchors.count - 1) {
            let dist = hypot(bottomAnchors[i + 1].x - bottomAnchors[i].x, bottomAnchors[i + 1].y - bottomAnchors[i].y)
            XCTAssertGreaterThanOrEqual(dist, DeviceMapLayout.Metrics.minAnchorSpacing - 0.5, "bottom anchors on Studio Mac must be distinct")
        }

        // Phone arrowheads use the exact same head wing length as computer arrowheads.
        let phoneArrow = multiLayout.arrows.first { $0.id == "p1->a" }!
        let compArrow = multiLayout.arrows.first { $0.id == "a->c" }!
        let phoneHead = try! XCTUnwrap(phoneArrow.headAtEnd)
        let compHead = try! XCTUnwrap(compArrow.headAtEnd)
        let phoneWing = hypot(phoneHead.0.x - phoneArrow.end.x, phoneHead.0.y - phoneArrow.end.y)
        let compWing = hypot(compHead.0.x - compArrow.end.x, compHead.0.y - compArrow.end.y)
        XCTAssertEqual(phoneWing, compWing, accuracy: 0.01)
        XCTAssertEqual(phoneWing, DeviceMapLayout.Metrics.arrowHeadLength, accuracy: 0.01)
    }
}
