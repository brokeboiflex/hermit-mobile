import CoreGraphics
import HappyLayout
import XCTest

/// A block quote in `MarkdownLayout`: desktop's message quote, a bar 2
/// wide down its left and its blocks 10 past it, 8 apart.
final class MarkdownQuoteLayoutTests: XCTestCase {
    func testAQuoteIsABarBesideItsBlocks() {
        let layout = MarkdownLayout(width: 300, blocks: [.quote([.text(fixed(200, 40)), .text(fixed(100, 20))])])
        guard case .quote(let quote) = layout.blocks[0] else { return XCTFail("quote") }
        // 8 above and below, as every block but text and lists.
        assertFrame(quote.frame, rect(0, 8, 300, 68))
        assertFrame(quote.bar, rect(0, 8, 2, 68))
        XCTAssertEqual(quote.origin, CGPoint(x: 12, y: 8))
        // Its blocks stand 8 apart with nothing above the first, in a
        // column 12 narrower, from the quote's origin.
        XCTAssertEqual(quote.blocks, [.text(rect(0, 0, 288, 40)), .text(rect(0, 48, 288, 20))])
        assertSize(layout.size, CGSize(width: 300, height: 84))
    }

    func testAQuoteAmongBlocksAndInsideAQuote() {
        let layout = MarkdownLayout(width: 300, blocks: [
            .text(fixed(100, 20)),
            .quote([.quote([.text(fixed(100, 20))])]),
        ])
        // The paragraph's own margins (8 / 10), then the quote's 8.
        assertFrame(layout.blocks[0].frame, rect(0, 8, 300, 20))
        guard case .quote(let outer) = layout.blocks[1] else { return XCTFail("outer") }
        assertFrame(outer.frame, rect(0, 46, 300, 20))
        guard case .quote(let inner) = outer.blocks[0] else { return XCTFail("inner") }
        // The inner quote is the outer one's only block: no gap above it.
        assertFrame(inner.frame, rect(0, 0, 288, 20))
        assertFrame(inner.bar, rect(0, 0, 2, 20))
        XCTAssertEqual(inner.origin, CGPoint(x: 12, y: 0))
        XCTAssertEqual(inner.blocks, [.text(rect(0, 0, 276, 20))])
        assertSize(layout.size, CGSize(width: 300, height: 74))
    }

    func testInAGappedColumnAQuoteTakesTheGap() {
        let layout = MarkdownLayout(width: 200, blocks: [.text(fixed(50, 20)), .quote([.text(fixed(50, 20))])], gap: 12)
        assertFrame(layout.blocks[0].frame, rect(0, 0, 200, 20))
        assertFrame(layout.blocks[1].frame, rect(0, 32, 200, 20))
        assertSize(layout.size, CGSize(width: 200, height: 52))
    }

    func testAQuotesNaturalWidthIsItsWidestLinePastTheBar() {
        XCTAssertEqual(MarkdownLayout.naturalWidth(of: [.quote([.text(fixed(100, 20))])], available: 280), 112)
        XCTAssertEqual(MarkdownLayout.naturalWidth(of: [.quote([.text(fixed(500, 20))])], available: 280), 280)
    }
}
