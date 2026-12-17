import Darwin
import Foundation

/// One JSON object per line for the lifecycle test (PROMPTER_REMOTE_STATE_FILE). Each line is written with
/// a single write(2), so a reader never sees half a line and nothing waits in a buffer if the app is killed.
public final class StateReporter: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()

    public init?(path: String?) {
        guard let path, !path.isEmpty else { return nil }
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return nil }
        self.fd = fd
    }

    deinit { close(fd) }

    public func state(_ state: RemoteState, pid: Int32?, url: URL) { write(StateReporter.stateLine(state, pid: pid, url: url)) }
    public func page(loaded: Bool, url: String?, error: String?) { write(StateReporter.pageLine(loaded: loaded, url: url, error: error)) }
    public func snapshot(path: String) { write(StateReporter.line(["event": "snapshot", "path": path])) }
    public func quit() { write(StateReporter.line(["event": "quit"])) }

    private func write(_ line: String) {
        let bytes = Array((line + "\n").utf8)
        lock.lock()
        defer { lock.unlock() }
        _ = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    }

    // MARK: Lines (pure, for tests)

    public static func stateLine(_ state: RemoteState, pid: Int32?, url: URL) -> String {
        switch state {
        case .starting:
            return line(["event": "state", "state": "starting"])
        case .running(let owned):
            var fields: [String: Any] = ["event": "state", "state": "running", "owned": owned, "url": url.absoluteString]
            if owned, let pid { fields["pid"] = Int(pid) }
            return line(fields)
        case .failed(let failure):
            return line(["event": "state", "state": "failed", "reason": failure.reason, "title": failure.title, "detail": failure.detail])
        }
    }

    public static func pageLine(loaded: Bool, url: String?, error: String?) -> String {
        var fields: [String: Any] = ["event": "page", "loaded": loaded]
        if loaded { fields["url"] = url ?? "" } else { fields["error"] = error ?? "" }
        return line(fields)
    }

    public static func line(_ fields: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
