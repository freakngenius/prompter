// Copied from Notch Reader (Sources/NotchReaderCore) on 2026-09-25 so both apps follow speech the same way.
import Foundation

public struct AlignerConfig: Equatable {
    /// Number of most recent recognised words compared (W).
    public var windowWords = 6
    public var searchBack = 8
    public var searchForward = 60
    public var acceptScore = 0.5
    public var backwardAcceptScore = 0.8
    public var fuzzyThreshold = 0.8
    public var fuzzyWeight = 0.8
    public var forwardPenalty = 0.004
    public var backwardPenalty = 0.02
    public var debounce: TimeInterval = 0.15
    public init() {}
}

/// Maps a stream of recognised words onto the script and keeps a cursor (script token index)
/// that never runs ahead of what was said and rarely falls behind. Pure Swift.
public final class Aligner {
    public let tokens: [String]
    public var config: AlignerConfig
    public private(set) var cursor: Int = 0
    public private(set) var lastScore: Double = 0
    public private(set) var lastChangeTime: TimeInterval = -.infinity

    /// Script tokens as ids into `distinct` so similarity can be cached per distinct word.
    private let ids: [Int]
    private let distinct: [[UInt32]]
    /// recognised word → (distinct id → match weight). Bounded; cleared when it grows large.
    private var cache: [String: [Int: Double]] = [:]

    public init(scriptTokens: [String], config: AlignerConfig = AlignerConfig()) {
        tokens = scriptTokens
        self.config = config
        var index: [String: Int] = [:]
        var distinct: [[UInt32]] = []
        var ids: [Int] = []
        ids.reserveCapacity(scriptTokens.count)
        for t in scriptTokens {
            let c = Aligner.canonicalize(t)
            if let id = index[c] {
                ids.append(id)
            } else {
                index[c] = distinct.count
                ids.append(distinct.count)
                distinct.append(Aligner.scalars(c))
            }
        }
        self.ids = ids
        self.distinct = distinct
    }

    public convenience init(script: String, config: AlignerConfig = AlignerConfig()) {
        self.init(scriptTokens: Tokenizer.normalizeWords(script), config: config)
    }

    public func reset(cursor: Int = 0) {
        self.cursor = max(0, min(cursor, tokens.count))
        lastChangeTime = -.infinity
        lastScore = 0
    }

    /// Feed the full recognised transcript so far (or at least its last W words).
    /// Returns the new cursor when it changed, nil when the aligner held position.
    @discardableResult
    public func update(words: [String], at time: TimeInterval) -> Int? {
        guard !tokens.isEmpty else { return nil }
        let normalised = reconcileCompounds(
            words.suffix(config.windowWords * 2).flatMap { Tokenizer.normalizedForms($0) },
            lo: max(0, cursor - config.searchBack),
            hi: min(tokens.count, cursor + config.searchForward)
        )
        let w = min(config.windowWords, normalised.count, tokens.count)
        guard w >= 2 || (w == 1 && tokens.count == 1) else { return nil }
        let recent = Array(normalised.suffix(w)).map { Aligner.canonicalize($0) }
        if cache.count > 64 { cache.removeAll(keepingCapacity: true) }

        let lo = max(0, cursor - config.searchBack)
        let hi = min(tokens.count - w, cursor + config.searchForward - w)
        guard hi >= lo else { return nil }

        var bestPos = -1
        var bestScore = -Double.infinity
        var bestLastMatched = -1
        for p in lo...hi {
            var matches = 0.0
            var lastMatched = -1
            for k in 0..<w {
                let m = match(recent[k], ids[p + k])
                if m > 0 {
                    matches += m
                    lastMatched = k
                }
            }
            var score = matches / Double(w)
            // Distance is measured where the cursor would land, so re-hearing the words
            // just spoken (window ending at the cursor) carries no penalty and never
            // walks onto a later repetition of the same phrase.
            let landing = p + w
            if landing >= cursor {
                score -= Double(landing - cursor) * config.forwardPenalty
            } else {
                score -= Double(cursor - landing) * config.backwardPenalty
            }
            if score > bestScore {
                bestScore = score
                bestPos = p
                bestLastMatched = lastMatched
            }
        }
        guard bestPos >= 0, bestLastMatched >= 0 else { return nil }
        // The cursor lands after the last word that was actually heard, never after
        // trailing words that did not match (ad libs, half-recognised words).
        let newCursor = bestPos + bestLastMatched + 1
        guard newCursor != cursor else { return nil }

        // Backward moves need strong evidence; forward moves the normal threshold.
        let accepted = newCursor < cursor ? bestScore >= config.backwardAcceptScore : bestScore >= config.acceptScore
        guard accepted else { return nil }
        guard time - lastChangeTime >= config.debounce else { return nil }

        lastChangeTime = time
        lastScore = bestScore
        cursor = newCursor
        return cursor
    }

