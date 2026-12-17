// Copied from Notch Reader (Sources/NotchReaderCore) on 2026-09-25 so both apps follow speech the same way.
import Foundation

/// A word from the script with its normalised form and where it lives in the source text.
public struct Token: Equatable {
    /// Lowercased, punctuation and apostrophes removed. Used for alignment.
    public let text: String
    /// The word as written.
    public let original: String
    public let range: Range<String.Index>
    /// UTF-16 offsets into the source string (what CoreText and NSTextView use).
    public let utf16Range: Range<Int>
    /// True for the second and later tokens of an expanded contraction ("don't" → do, not).
    public let isContinuation: Bool

    public init(text: String, original: String, range: Range<String.Index>, utf16Range: Range<Int>, isContinuation: Bool = false) {
        self.text = text
        self.original = original
        self.range = range
        self.utf16Range = utf16Range
        self.isContinuation = isContinuation
    }
}

public enum Tokenizer {
    static let apostrophes: Set<Character> = ["'", "’", "‘", "ʼ", "`"]

    /// Splits `text` into word tokens. A word is a run of letters and digits; an apostrophe
    /// between letters ("don't") and a comma or period between digits ("1,000", "3.5") stay inside.
    /// Hyphens and slashes split words. Tokens whose normalised form is empty are dropped.
    public static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var i = text.startIndex
        var offset = 0 // utf16 offset of i
        let end = text.endIndex
        while i < end {
            let c = text[i]
            guard isWordChar(c) else {
                offset += c.utf16.count
                i = text.index(after: i)
                continue
            }
            let start = i
            let startOffset = offset
            var j = text.index(after: i)
            var jOffset = offset + c.utf16.count
            while j < end {
                let cj = text[j]
                if isWordChar(cj) {
                    jOffset += cj.utf16.count
                    j = text.index(after: j)
                    continue
                }
                let next = text.index(after: j)
                if next < end {
                    let cn = text[next]
                    let prev = text[text.index(before: j)]
                    if apostrophes.contains(cj) && cn.isLetter && prev.isLetter {
                        jOffset += cj.utf16.count
                        j = next
                        continue
                    }
                    if (cj == "," || cj == ".") && prev.isNumber && cn.isNumber {
                        jOffset += cj.utf16.count
                        j = next
                        continue
                    }
                }
                break
            }
            let original = String(text[start..<j])
            for (k, norm) in normalizedForms(original).enumerated() {
                tokens.append(Token(text: norm, original: original, range: start..<j, utf16Range: startOffset..<jOffset, isContinuation: k > 0))
            }
            i = j
            offset = jOffset
        }
        return tokens
    }

    static func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber }

    /// Normalises one word: lowercase, apostrophes dropped ("don't" → "dont"), thousands
    /// separators removed, anything that is not a letter, digit or decimal point stripped.
    public static func normalize(_ word: String) -> String {
        var s = word.lowercased()
        s.removeAll { apostrophes.contains($0) || $0 == "," }
        s = String(s.filter { $0.isLetter || $0.isNumber || $0 == "." })
        while s.hasPrefix(".") { s.removeFirst() }
        while s.hasSuffix(".") { s.removeLast() }
        return s
    }

    /// Tokenises a phrase (for example a recognised transcript) into normalised words.
    public static func normalizeWords(_ phrase: String) -> [String] {
        tokenize(phrase).map(\.text)
    }

    /// Words as written (expanded contractions count once).
    public static func wordCount(_ tokens: [Token]) -> Int {
        tokens.reduce(0) { $0 + ($1.isContinuation ? 0 : 1) }
    }

    /// Normalised token(s) for one written word. Contractions expand to the words a speaker
    /// (and the recogniser) may produce, applied identically to script and transcript so
    /// "I'm" and "I am" align. The apostrophe form is lowercased with straight quotes.
    public static func normalizedForms(_ word: String) -> [String] {
        var w = word.lowercased()
        for a in apostrophes where a != "'" { w = w.replacingOccurrences(of: String(a), with: "'") }
        if let exact = contractionTable[w] { return exact }
        if w.hasSuffix("n't"), w.count > 3 { return [normalize(String(w.dropLast(3))), "not"] }
        for (suffix, expansion) in suffixContractions where w.hasSuffix(suffix) && w.count > suffix.count {
            let stem = String(w.dropLast(suffix.count))
            // "o'clock"-style words are not contractions of a pronoun/noun + verb.
            if stem.count >= 1 { return [normalize(stem), expansion] }
        }
        let n = normalize(w)
        return n.isEmpty ? [] : [n]
    }

    static let contractionTable: [String: [String]] = [
        "can't": ["can", "not"], "won't": ["will", "not"], "shan't": ["shall", "not"],
        "ain't": ["is", "not"], "let's": ["let", "us"], "y'all": ["you", "all"],
        "o'clock": ["oclock"], "ma'am": ["maam"], "cannot": ["can", "not"],
    ]

    /// Suffix → expansion, checked in order.
    static let suffixContractions: [(String, String)] = [
        ("'re", "are"), ("'ve", "have"), ("'ll", "will"), ("'m", "am"), ("'d", "would"), ("'s", "is"),
    ]
}
