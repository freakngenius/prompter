// Copied from Notch Reader (Sources/NotchReaderCore) on 2026-09-25: imported .md scripts read as plain text.
import Foundation

/// Reduces Markdown to the words a reader would say out loud.
/// Headings, emphasis, links (text kept), images (alt kept), lists, block quotes,
/// inline and fenced code markers and horizontal rules are removed. Blank lines are
/// collapsed to a single paragraph break.
public enum MarkdownStrip {
    private static let heading = try! NSRegularExpression(pattern: #"^\s{0,3}#{1,6}\s+"#)
    private static let blockquote = try! NSRegularExpression(pattern: #"^\s{0,3}>\s?"#)
    private static let listMarker = try! NSRegularExpression(pattern: #"^\s*(?:[-*+]|\d+[.)])\s+"#)
    private static let rule = try! NSRegularExpression(pattern: #"^\s*(?:(?:-\s*){3,}|(?:\*\s*){3,}|(?:_\s*){3,})$"#)
    private static let image = try! NSRegularExpression(pattern: #"!\[([^\]]*)\]\([^)]*\)"#)
    private static let link = try! NSRegularExpression(pattern: #"\[([^\]]*)\]\([^)]*\)"#)
    private static let inlineCode = try! NSRegularExpression(pattern: #"`([^`]*)`"#)
    private static let strong = try! NSRegularExpression(pattern: #"(\*\*|__)(.+?)\1"#)
    private static let emphasis = try! NSRegularExpression(pattern: #"(?<![\w*])(\*|_)(?!\s)(.+?)(?<!\s)\1(?![\w*])"#)
    private static let strike = try! NSRegularExpression(pattern: #"~~(.+?)~~"#)
    private static let escapes = try! NSRegularExpression(pattern: #"\\([\\`*_{}\[\]()#+\-.!>~])"#)

    public static func strip(_ markdown: String) -> String {
        var out: [String] = []
        var inFence = false
        for raw in markdown.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if inFence {
                out.append(raw)
                continue
            }
            if matches(rule, trimmed) {
                out.append("")
                continue
            }
            var line = raw
            line = replace(heading, in: line, with: "")
            line = replace(blockquote, in: line, with: "")
            line = replace(listMarker, in: line, with: "")
            line = replace(image, in: line, with: "$1")
            line = replace(link, in: line, with: "$1")
            line = replace(inlineCode, in: line, with: "$1")
            line = replace(strong, in: line, with: "$2")
            line = replace(emphasis, in: line, with: "$2")
            line = replace(strike, in: line, with: "$1")
            line = line.replacingOccurrences(of: "**", with: "")
            line = replace(escapes, in: line, with: "$1")
            out.append(line)
        }
        // Collapse blank runs, trim leading/trailing blanks.
        var result: [String] = []
        for line in out {
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if blank {
                if let last = result.last, !last.isEmpty { result.append("") }
            } else {
                result.append(line.trimmingCharacters(in: .whitespaces))
            }
        }
        while result.last?.isEmpty == true { result.removeLast() }
        return result.joined(separator: "\n")
    }

    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static func replace(_ re: NSRegularExpression, in s: String, with template: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }
}
