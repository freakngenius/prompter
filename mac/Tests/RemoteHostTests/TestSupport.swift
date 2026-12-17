import Darwin
import Foundation
import RemoteHost

// Test ports: never your real remote (4848/4849) or the ports other test suites use.
let testPagePort = 4868
let testLinkPort = 4869

/// The repo's remote/server.mjs, found from this file so the suite runs from any directory.
let serverScriptPath: String = {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("remote/server.mjs").path
}()

func temporaryDirectory(_ name: String) -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("prompter-remote-tests-\(name)-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Polls until the condition holds or the time runs out; true when it held.
func eventually(within seconds: TimeInterval, every interval: TimeInterval = 0.05, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        Thread.sleep(forTimeInterval: interval)
    }
    return condition()
}

func portsAreFree() -> Bool {
    HealthProbe.probe(port: testPagePort, timeout: 0.5) == .free && !HealthProbe.isListening(port: testLinkPort, timeout: 0.5)
}

/// A small TCP server on 127.0.0.1 that stands in for a remote or for some other program.
final class TestListener: @unchecked Sendable {
    enum Behavior {
        /// Answers the health check like a Prompter remote.
        case remote
        /// Answers HTTP, but as some other program.
        case otherHTTP
        /// Sends bytes that are not HTTP and hangs up.
        case garbage
        /// Accepts and never says anything.
        case silent
    }

    let port: Int
    private let fd: Int32
    private let behavior: Behavior
    private let lock = NSLock()
    private var running = true
    private var clients: [Int32] = []
    private let finished = DispatchSemaphore(value: 0)

    init?(port: Int, behavior: Behavior) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            close(fd)
            return nil
        }
        self.fd = fd
        self.port = port
        self.behavior = behavior
        Thread.detachNewThread { [self] in self.serve() }
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    private func serve() {
        while isRunning {
            var entry = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&entry, 1, 50) > 0 else { continue }
            let client = accept(fd, nil, nil)
            if client < 0 { continue }
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            handle(client)
        }
        finished.signal()
    }

    private func handle(_ client: Int32) {
        func send(_ text: String) {
            let bytes = Array(text.utf8)
            _ = bytes.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
        }
        switch behavior {
        case .silent:
            lock.lock()
            clients.append(client)
            lock.unlock()
            return
        case .garbage:
            send("hello, this is not HTTP\n")
        case .remote, .otherHTTP:
            readRequest(client)
            let body = behavior == .remote ? #"{"app":"prompter-remote","version":1}"# : #"{"app":"something-else"}"#
            send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)")
        }
        close(client)
    }

    private func readRequest(_ client: Int32) {
        var data = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: 1024)
        let deadline = Date().addingTimeInterval(0.5)
        while Date() < deadline, !String(decoding: data, as: UTF8.self).contains("\r\n\r\n") {
            var entry = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
            guard poll(&entry, 1, 50) > 0 else { continue }
            let n = buffer.withUnsafeMutableBytes { read(client, $0.baseAddress, $0.count) }
            if n <= 0 { return }
            data += buffer[0..<n]
        }
    }

    func stop() {
        lock.lock()
        let wasRunning = running
        running = false
        let open = clients
        clients = []
        lock.unlock()
        guard wasRunning else { return }
        _ = finished.wait(timeout: .now() + 2)
        open.forEach { close($0) }
        close(fd)
    }

    deinit { stop() }
}

/// Collects the states a supervisor reports, in order.
final class StateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [RemoteState] = []

    func append(_ state: RemoteState) {
        lock.lock()
        states.append(state)
        lock.unlock()
    }

    var all: [RemoteState] {
        lock.lock()
        defer { lock.unlock() }
        return states
    }

    var last: RemoteState? { all.last }

    func waitForLast(within seconds: TimeInterval, _ match: (RemoteState) -> Bool) -> RemoteState? {
        _ = eventually(within: seconds) { last.map(match) ?? false }
        return last
    }
}
