import XCTest
@testable import HappyCore

/// Block quotes (`>`): happy-app reads them as paragraphs with the marker
/// in them; Hermit reads them as quotes of Markdown, as desktop does.
final class MarkdownQuoteTests: XCTestCase {
    func testAQuoteIsItsLinesWithoutTheirMarkers() {
        XCTAssertEqual(LegacyMarkdown.parse("> Plain Markdown in a git repository: nothing else to keep."), [
            .quote([.text([MarkdownSpan(text: "Plain Markdown in a git repository: nothing else to keep.")])]),
        ])
        // The marker without its space, and with a tab after it.
        XCTAssertEqual(LegacyMarkdown.parse(">tight\n>\tand tabbed"), [
            .quote([.text([MarkdownSpan(text: "tight")]), .text([MarkdownSpan(text: "and tabbed")])]),
        ])
    }

    func testAQuoteRunsUntilALineWithoutTheMarker() {
        XCTAssertEqual(LegacyMarkdown.parse("Before\n> one\n> two\nAfter"), [
            .text([MarkdownSpan(text: "Before")]),
            .quote([.text([MarkdownSpan(text: "one")]), .text([MarkdownSpan(text: "two")])]),
            .text([MarkdownSpan(text: "After")]),
        ])
        // A blank line ends it; a second quote is a quote of its own.
        XCTAssertEqual(LegacyMarkdown.parse("> one\n\n> two"), [
            .quote([.text([MarkdownSpan(text: "one")])]),
            .quote([.text([MarkdownSpan(text: "two")])]),
        ])
    }

    func testAQuoteHoldsMarkdownAndQuotesInside() {
        let markdown = "> # Title\n> **bold** and `code`\n> - first\n> - second\n>\n> > nested\n> ```swift\n> let x = 1\n> ```"
        XCTAssertEqual(LegacyMarkdown.parse(markdown), [
            .quote([
                .header(level: 1, [MarkdownSpan(text: "Title")]),
                .text([MarkdownSpan(styles: [.bold], text: "bold"), MarkdownSpan(text: " and "), MarkdownSpan(styles: [.code], text: "code")]),
                .list([MarkdownListItem(depth: 0, spans: [MarkdownSpan(text: "first")]), MarkdownListItem(depth: 0, spans: [MarkdownSpan(text: "second")])]),
                .quote([.text([MarkdownSpan(text: "nested")])]),
                .codeBlock(language: "swift", content: "let x = 1"),
            ]),
        ])
    }

    func testAnEmptyQuoteIsNothingAndIndentedMarkersCount() {
        XCTAssertEqual(LegacyMarkdown.parse(">\n>   "), [])
        XCTAssertEqual(LegacyMarkdown.parse("   > indented"), [.quote([.text([MarkdownSpan(text: "indented")])])])
        // Inside a code block it is code.
        XCTAssertEqual(LegacyMarkdown.parse("```\n> not a quote\n```"), [.codeBlock(language: nil, content: "> not a quote")])
    }

    func testAQuotesLinksStayLinks() {
        XCTAssertEqual(LegacyMarkdown.parse("> See https://hermit.bot."), [
            .quote([.text([MarkdownSpan(text: "See "), MarkdownSpan(text: "https://hermit.bot", url: "https://hermit.bot"), MarkdownSpan(text: ".")])]),
        ])
    }
}
