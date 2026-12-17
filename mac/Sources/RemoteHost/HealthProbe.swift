import Darwin
import Foundation

public enum ProbeResult: Equatable, Sendable {
    /// Nothing listens on the port.
    case free
    /// A Prompter remote answered its health check.
    case prompterRemote
    /// Something accepted the connection but did not answer as a Prompter remote.
    case otherProgram
    /// The connection failed some other way.
    case unreachable
}

/// Synchronous checks on 127.0.0.1 with plain sockets. URLSession would need a run loop or async
/// context and adds its own retries; the supervisor wants one answer within a known time.
public enum HealthProbe {
    public static func request(port: Int) -> String {
        "GET /api/health HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n\r\n"
    }

    public static func probe(port: Int, timeout: TimeInterval = 1) -> ProbeResult {
        let deadline = Date().addingTimeInterval(timeout)
        let fd: Int32
        switch connect(port: port, deadline: deadline) {
        case .refused: return .free
        case .failed: return .unreachable
        case .connected(let socket): fd = socket
        }
        defer { close(fd) }
        guard send(fd, Array(request(port: port).utf8), deadline: deadline) else {
            return .otherProgram
        }
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while response.count < 65536 {
            guard wait(fd, for: Int16(POLLIN), until: deadline) else { break }
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, min($0.count, 65536 - response.count)) }
            if n <= 0 { break }
            response.append(contentsOf: buffer[0..<n])
        }
        return classify(response: response)
    }

    public static func isListening(port: Int, timeout: TimeInterval = 1) -> Bool {
        if case .connected(let fd) = connect(port: port, deadline: Date().addingTimeInterval(timeout)) {
            close(fd)
            return true
        }
        return false
    }

    /// The response to the health request, as bytes, decides between a Prompter remote and anything else.
    public static func classify(response: Data) -> ProbeResult {
        let separator = Data("\r\n\r\n".utf8)
        guard let split = response.range(of: separator),
              let head = String(data: response[response.startIndex..<split.lowerBound], encoding: .utf8)
        else { return .otherProgram }
        let lines = head.components(separatedBy: "\r\n")
        let status = lines[0].split(separator: " ")
        guard status.count >= 2, status[0].hasPrefix("HTTP/1."), status[1] == "200" else { return .otherProgram }
        var body = Data(response[split.upperBound...])
        let chunked = lines.dropFirst().contains {
            let pair = $0.split(separator: ":", maxSplits: 1)
            return pair.count == 2 && pair[0].trimmingCharacters(in: .whitespaces).lowercased() == "transfer-encoding"
                && pair[1].lowercased().contains("chunked")
        }
        if chunked {
            guard let decoded = dechunk(body) else { return .otherProgram }
            body = decoded
        }
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              json["app"] as? String == "prompter-remote"
        else { return .otherProgram }
        return .prompterRemote
    }

    private static func dechunk(_ data: Data) -> Data? {
        var out = Data()
        var rest = data[...]
        let crlf = Data("\r\n".utf8)
        while let line = rest.range(of: crlf) {
            let sizeText = String(decoding: rest[rest.startIndex..<line.lowerBound], as: UTF8.self)
            guard let size = Int(sizeText.split(separator: ";").first ?? "", radix: 16) else { return nil }
            if size == 0 { return out }
            let start = line.upperBound
            guard rest.distance(from: start, to: rest.endIndex) >= size else { return nil }
            let end = rest.index(start, offsetBy: size)
            out.append(rest[start..<end])
            rest = rest[end...]
            if rest.starts(with: crlf) { rest = rest.dropFirst(2) }
        }
        return out.isEmpty ? nil : out
    }

    // MARK: Sockets

    private enum Connection { case connected(Int32), refused, failed }

    private static func connect(port: Int, deadline: Date) -> Connection {
        guard (1...65535).contains(port) else { return .failed }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return .failed }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var problem: Int32 = result == 0 ? 0 : errno
        if result != 0 && problem == EINPROGRESS {
            guard wait(fd, for: Int16(POLLOUT), until: deadline) else {
                close(fd)
                return .failed
            }
            var length = socklen_t(MemoryLayout<Int32>.size)
            problem = 0
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &problem, &length)
        }
        if problem == 0 { return .connected(fd) }
        close(fd)
        return problem == ECONNREFUSED ? .refused : .failed
    }

    private static func send(_ fd: Int32, _ bytes: [UInt8], deadline: Date) -> Bool {
        var sent = 0
        while sent < bytes.count {
            guard wait(fd, for: Int16(POLLOUT), until: deadline) else { return false }
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + sent, bytes.count - sent) }
            if n < 0 && errno != EAGAIN && errno != EINTR { return false }
            if n > 0 { sent += n }
        }
        return true
    }

    /// True when the socket is ready before the deadline (or reports an error, which the next call surfaces).
    private static func wait(_ fd: Int32, for events: Int16, until deadline: Date) -> Bool {
        while true {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { return false }
            var entry = pollfd(fd: fd, events: events, revents: 0)
            let n = poll(&entry, 1, Int32(max(1, (left * 1000).rounded(.up))))
            if n > 0 { return true }
            if n == 0 { return false }
            if errno != EINTR { return false }
        }
    }
}
