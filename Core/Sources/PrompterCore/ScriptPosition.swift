import Foundation

/// Maps between places in the script text and tokens. The Mac remote talks in UTF-16 offsets
/// (what JavaScript strings and NSString both count), the engine in token indexes.
public enum ScriptPosition {
    /// The word at `offset` in `text`, as the index of its first token. Between words it picks
    /// the word before, so a click on the punctuation or the empty space after a line's last
    /// word means that line; when a line break separates the two, it picks the word after, so
    /// a click in front of a line's first word, or on an empty line, means the next line.
    /// `tokens` must be Tokenizer's tokens for `text`.
    public static func tokenIndex(atUTF16Offset offset: Int, in tokens: [Token], text: String) -> Int {
        guard !tokens.isEmpty else { return 0 }
        // The first token that ends after `offset`: the word holding it, or the next word.
        var lo = 0
        var hi = tokens.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if tokens[mid].utf16Range.upperBound <= offset {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        if lo < tokens.count, tokens[lo].utf16Range.lowerBound <= offset { return lo }
        guard lo > 0 else { return 0 }
        var before = lo - 1
        while before > 0, tokens[before].isContinuation { before -= 1 }
        guard lo < tokens.count else { return before }
        let source = text as NSString
        let gapStart = min(tokens[lo - 1].utf16Range.upperBound, source.length)
        let gap = NSRange(location: gapStart, length: max(0, min(offset, source.length) - gapStart))
        let lineBreak = source.rangeOfCharacter(from: .newlines, options: [], range: gap).location != NSNotFound
        return lineBreak ? lo : before
    }
}
