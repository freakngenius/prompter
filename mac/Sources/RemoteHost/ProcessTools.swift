import Darwin
import Foundation

public enum ProcessTools {
    /// Direct children of a process, from libproc.
    public static func childPIDs(of pid: Int32) -> [Int32] {
        var buffer = [Int32](repeating: 0, count: 256)
        let count = buffer.withUnsafeMutableBytes {
            proc_listchildpids(pid, $0.baseAddress, Int32($0.count))
        }
        guard count > 0 else { return [] }
        return Array(buffer.prefix(Int(count))).filter { $0 > 0 }
    }

    public static func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}
