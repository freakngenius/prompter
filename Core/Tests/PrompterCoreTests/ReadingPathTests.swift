import XCTest
@testable import PrompterCore

final class ReadingPathTests: XCTestCase {
    let line = 72.0

    /// Lines with the given word counts; `nil` is the blank line between two paragraphs.
    func layout(_ lines: [Int?]) -> (starts: [Int], tops: [Double], count: Int) {
        var starts: [Int] = [], tops: [Double] = [], token = 0, top = 0.0
        for words in lines {
            if let words {
                starts.append(token)
                tops.append(top)
                token += words
            }
            top += line
        }
        return (starts, tops, token)
    }

    func offsets(_ l: (starts: [Int], tops: [Double], count: Int)) -> [Double] {
        (0...l.count).map {
            ReadingPath.offset(forToken: $0, lineStarts: l.starts, lineTops: l.tops, tokenCount: l.count, lineHeight: line)
        }
    }

    func steps(_ offsets: [Double]) -> [Double] { zip(offsets, offsets.dropFirst()).map { $1 - $0 } }

    func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    func testEvenLinesPutEachLineOnTheReadingLineAsItStarts() {
        let l = layout(Array(repeating: 7, count: 12))
        for i in 3..<9 {
            let y = ReadingPath.offset(forToken: l.starts[i], lineStarts: l.starts, lineTops: l.tops, tokenCount: l.count, lineHeight: line)
            XCTAssertEqual(y, l.tops[i], accuracy: 1e-9)
        }
        // And every word moves the text the same amount.
        for step in steps(offsets(l))[20..<60] {
            XCTAssertEqual(step, line / 7, accuracy: 1e-9)
        }
    }

    func testTheStartIsNotPulledAhead() {
        // The first words move the text as much as any others, from the top.
        let l = layout(Array(repeating: 7, count: 6))
        let path = offsets(l)
        XCTAssertEqual(path[0], 0, accuracy: 1e-9)
        for step in steps(path)[0..<20] {
            XCTAssertEqual(step, line / 7, accuracy: 1e-9)
        }
    }

    func testAParagraphBreakIsEasedInto() {
        // Short last lines, each followed by a blank line.
        let l = layout([7, 6, 2, nil, 7, 8, 1, nil, 6, 7, 3, nil, 7, 7, 7])
        let path = steps(offsets(l))
        XCTAssertLessThan(path.max() ?? 0, 2.5 * median(path))
        // The same layout line by line rushes those lines, so the check above means something.
        let raw = (0..<l.count).map { ReadingPath.lineByLine($0, l.starts, l.tops, l.count, line) }
        XCTAssertGreaterThan(steps(raw).max() ?? 0, 4 * median(steps(raw)))
    }

    func testNeverMovesBackAsTheReaderMovesOn() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20 {
            let lines: [Int?] = (0..<30).map { _ in Int.random(in: 0..<6, using: &generator) == 0 ? nil : Int.random(in: 1...9, using: &generator) }
            let l = layout([5] + lines + [5])
            for step in steps(offsets(l)) { XCTAssertGreaterThanOrEqual(step, -1e-9) }
        }
    }

    func testTheEndPutsTheLastLineOnTheReadingLine() {
        let l = layout([7, 7, 3])
        XCTAssertEqual(offsets(l).last, l.tops.last)
        XCTAssertEqual(ReadingPath.offset(forToken: l.count + 5, lineStarts: l.starts, lineTops: l.tops, tokenCount: l.count, lineHeight: line), l.tops.last)
        XCTAssertEqual(ReadingPath.offset(forToken: 0, lineStarts: [], lineTops: [], tokenCount: 0, lineHeight: line), 0)
    }
}
