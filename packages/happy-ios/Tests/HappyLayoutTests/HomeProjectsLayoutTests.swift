import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
@testable import HappyLayout
import XCTest

/// Exact frames for home's projects in the grouped list: a project's
/// compose in the trailing square, its fold right after its title, and the
/// Projects heading's "+".
final class HomeProjectsLayoutTests: XCTestCase {
    private let third: CGFloat = 1.0 / 3

    private func grouped(_ rows: [SidebarLayout.Row], width: CGFloat = 390) -> SidebarLayout.Result {
        SidebarLayout.layout(rows, width: width, top: GroupedSidebarMetrics.contentTop, bottom: GroupedSidebarMetrics.contentBottom, scale: 3, style: .grouped)
    }

    private func assertRect(_ actual: CGRect?, _ expected: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        guard let actual else { return XCTFail("no frame, expected \(expected)", file: file, line: line) }
        for (a, b) in [(actual.minX, expected.minX), (actual.minY, expected.minY), (actual.width, expected.width), (actual.height, expected.height)] {
            XCTAssertEqual(a, b, accuracy: 0.001, "\(actual) is not \(expected)", file: file, line: line)
        }
    }

    /// The compose takes the trailing square, its target the row's height
    /// from half a gap before it to the card's edge; the title is as wide
    /// as it runs and the fold stands right after it.
    func testAProjectsComposeAndFoldAfterItsTitle() {
        let frames = grouped([.init(kind: .row, hasFold: true, hasAction: true, foldAfterTitle: 60)]).frames
        let row = frames[0]
        assertRect(row.box, CGRect(x: 16, y: 8, width: 358, height: 48))
        assertRect(row.action, CGRect(x: 329 + 2 * third, y: 18 + 2 * third, width: 27, height: 27))
        assertRect(row.actionTarget, CGRect(x: 323 + 2 * third, y: 8, width: 50 + third, height: 48))
        assertRect(row.mark, CGRect(x: 32, y: 17, width: 30, height: 30))
        assertRect(row.label, CGRect(x: 74, y: 8, width: 60, height: 48))
        // "⌄": 2 after the title, its ink on the row's middle.
        assertRect(row.chevronGlyph, CGRect(x: 136, y: 23 + third, width: 18, height: 18))
        XCTAssertNil(row.trailing)
        XCTAssertNil(row.lineChanges)
    }

    /// Folded, "›" stands in the same square, its own ink centred: nothing moves.
    func testFoldingMovesNothing() {
        let open = grouped([.init(kind: .row, hasFold: true, hasAction: true, foldAfterTitle: 60)]).frames[0]
        let folded = grouped([.init(kind: .row, hasFold: true, foldClosed: true, hasAction: true, foldAfterTitle: 60)]).frames[0]
        assertRect(folded.chevronGlyph, CGRect(x: 136 + third, y: 23, width: 18, height: 18))
        XCTAssertEqual(folded.label, open.label)
        XCTAssertEqual(folded.action, open.action)
    }

    /// A long title gives way to the fold, which ends a gap before the compose.
    func testALongTitleKeepsTheFoldInSight() {
        let row = grouped([.init(kind: .row, hasFold: true, hasAction: true, foldAfterTitle: 500)]).frames[0]
        assertRect(row.label, CGRect(x: 74, y: 8, width: 223 + 2 * third, height: 48))
        assertRect(row.chevronGlyph, CGRect(x: 299 + 2 * third, y: 23 + third, width: 18, height: 18))
        XCTAssertEqual(row.chevronGlyph!.maxX, row.action!.minX - Metrics.trailingGap, accuracy: 0.001)
    }

    /// A project's line counts stand before its compose; the title and
    /// the fold before them.
    func testLineCountsStandBeforeTheCompose() {
        let row = grouped([.init(kind: .row, hasFold: true, lineChangesWidth: 40, hasAction: true, foldAfterTitle: 500)]).frames[0]
        assertRect(row.lineChanges, CGRect(x: 277 + 2 * third, y: 8, width: 40, height: 48))
        assertRect(row.label, CGRect(x: 74, y: 8, width: 171 + 2 * third, height: 48))
        assertRect(row.chevronGlyph, CGRect(x: 247 + 2 * third, y: 23 + third, width: 18, height: 18))
    }

