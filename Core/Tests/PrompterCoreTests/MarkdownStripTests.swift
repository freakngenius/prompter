import XCTest
@testable import PrompterCore

final class MarkdownStripTests: XCTestCase {
    func testHeadings() {
        XCTAssertEqual(MarkdownStrip.strip("# Title\n## Sub heading\nBody"), "Title\nSub heading\nBody")
    }

    func testBoldItalicStrike() {
        XCTAssertEqual(MarkdownStrip.strip("This is **bold** and *italic* and __under__ and _em_ and ~~gone~~."),
                       "This is bold and italic and under and em and gone.")
    }

    func testUnderscoreInsideWordsKept() {
        XCTAssertEqual(MarkdownStrip.strip("snake_case_name stays"), "snake_case_name stays")
    }

    func testLinksKeepText() {
        XCTAssertEqual(MarkdownStrip.strip("See [the docs](https://example.com) and ![alt text](img.png)."),
                       "See the docs and alt text.")
    }

    func testLists() {
        XCTAssertEqual(MarkdownStrip.strip("- one\n* two\n+ three\n1. four\n2) five"), "one\ntwo\nthree\nfour\nfive")
    }

    func testInlineAndFencedCode() {
        XCTAssertEqual(MarkdownStrip.strip("Run `swift test` now.\n```swift\nlet x = 1\n```\nDone"),
                       "Run swift test now.\nlet x = 1\nDone")
    }

    func testBlockquoteAndRule() {
        XCTAssertEqual(MarkdownStrip.strip("> quoted line\n\n---\n\nafter"), "quoted line\n\nafter")
    }

    func testBlankLinesCollapseToOneParagraphBreak() {
        XCTAssertEqual(MarkdownStrip.strip("\n\na\n\n\n\nb\n\n"), "a\n\nb")
    }

    func testPlainTextUntouched() {
        let s = "this is Notch a teleprompter that lives in the notch of your Mac\nit helps you speak clearly"
        XCTAssertEqual(MarkdownStrip.strip(s), s)
    }
}
