import Darwin
import Foundation

/// Decides whether to start the remote or join one that is already running, runs the node process it
/// starts, and stops only that one.
///
/// The remote never outlives the app because of one pipe: the server's standard input is a pipe whose
/// write end this object holds and never writes to. With PROMPTER_REMOTE_EXIT_ON_STDIN_CLOSE=1 the server
/// stops cleanly when that pipe closes, and the kernel closes it however this process ends, SIGKILL
/// included. There is deliberately no watchdog.
public final class RemoteSupervisor: @unchecked Sendable {
    public let config: RemoteConfig
    public let serverScript: String
    public let logURL: URL?
    public var readyTimeout: TimeInterval = 15
    public var watchInterval: TimeInterval = 2
    /// Delivered on the callback queue given at init, in order.
    public var onState: ((RemoteState) -> Void)?

    private let locator: NodeLocator
    private let environment: [String: String]
    private let callbackQueue: DispatchQueue
    private let work = DispatchQueue(label: "prompter-remote.supervisor")

    private enum Phase { case idle, starting, ownedRunning, joined, failed, stopped }

    private let lock = NSLock()
    private var phase = Phase.idle
    private var current: RemoteState?
    private var generation = 0
    private var stopping = false
    private var process: Process?
    private var stdinPipe: Pipe?
    private var watchTimer: DispatchSourceTimer?
    private var spawnedPID: Int32?

    public init(
        config: RemoteConfig,
        serverScript: String,
        logURL: URL?,
        locator: NodeLocator,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        callbackQueue: DispatchQueue = .main
    ) {
        self.config = config
        self.serverScript = serverScript
        self.logURL = logURL
        self.locator = locator
        self.environment = environment
        self.callbackQueue = callbackQueue
    }

    public var state: RemoteState? { locked { current } }

    /// The node process this supervisor started, while it runs as the remote.
    public var ownedProcessID: Int32? {
        locked {
            guard phase == .ownedRunning, let process, process.isRunning else { return nil }
            return process.processIdentifier
        }
    }

    /// The last node process this supervisor started, kept after it stops (for the state file).
    public var lastSpawnedPID: Int32? { locked { spawnedPID } }

    public func start() {
        let gen: Int? = locked {
            guard !stopping, phase == .idle || phase == .failed else { return nil }
            generation += 1
            phase = .starting
            return generation
        }
        guard let gen else { return }
        _ = transition(to: .starting, phase: .starting, gen)
        work.async { self.runStart(gen) }
    }

    /// Runs the start sequence again after a failure; does nothing in any other state.
    public func retry() {
        guard locked({ phase == .failed }) else { return }
        start()
    }

    /// Synchronous and idempotent, safe on the main thread. Never touches a remote this object did not start.
    public func stop(timeout: TimeInterval = 3) {
        let (timer, process, pipe) = locked { () -> (DispatchSourceTimer?, Process?, Pipe?) in
            stopping = true
            generation += 1
            phase = .stopped
            defer { watchTimer = nil; self.process = nil; stdinPipe = nil }
            return (watchTimer, self.process, stdinPipe)
        }
        timer?.cancel()
        if let process { RemoteSupervisor.terminate(process, stdin: pipe, timeout: timeout) }
    }

    // MARK: Start sequence (on the work queue)

