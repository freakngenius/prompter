import XCTest
@testable import PrompterCore

/// SPEC 12.1 Aligner cases. Written before the implementation.
final class AlignerTests: XCTestCase {
    let script = """
    this is Notch Notch is a notch teleprompter for Mac \
    it helps you speak clearly during video recordings online meetings presentations and live demos \
    the main idea is simple your script stays right next to your camera in the notch \
    so when you read your text you still keep natural eye contact \
    and Notch can follow your voice so when you stop speaking it pauses and when you continue it scrolls again \
    that makes it feel very natural Notch is useful for creators remote workers and presenters \
    because you can follow your script stay calm and deliver your message smoothly
    """

    /// Feeds a growing transcript word by word, one update per word, 200 ms apart.
    /// Returns every cursor value after each update.
    @discardableResult
    func speak(_ aligner: Aligner, _ words: [String], startTime: TimeInterval = 0, transcript: inout [String]) -> [Int] {
        var t = startTime
        var trail: [Int] = []
        for w in words {
            transcript.append(w)
            t += 0.2
            aligner.update(words: transcript, at: t)
            trail.append(aligner.cursor)
        }
        return trail
    }

    func tokens(_ s: String) -> [String] { Tokenizer.normalizeWords(s) }

    func testExactReadingReachesEndAndNeverRegresses() {
        let a = Aligner(script: script)
        var transcript: [String] = []
        let trail = speak(a, tokens(script), transcript: &transcript)
        XCTAssertEqual(a.cursor, a.tokens.count)
        XCTAssertEqual(trail, trail.sorted(), "cursor regressed during exact reading")
    }

    func testSkippedSentenceCatchesUp() {
        let a = Aligner(script: script)
        let all = tokens(script)
        // sentence 1: tokens 0..<10 ("this is Notch ... for Mac"); skip sentence 2 (10..<25); resume at "the main idea"
        let s1 = Array(all[0..<10])
        let resumeIndex = all.firstIndex(of: "main")! - 1  // "the main idea is simple ..."
        var transcript: [String] = []
        speak(a, s1, transcript: &transcript)
        XCTAssertEqual(a.cursor, 10)
        let rest = Array(all[resumeIndex...])
        let trail = speak(a, rest, startTime: 10, transcript: &transcript)
        // Within 4 spoken words of the new sentence the cursor must be inside it.
        let caughtUpAt = trail.firstIndex { $0 >= resumeIndex }
        XCTAssertNotNil(caughtUpAt)
        XCTAssertLessThanOrEqual(caughtUpAt ?? 99, 3, "took \((caughtUpAt ?? 99) + 1) words to catch up")
        XCTAssertEqual(a.cursor, a.tokens.count)
    }

    func testRepeatedWordTolerated() {
        let a = Aligner(script: script)
        var spoken = tokens(script)
        let i = spoken.firstIndex(of: "camera")!
        spoken.insert("the", at: i)   // "next to your the camera"? no: "... your camera" -> "... your the the camera"
        spoken.insert("the", at: i)
        var transcript: [String] = []
        let trail = speak(a, spoken, transcript: &transcript)
        XCTAssertEqual(a.cursor, a.tokens.count)
        for (p, c) in zip(trail, trail.dropFirst()) { XCTAssertGreaterThanOrEqual(c, p - 3) }
    }

    func testAdLibHoldsThenReturns() {
        let a = Aligner(script: script)
        let all = tokens(script)
        var transcript: [String] = []
        speak(a, Array(all[0..<12]), transcript: &transcript)
        XCTAssertEqual(a.cursor, 12)
        let adlib = ["um", "so", "basically", "what", "i", "want", "to", "mention", "here", "quickly"]
        let trail = speak(a, adlib, startTime: 10, transcript: &transcript)
        XCTAssertTrue(trail.allSatisfy { $0 >= 10 && $0 <= 13 }, "cursor drifted during ad-lib: \(trail)")
        speak(a, Array(all[12...]), startTime: 20, transcript: &transcript)
        XCTAssertEqual(a.cursor, a.tokens.count)
    }

    func testRestartOfSentenceMovesBackward() {
        let a = Aligner(script: script)
        let all = tokens(script)
        let sentenceStart = all.firstIndex(of: "main")! - 1   // "the main idea is simple your script stays right next to your camera in the notch"
        var transcript: [String] = []
        speak(a, Array(all[0..<sentenceStart]), transcript: &transcript)
        XCTAssertEqual(a.cursor, sentenceStart)
        // speak 7 words of the sentence, then restart it from the beginning
        speak(a, Array(all[sentenceStart..<(sentenceStart + 7)]), startTime: 10, transcript: &transcript)
        let before = a.cursor
        XCTAssertEqual(before, sentenceStart + 7)
        let trail = speak(a, Array(all[sentenceStart..<(sentenceStart + 12)]), startTime: 20, transcript: &transcript)
        XCTAssertTrue(trail.contains { $0 < before }, "expected an accepted backward move, got \(trail)")
        XCTAssertEqual(a.cursor, sentenceStart + 12)
    }

