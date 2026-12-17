import Foundation
import QuartzCore

/// Smoothness measured on the device itself. Launched with `-frameTrace`, the engine records
/// the scroll position on every frame it drives, and this appends the rows to
/// Documents/frame-trace.csv once a second, off the main thread so the writing never costs a
/// frame. Inert without the argument, which only a developer can pass (Xcode, or
/// `devicectl device process launch`). `Scripts/trace-check.py` judges a trace.
final class FrameTrace {
    static let isEnabled = ProcessInfo.processInfo.arguments.contains("-frameTrace")
    static let fileName = "frame-trace.csv"

    private struct Row {
        let time: CFTimeInterval
        let target: CFTimeInterval
        let shown: Double
        let exact: Double?
        let running: Bool
        let speech: Bool
        let cursor: Int
        let goal: Double?
    }

    private var rows: [Row] = []
    private var lastFlush: CFTimeInterval = 0
    private let queue = DispatchQueue(label: "Prompter.FrameTrace", qos: .utility)
    private let handle: FileHandle?

    init() {
        let url = URL.documentsDirectory.appending(path: Self.fileName)
        let header = "time,target,shown,exact,running,speech,cursor,goal\n"
        FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: Data(header.utf8))
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        rows.reserveCapacity(256)
    }

    /// `shown` is where the text is; `exact` is the unrounded position the engine aims for;
    /// `goal` is where speech mode's glide is heading.
    func record(link: CADisplayLink, shown: Double, exact: Double?, running: Bool, speech: Bool, cursor: Int, goal: Double?) {
        rows.append(Row(
            time: link.timestamp,
            target: link.targetTimestamp,
            shown: shown,
            exact: exact,
            running: running,
            speech: speech,
            cursor: cursor,
            goal: goal
        ))
        if link.timestamp - lastFlush >= 1 {
            flush()
            lastFlush = link.timestamp
        }
    }

    func flush() {
        guard !rows.isEmpty, let handle else { return }
        let batch = rows
        rows.removeAll(keepingCapacity: true)
        queue.async {
            var text = ""
            for row in batch {
                let exact = row.exact.map { String($0) } ?? ""
                let goal = row.goal.map { String($0) } ?? ""
                text += "\(row.time),\(row.target),\(row.shown),\(exact),\(row.running ? 1 : 0),\(row.speech ? 1 : 0),\(row.cursor),\(goal)\n"
            }
            try? handle.write(contentsOf: Data(text.utf8))
        }
    }
}
