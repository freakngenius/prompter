import Foundation

public enum LogFile {
    public static func defaultURL(home: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: home).appendingPathComponent("Library/Logs/Prompter Remote/server.log")
    }

    /// Keeps one older log so the file never grows without bound across launches.
    public static func rotateIfNeeded(_ url: URL, limit: Int = 1_000_000) {
        let manager = FileManager.default
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? Int, size > limit else { return }
        let old = URL(fileURLWithPath: url.path + ".1")
        try? manager.removeItem(at: old)
        try? manager.moveItem(at: url, to: old)
    }

    /// Opened for appending; nil when the log cannot be written, and the server's output is then dropped.
    static func openForAppending(_ url: URL) -> FileHandle? {
        let manager = FileManager.default
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
        return fd >= 0 ? FileHandle(fileDescriptor: fd, closeOnDealloc: true) : nil
    }
}
