import XCTest
@testable import PrompterCore

final class PrompterMathTests: XCTestCase {
    func testDefaultSpeedIsAboutOneHundredFiftyWordsPerMinute() {
        let wpm = ScrollSpeed.wordsPerMinute(percent: ScrollSpeed.defaultPercent)
        XCTAssertGreaterThanOrEqual(wpm, 140)
        XCTAssertLessThanOrEqual(wpm, 160)
    }

    func testSpeedStepsSnapToGridAndClamp() {
        XCTAssertEqual(ScrollSpeed.stepped(45, by: 1), 50)
        XCTAssertEqual(ScrollSpeed.stepped(45, by: -1), 40)
        XCTAssertEqual(ScrollSpeed.stepped(47, by: 1), 50)
        XCTAssertEqual(ScrollSpeed.stepped(47, by: -1), 45)
        XCTAssertEqual(ScrollSpeed.stepped(100, by: 1), 100)
        XCTAssertEqual(ScrollSpeed.stepped(5, by: -1), 5)
        XCTAssertEqual(ScrollSpeed.clamp(0), 5)
        XCTAssertEqual(ScrollSpeed.clamp(400), 100)
    }

    func testPointsPerSecondScalesWithPaceNotFontSize() {
        // Same pace, bigger font: fewer characters per line, so each line takes less time,
        // but each line is taller. Characters per second must stay the same.
        let small = ScrollSpeed.pointsPerSecond(percent: 45, lineHeight: 30, textWidth: 350, averageCharacterWidth: 11)
        let big = ScrollSpeed.pointsPerSecond(percent: 45, lineHeight: 60, textWidth: 350, averageCharacterWidth: 22)
        let charsPerSecondSmall = small / 30 * (350 / 11)
        let charsPerSecondBig = big / 60 * (350 / 22)
        XCTAssertEqual(charsPerSecondSmall, charsPerSecondBig, accuracy: 0.0001)
        XCTAssertEqual(charsPerSecondSmall, ScrollSpeed.charactersPerSecond(percent: 45), accuracy: 0.0001)
        XCTAssertGreaterThan(ScrollSpeed.pointsPerSecond(percent: 90, lineHeight: 30, textWidth: 350, averageCharacterWidth: 11), small)
        XCTAssertEqual(ScrollSpeed.pointsPerSecond(percent: 45, lineHeight: 0, textWidth: 350, averageCharacterWidth: 11), 0)
    }

    func testClockFormat() {
        XCTAssertEqual(TimeFormat.clock(0), "00:00:00")
        XCTAssertEqual(TimeFormat.clock(3.9), "00:00:03")
        XCTAssertEqual(TimeFormat.clock(67), "00:01:07")
        XCTAssertEqual(TimeFormat.clock(3723), "01:02:03")
        XCTAssertEqual(TimeFormat.clock(-5), "00:00:00")
    }

    func testShortFormat() {
        XCTAssertEqual(TimeFormat.short(54), "54s")
        XCTAssertEqual(TimeFormat.short(323), "5m23s")
        XCTAssertEqual(TimeFormat.short(3900), "1h05m")
    }

    func testReadingEstimate() {
        XCTAssertEqual(ReadingEstimate.seconds(words: 150), 60, accuracy: 0.001)
        XCTAssertEqual(ReadingEstimate.seconds(words: 0), 0, accuracy: 0.001)
    }

    func testLevelMeterRange() {
        XCTAssertEqual(LevelMeter.normalized(decibels: -120), 0)
        XCTAssertEqual(LevelMeter.normalized(decibels: 0), 1)
        XCTAssertEqual(LevelMeter.normalized(decibels: -.infinity), 0)
        let mid = LevelMeter.normalized(decibels: -30)
        XCTAssertGreaterThan(mid, 0.3)
        XCTAssertLessThan(mid, 0.8)
        XCTAssertGreaterThan(LevelMeter.smoothed(previous: 0, target: 1), 0.5)
        XCTAssertLessThan(LevelMeter.smoothed(previous: 1, target: 0), 1)
        XCTAssertGreaterThan(LevelMeter.smoothed(previous: 1, target: 0), 0.5)
    }

    func testFirstTokenAtOrAfterOffset() {
        let tokens = Tokenizer.tokenize("one two  three")
        XCTAssertEqual(ScriptVocabulary.firstToken(atOrAfter: 0, in: tokens), 0)
        XCTAssertEqual(ScriptVocabulary.firstToken(atOrAfter: 1, in: tokens), 1)
        XCTAssertEqual(ScriptVocabulary.firstToken(atOrAfter: 4, in: tokens), 1)
        XCTAssertEqual(ScriptVocabulary.firstToken(atOrAfter: 8, in: tokens), 2)
        XCTAssertEqual(ScriptVocabulary.firstToken(atOrAfter: 99, in: tokens), 3)
    }

    func testContextualStringsPreferRareWords() {
        let tokens = Tokenizer.tokenize("the the the ChatGPT and Claude and the invoices")
        let strings = ScriptVocabulary.contextualStrings(tokens, limit: 3)
        XCTAssertEqual(strings.count, 3)
        XCTAssertTrue(strings.contains("ChatGPT"))
        XCTAssertTrue(strings.contains("Claude"))
        XCTAssertFalse(strings.contains("the"))
    }

    func testCompoundHeardAsTwoWordsIsRejoined() {
        let a = Aligner(script: "maybe you are already using Claude or ChatGPT for chatting")
        a.update(words: ["maybe", "you", "are", "already", "using", "claude", "or", "chat", "gpt", "for", "chatting"], at: 1)
        XCTAssertEqual(a.cursor, a.tokens.count)
    }

    func testTwoScriptTokensHeardAsOneWordAreSplit() {
        // The tokenizer splits "non-technical"; the recogniser often returns "nontechnical".
        let a = Aligner(script: "a small group of non-technical first time builders")
        a.update(words: ["a", "small", "group", "of", "nontechnical", "first", "time", "builders"], at: 1)
        XCTAssertEqual(a.cursor, a.tokens.count)
    }

    func testNeighbouringScriptWordsAreNotMerged() {
        // "in" + "to" must stay two words when the script says "in to", even though "into" exists nearby.
        let a = Aligner(script: "log in to the app and go into settings")
        a.update(words: ["log", "in", "to", "the", "app", "and"], at: 1)
        XCTAssertEqual(a.cursor, 6)
    }

    /// The opening of a spoken script, read with the kind of errors the recogniser makes.
    func testFollowsARealScriptWithRecognitionErrors() {
        let script = """
        This week we are opening the workshop to a small group of first time builders who want to make something useful. \
        Benches, shelves and planters, simple joints, sanding, finishing, fixing mistakes, choosing timber... or any mix of it... \
        Maybe you have already tried a kit or a video course
        """
        let a = Aligner(script: script)
        let heard = "this week we're opening the work shop to a small group of first time builders who want to make something useful benches shelves and planters simple joints sanding finishing fixing mistakes choosing timber or any mix of it maybe you have already tried a kit or a video course"
        var transcript: [String] = []
        var t: TimeInterval = 0
        var trail: [Int] = []
        for w in heard.split(separator: " ").map(String.init) {
            transcript.append(w)
            t += 0.25
            a.update(words: transcript, at: t)
            trail.append(a.cursor)
        }
        XCTAssertGreaterThanOrEqual(a.cursor, a.tokens.count - 1, "cursor \(a.cursor)/\(a.tokens.count)")
        for (p, c) in zip(trail, trail.dropFirst()) { XCTAssertGreaterThanOrEqual(c, p, "cursor moved back: \(trail)") }
    }
}