    func testNoiseWordsNeverMoveCursor() {
        let a = Aligner(script: script)
        var transcript: [String] = []
        speak(a, ["um", "uh", "hmm", "okay", "yeah", "right", "well", "hm"], transcript: &transcript)
        XCTAssertEqual(a.cursor, 0)
        let b = Aligner(script: script)
        b.reset(cursor: 30)
        var t2: [String] = []
        speak(b, ["um", "uh", "hmm", "okay", "yeah", "right", "well", "hm"], transcript: &t2)
        XCTAssertEqual(b.cursor, 30)
    }

    func testCursorNeverJumpsMoreThanSixtyTokens() {
        let long = (0..<300).map { "word\($0)" }.joined(separator: " ")
        let a = Aligner(script: long)
        var transcript: [String] = []
        let far = Array((200..<230).map { "word\($0)" })
        let trail = speak(a, far, transcript: &transcript)
        var prev = 0
        for c in trail { XCTAssertLessThanOrEqual(c - prev, 60); prev = c }
        // Also: a big in-window skip lands at most 60 ahead.
        let b = Aligner(script: long)
        var t2: [String] = []
        let near = Array((50..<60).map { "word\($0)" })
        let trail2 = speak(b, near, transcript: &t2)
        XCTAssertTrue(trail2.allSatisfy { $0 <= 60 }, "\(trail2)")
        XCTAssertEqual(b.cursor, 60)
    }

    func testDebounceLimitsRateOfChange() {
        let a = Aligner(script: script)
        let all = tokens(script)
        a.update(words: Array(all[0..<6]), at: 1.0)
        XCTAssertEqual(a.cursor, 6)
        a.update(words: Array(all[0..<8]), at: 1.05)   // within 150 ms: held
        XCTAssertEqual(a.cursor, 6)
        a.update(words: Array(all[0..<8]), at: 1.2)
        XCTAssertEqual(a.cursor, 8)
    }

    func testFuzzyMatchesRecognitionErrors() {
        let a = Aligner(script: script)
        var transcript: [String] = []
        // "teleprompter" misheard, "clearly" misheard
        speak(a, ["this", "is", "moody", "moody", "is", "a", "notch", "teleprompt", "for", "mac", "it", "helps", "you", "speak", "clearley"], transcript: &transcript)
        XCTAssertEqual(a.cursor, 15)
    }

    func testNumbersMatchSpelledForms() {
        let a = Aligner(script: "we have 3 modes and 20 hotkeys in version 2 today")
        a.update(words: ["we", "have", "three", "modes", "and", "twenty"], at: 1)
        XCTAssertEqual(a.cursor, 6)
    }

    // Review findings (independent Codex review, 2026-09-15)

    func testUnchangedTranscriptDoesNotAdvanceOverRepeatedPhrase() {
        let a = Aligner(script: "we are ready we are ready now")
        a.update(words: ["we", "are", "ready"], at: 1.0)
        XCTAssertEqual(a.cursor, 3)
        a.update(words: ["we", "are", "ready"], at: 1.3)
        XCTAssertEqual(a.cursor, 3, "identical transcript must not walk onto the next occurrence")
        a.update(words: ["we", "are", "ready"], at: 1.6)
        XCTAssertEqual(a.cursor, 3)
        a.update(words: ["we", "are", "ready", "we", "are", "ready", "now"], at: 2.0)
        XCTAssertEqual(a.cursor, 7)
    }

    func testWeakEvidenceNeverMovesBackward() {
        let a = Aligner(script: "red blue green gold black white orange purple")
        a.reset(cursor: 6)
        a.update(words: ["red", "blue", "green", "gold", "um", "uh"], at: 1.0)
        XCTAssertEqual(a.cursor, 6, "score ~0.55 must not move the cursor back")
    }

    func testShortScripts() {
        let one = Aligner(script: "hello")
        one.update(words: ["hello"], at: 1.0)
        XCTAssertEqual(one.cursor, 1)
        let two = Aligner(script: "thank you")
        two.update(words: ["um", "well", "okay", "thank", "you"], at: 1.0)
        XCTAssertEqual(two.cursor, 2)
    }

    func testContractionsMatchExpandedSpeech() {
        let a = Aligner(script: "I'm ready and we can't stop")
        a.update(words: ["I", "am", "ready", "and", "we", "cannot", "stop"], at: 1.0)
        XCTAssertEqual(a.cursor, a.tokens.count)
        let b = Aligner(script: "I'm ready and we can't stop")
        b.update(words: ["I'm", "ready", "and", "we", "can't", "stop"], at: 1.0)
        XCTAssertEqual(b.cursor, b.tokens.count)
    }

    func testPerformanceUnderOneMillisecondPerUpdate() {
        var rng = SystemRandomNumberGenerator()
        let vocab = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india", "juliet", "kilo", "lima", "mike", "november", "oscar", "papa", "quebec", "romeo", "sierra", "tango"]
        let words = (0..<2000).map { _ in vocab[Int.random(in: 0..<vocab.count, using: &rng)] }
        let a = Aligner(script: words.joined(separator: " "))
        var t: TimeInterval = 0
        let start = DispatchTime.now()
        let n = 500
        for i in 0..<n {
            t += 0.2
            a.update(words: Array(words[i..<(i + 6)]), at: t)
        }
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
        XCTAssertLessThan(elapsedMs / Double(n), 1.0, "avg \(elapsedMs / Double(n)) ms per update")
    }
}