    private func runStart(_ gen: Int) {
        guard isCurrent(gen) else { return }
        switch HealthProbe.probe(port: config.pagePort) {
        case .prompterRemote: return join(gen)
        case .otherProgram: return fail(.pagePortTaken(port: config.pagePort), gen)
        case .free, .unreachable: break
        }
        if HealthProbe.isListening(port: config.linkPort) { return fail(.linkPortTaken(port: config.linkPort), gen) }
        guard let node = locator.find() else { return fail(.nodeMissing, gen) }
        guard FileManager.default.fileExists(atPath: serverScript) else { return fail(.serverFilesMissing, gen) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [serverScript]
        var env = environment
        env["PROMPTER_REMOTE_EXIT_ON_STDIN_CLOSE"] = "1"
        // The parsed values, so the app and the server can never disagree about a port.
        env["PROMPTER_REMOTE_PORT"] = String(config.pagePort)
        env["PROMPTER_REMOTE_LAN_PORT"] = String(config.linkPort)
        process.environment = env
        let pipe = Pipe()
        process.standardInput = pipe
        let log = logURL.flatMap(LogFile.openForAppending)
        let stamp = ISO8601DateFormatter()
        stamp.timeZone = .current
        log?.write(Data("--- \(stamp.string(from: Date())) Prompter Remote started \(node) \(serverScript)\n".utf8))
        process.standardOutput = log ?? FileHandle.nullDevice
        process.standardError = log ?? FileHandle.nullDevice
        process.terminationHandler = { [weak self] finished in
            let code = RemoteSupervisor.exitCode(of: finished)
            self?.work.async { self?.childExited(gen, code: code) }
        }

        // Spawned under the lock so a stop() that comes in meanwhile either prevents it or sees the process.
        lock.lock()
        guard generation == gen, !stopping else { lock.unlock(); return }
        do {
            try process.run()
        } catch {
            lock.unlock()
            return fail(.couldNotStart(error.localizedDescription), gen)
        }
        self.process = process
        stdinPipe = pipe
        spawnedPID = process.processIdentifier
        lock.unlock()
        try? log?.close()

        let deadline = Date().addingTimeInterval(readyTimeout)
        while true {
            guard isCurrent(gen) else { return }
            if !process.isRunning { return exitedWhileStarting(gen, code: RemoteSupervisor.exitCode(of: process)) }
            if HealthProbe.probe(port: config.pagePort) == .prompterRemote, process.isRunning {
                _ = transition(to: .running(owned: true), phase: .ownedRunning, gen)
                return
            }
            if Date() > deadline {
                let taken: (Process?, Pipe?) = locked {
                    guard generation == gen else { return (nil, nil) }
                    defer { self.process = nil; stdinPipe = nil }
                    return (self.process, stdinPipe)
                }
                if let owned = taken.0 { RemoteSupervisor.terminate(owned, stdin: taken.1, timeout: 1) }
                return fail(.startTimedOut, gen)
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    private func exitedWhileStarting(_ gen: Int, code: Int32) {
        locked {
            if generation == gen { process = nil; stdinPipe = nil }
        }
        // The server prints "already running" and exits 0 when another remote won the race for the port.
        switch HealthProbe.probe(port: config.pagePort) {
        case .prompterRemote: join(gen)
        case .otherProgram: fail(.pagePortTaken(port: config.pagePort), gen)
        case .free, .unreachable:
            if HealthProbe.isListening(port: config.linkPort) {
                fail(.linkPortTaken(port: config.linkPort), gen)
            } else {
                fail(.remoteStopped(exitCode: code), gen)
            }
        }
    }

    private func childExited(_ gen: Int, code: Int32) {
        let mine: Bool = locked {
            guard generation == gen, !stopping, phase == .ownedRunning else { return false }
            process = nil
            stdinPipe = nil
            return true
        }
        guard mine else { return }
        // Another remote may have won the port while ours was still exiting; show that one instead of a failure.
        exitedWhileStarting(gen, code: code)
    }

    /// The exit status, or minus the signal number when a signal ended the process.
    static func exitCode(of process: Process) -> Int32 {
        process.terminationReason == .uncaughtSignal ? -process.terminationStatus : process.terminationStatus
    }

    private func join(_ gen: Int) {
        guard transition(to: .running(owned: false), phase: .joined, gen) else { return }
        var misses = 0
        let timer = DispatchSource.makeTimerSource(queue: work)
        timer.schedule(deadline: .now() + watchInterval, repeating: watchInterval)
        timer.setEventHandler { [weak self, weak timer] in
            guard let self else { return }
            guard self.locked({ self.generation == gen && self.phase == .joined && !self.stopping }) else {
                timer?.cancel()
                return
            }
            if HealthProbe.probe(port: self.config.pagePort) == .prompterRemote {
                misses = 0
            } else {
                misses += 1
            }
            if misses >= 2 {
                timer?.cancel()
                self.fail(.joinedRemoteStopped, gen)
            }
        }
        let kept: Bool = locked {
            guard generation == gen, !stopping else { return false }
            watchTimer = timer
            return true
        }
        if kept { timer.resume() }
    }

    private func fail(_ failure: LaunchFailure, _ gen: Int) {
        _ = transition(to: .failed(failure), phase: .failed, gen)
    }

    /// Records and delivers a state, unless a newer start or a stop has superseded this sequence.
    private func transition(to state: RemoteState, phase newPhase: Phase, _ gen: Int) -> Bool {
        let ok: Bool = locked {
            guard generation == gen, !stopping else { return false }
            phase = newPhase
            current = state
            return true
        }
        if ok { callbackQueue.async { self.onState?(state) } }
        return ok
    }

    private func isCurrent(_ gen: Int) -> Bool { locked { generation == gen && !stopping } }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: Stopping a process

    /// Closing the pipe asks the server to stop cleanly; the signals are only for a server that hangs.
    static func terminate(_ process: Process, stdin: Pipe?, timeout: TimeInterval) {
        try? stdin?.fileHandleForWriting.close()
        if waitForExit(process, timeout: timeout) { return }
        process.terminate()
        if waitForExit(process, timeout: 1) { return }
        let pid = process.processIdentifier
        // The server runs dns-sd as a child; a SIGKILL would leave it advertising a Mac that is gone.
        for child in ProcessTools.childPIDs(of: pid) { kill(child, SIGTERM) }
        kill(pid, SIGKILL)
        _ = waitForExit(process, timeout: 1)
    }

    private static func waitForExit(_ process: Process, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if Date() >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return true
    }
}
