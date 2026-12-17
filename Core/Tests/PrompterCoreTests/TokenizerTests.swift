import XCTest
@testable import PrompterCore

final class TokenizerTests: XCTestCase {
    func testPunctuationStripped() {
        let t = Tokenizer.tokenize("Hello, world! (Really?) Yes... \"quoted\" — done.")
        XCTAssertEqual(t.map(\.text), ["hello", "world", "really", "yes", "quoted", "done"])
    }

    func testContractionsExpanded() {
        let t = Tokenizer.tokenize("Don't stop, I'm sure that's it. We'll see. Can't won't")
        XCTAssertEqual(t.map(\.text), ["do", "not", "stop", "i", "am", "sure", "that", "is", "it", "we", "will", "see", "can", "not", "will", "not"])
        // Expanded tokens share the source range of the written word; only the first counts as a word.
        XCTAssertEqual(t[0].range, t[1].range)
        XCTAssertEqual(t[0].original, "Don't")
        XCTAssertFalse(t[0].isContinuation)
        XCTAssertTrue(t[1].isContinuation)
        XCTAssertEqual(Tokenizer.wordCount(t), 10)
    }

    func testUnicodeQuotesAndApostrophes() {
        let t = Tokenizer.tokenize("“Notch’s” notch ‘reader’ isn’t plain o'clock")
        XCTAssertEqual(t.map(\.text), ["notch", "is", "notch", "reader", "is", "not", "plain", "oclock"])
    }

    func testNumbersKeptAsDigits() {
        let t = Tokenizer.tokenize("Version 2 ships 1,000 units at 3.5 percent in 2026.")
        XCTAssertEqual(t.map(\.text), ["version", "2", "ships", "1000", "units", "at", "3.5", "percent", "in", "2026"])
    }

    func testSpanishAccentsPreserved() {
        let t = Tokenizer.tokenize("¿Qué tal? El niño está aquí, ¡señor!")
        XCTAssertEqual(t.map(\.text), ["qué", "tal", "el", "niño", "está", "aquí", "señor"])
    }

    func testHyphensAndSlashesSplit() {
        let t = Tokenizer.tokenize("on-device speech/recognition")
        XCTAssertEqual(t.map(\.text), ["on", "device", "speech", "recognition"])
    }

    func testRangesPointBackIntoSource() {
        let src = "Alpha beta,\ngamma."
        let t = Tokenizer.tokenize(src)
        XCTAssertEqual(t.count, 3)
        XCTAssertEqual(String(src[t[1].range]), "beta")
        XCTAssertEqual(t[2].utf16Range, 12..<17)
        XCTAssertEqual(t[2].original, "gamma")
    }

    func testEmptyAndWhitespace() {
        XCTAssertEqual(Tokenizer.tokenize("").count, 0)
        XCTAssertEqual(Tokenizer.tokenize("  \n\t ...  ").count, 0)
    }

    func testNormalizeWordsMatchesTokenize() {
        XCTAssertEqual(Tokenizer.normalizeWords("It's THREE o'clock!"), ["it", "is", "three", "oclock"])
    }
}