    /// The recogniser and the script often disagree on word boundaries: "ChatGPT" is heard as
    /// "chat GPT", "non-technical" (two script tokens) as "nontechnical". The window compares
    /// position by position, so one such split shifts every later word until it leaves the
    /// window, which can leave the last words of a script unconfirmed. Rejoin or split heard
    /// words so they line up with the script tokens near the cursor. Added in Prompter.
    func reconcileCompounds(_ heard: [String], lo: Int, hi: Int) -> [String] {
        guard hi - lo >= 1, !heard.isEmpty else { return heard }
        let nearby = Set(tokens[lo..<hi])
        var adjacent = Set<String>()                   // "a b" when a, b are neighbours in the script
        var joined: [String: (String, String)] = [:]   // "ab" -> (a, b) for script neighbours a, b
        var i = lo
        while i + 1 < hi {
            adjacent.insert(tokens[i] + " " + tokens[i + 1])
            let c = tokens[i] + tokens[i + 1]
            if !nearby.contains(c) { joined[c] = (tokens[i], tokens[i + 1]) }
            i += 1
        }
        var out: [String] = []
        out.reserveCapacity(heard.count + 2)
        var k = 0
        while k < heard.count {
            let h = heard[k]
            if k + 1 < heard.count {
                let next = heard[k + 1]
                if nearby.contains(h + next) && !adjacent.contains(h + " " + next) {
                    out.append(h + next)
                    k += 2
                    continue
                }
            }
            if !nearby.contains(h), let split = joined[h] {
                out.append(split.0)
                out.append(split.1)
            } else {
                out.append(h)
            }
            k += 1
        }
        return out
    }

    // MARK: - Matching

    private func match(_ word: String, _ id: Int) -> Double {
        if let hit = cache[word]?[id] { return hit }
        let value = similarity(Aligner.scalars(word), distinct[id])
        cache[word, default: [:]][id] = value
        return value
    }

    private func similarity(_ a: [UInt32], _ b: [UInt32]) -> Double {
        if a == b { return 1.0 }
        let maxLen = max(a.count, b.count)
        if maxLen < 3 { return 0 }
        // Cheap length gate before running the DP.
        if Double(abs(a.count - b.count)) / Double(maxLen) > (1 - config.fuzzyThreshold) { return 0 }
        let d = Aligner.levenshtein(a, b)
        let ratio = 1.0 - Double(d) / Double(maxLen)
        return ratio >= config.fuzzyThreshold ? config.fuzzyWeight : 0
    }

    static func scalars(_ s: String) -> [UInt32] { s.unicodeScalars.map(\.value) }

    static func levenshtein(_ a: [UInt32], _ b: [UInt32]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = [Int](0...b.count)
        var cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }

    /// Alias table: spelled numbers map to digits so "three" matches "3".
    static let numberWords: [String: String] = [
        "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6",
        "seven": "7", "eight": "8", "nine": "9", "ten": "10", "eleven": "11", "twelve": "12",
        "thirteen": "13", "fourteen": "14", "fifteen": "15", "sixteen": "16", "seventeen": "17",
        "eighteen": "18", "nineteen": "19", "twenty": "20", "thirty": "30", "forty": "40",
        "fifty": "50", "sixty": "60", "seventy": "70", "eighty": "80", "ninety": "90",
        "hundred": "100", "thousand": "1000", "million": "1000000",
        // Spanish
        "cero": "0", "uno": "1", "una": "1", "dos": "2", "tres": "3", "cuatro": "4", "cinco": "5",
        "seis": "6", "siete": "7", "ocho": "8", "nueve": "9", "diez": "10", "veinte": "20",
        "treinta": "30", "cuarenta": "40", "cincuenta": "50", "cien": "100", "mil": "1000",
    ]

    static func canonicalize(_ word: String) -> String {
        numberWords[word] ?? word
    }
}