    /// A worktree under its project: its compose in the same column, its
    /// mark under the project's title.
    func testAWorktreesComposeLinesUpWithItsProjects() {
        let frames = grouped([
            .init(kind: .row, hasFold: true, hasAction: true, foldAfterTitle: 60),
            .init(kind: .row, depth: 1, hasAction: true),
            .init(kind: .row, depth: 2, hasMark: false, hasTrailing: true),
        ]).frames
        assertRect(frames[1].mark, CGRect(x: 74, y: 65, width: 30, height: 30))
        assertRect(frames[1].action, CGRect(x: 329 + 2 * third, y: 66 + 2 * third, width: 27, height: 27))
        assertRect(frames[1].label, CGRect(x: 116, y: 56, width: 201 + 2 * third, height: 48))
        XCTAssertNil(frames[1].chevronGlyph)
        // A chat under it keeps its status where every row's stands.
        XCTAssertNil(frames[2].action)
        XCTAssertEqual(frames[2].label.minX, 116)
    }

    /// A fold that stays in the trailing column moves one square in for a
    /// button there.
    func testATrailingFoldMovesInForTheButton() {
        let row = grouped([.init(kind: .row, hasFold: true, hasAction: true)]).frames[0]
        assertRect(row.chevron, CGRect(x: 290 + 2 * third, y: 18 + 2 * third, width: 27, height: 27))
        assertRect(row.chevronGlyph, CGRect(x: 295, y: 23 + third, width: 18, height: 18))
        assertRect(row.label, CGRect(x: 74, y: 8, width: 204 + 2 * third, height: 48))
    }

    /// The Projects heading's "+" takes its fold's lane on the title's
    /// middle, and works across the heading's height to the card's edge.
    func testTheHeadingsAdd() {
        let frames = grouped([.init(kind: .row), .init(kind: .section, hasMark: false, hasAction: true), .init(kind: .row, hasFold: true, hasAction: true, foldAfterTitle: 60)]).frames
        let heading = frames[1]
        assertRect(heading.box, CGRect(x: 16, y: 70, width: 358, height: 36))
        assertRect(heading.label, CGRect(x: 32, y: 81, width: 291 + 2 * third, height: 18))
        assertRect(heading.action, CGRect(x: 329 + 2 * third, y: 76 + 2 * third, width: 27, height: 27))
        assertRect(heading.actionTarget, CGRect(x: 323 + 2 * third, y: 70, width: 50 + third, height: 36))
        XCTAssertNil(heading.chevron)
        XCTAssertNil(heading.chevronGlyph)
        // Its "+" and the projects' composes stand on one column.
        XCTAssertEqual(heading.action!.midX, frames[2].action!.midX, accuracy: 0.001)
    }

    /// A slot's own frames carry the button too, as everything else the
    /// row draws: from the slot's top.
    func testASlotsFramesCarryTheButton() {
        let frames = grouped([.init(kind: .row), .init(kind: .row, hasFold: true, hasAction: true, foldAfterTitle: 60)]).frames
        let local = SidebarLayout.local(frames[1], top: frames[1].box.minY)
        assertRect(local.action, CGRect(x: 329 + 2 * third, y: 10 + 2 * third, width: 27, height: 27))
        assertRect(local.actionTarget, CGRect(x: 323 + 2 * third, y: 0, width: 50 + third, height: 48))
        assertRect(local.chevronGlyph, CGRect(x: 136, y: 15 + third, width: 18, height: 18))
    }

    /// Rows without a button are laid out as before.
    func testRowsWithoutAButtonAreUnchanged() {
        let plain = grouped([.init(kind: .row, hasFold: true), .init(kind: .section, hasMark: false)]).frames
        XCTAssertNil(plain[0].action)
        XCTAssertNil(plain[0].actionTarget)
        assertRect(plain[0].chevronGlyph, CGRect(x: 334, y: 23 + third, width: 18, height: 18))
        XCTAssertNil(plain[1].action)
        XCTAssertNotNil(plain[1].chevronGlyph)
    }
}
