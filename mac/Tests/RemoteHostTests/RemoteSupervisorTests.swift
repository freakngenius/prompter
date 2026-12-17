import Darwin
import RemoteHost
import XCTest

/// Runs the real remote/server.mjs with real node on the test ports, with a scratch data folder and no Bonjour.
final class RemoteSupervisorTests: XCTestCase {
    private var dataDir: URL!
    private var supervisors: [RemoteSupervisor] = []
    private var listeners: [TestListener] = []
    private let queue = DispatchQueue(label: "remote-supervisor-tests")

    override func setUp() {
        dataDir = temporaryDirectory("supervisor")
    }

    override func tearDown() {
        for supervisor in supervisors {
            supervisor.stop()
            // A deliberately broken stop() must not leave a server behind for the next test.
            if let pid = supervisor.lastSpawnedPID, ProcessTools.isAlive(pid) { kill(pid, SIGKILL) }
        }
        supervisors = []
        listeners.forEach { $0.stop() }
        listeners = []
        try? FileManager.default.removeItem(at: dataDir)
        if !eventually(within: 3, { portsAreFree() }) { XCTFail("a test left something listening on the test ports") }
    }

    private func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PROMPTER_REMOTE_DATA"] = dataDir.path
        env["PROMPTER_REMOTE_NO_BONJOUR"] = "1"
        env.removeValue(forKey: "PROMPTER_REMOTE_NODE")
        return env
    }

    private func make(locator custom: NodeLocator? = nil, script: String = serverScriptPath) -> (RemoteSupervisor, StateLog) {
        let env = environment()
        let supervisor = RemoteSupervisor(
            config: RemoteConfig(pagePort: testPagePort, linkPort: testLinkPort),
            serverScript: script,
            logURL: dataDir.appendingPathComponent("server.log"),
            locator: custom ?? NodeLocator(environment: env, hints: nil),
            environment: env,
            callbackQueue: queue
        )
        let log = StateLog()
        supervisor.onState = { log.append($0) }
        supervisors.append(supervisor)
        return (supervisor, log)
    }

    private func listen(_ port: Int, _ behavior: TestListener.Behavior) throws -> TestListener {
        let listener = try XCTUnwrap(TestListener(port: port, behavior: behavior))
        listeners.append(listener)
        return listener
    }

    private func isRunningOwned(_ state: RemoteState) -> Bool { state == .running(owned: true) }

    func testServerScriptExists() {
        XCTAssertTrue(FileManager.default.fileExists(atPath: serverScriptPath), serverScriptPath)
    }

    func testStartRunsAnOwnedRemoteThatAnswers() {
        let (supervisor, log) = make()
        supervisor.start()
        XCTAssertEqual(log.waitForLast(within: 15, isRunningOwned), .running(owned: true))
        XCTAssertEqual(log.all.first, .starting)
        XCTAssertEqual(HealthProbe.probe(port: testPagePort), .prompterRemote)
        XCTAssertTrue(HealthProbe.isListening(port: testLinkPort))
        let pid = supervisor.ownedProcessID
        XCTAssertNotNil(pid)
        XCTAssertEqual(pid, supervisor.lastSpawnedPID)
        let logText = (try? String(contentsOf: dataDir.appendingPathComponent("server.log"), encoding: .utf8)) ?? ""
        XCTAssertTrue(logText.contains("Prompter remote is running"), "the server's output goes to the log")
    }

    func testStopFreesBothPortsWithinThreeSeconds() throws {
        let (supervisor, log) = make()
        supervisor.start()
        XCTAssertEqual(log.waitForLast(within: 15, isRunningOwned), .running(owned: true))
        let pid = try XCTUnwrap(supervisor.ownedProcessID)
        let started = Date()
        supervisor.stop()
        XCTAssertTrue(eventually(within: 3 - Date().timeIntervalSince(started)) { portsAreFree() }, "both ports refuse within 3 s")
        XCTAssertTrue(eventually(within: 1) { !ProcessTools.isAlive(pid) }, "the node process is gone")
        XCTAssertNil(supervisor.ownedProcessID)
        let statesBefore = log.all.count
        supervisor.stop() // idempotent
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(log.all.count, statesBefore, "a stopped supervisor reports nothing more")
    }

    func testSecondSupervisorJoinsAndLeavesTheFirstServing() {
        let (first, firstLog) = make()
        first.start()
        XCTAssertEqual(firstLog.waitForLast(within: 15, isRunningOwned), .running(owned: true))
        let (second, secondLog) = make()
        second.start()
        XCTAssertEqual(secondLog.waitForLast(within: 5) { $0 == .running(owned: false) }, .running(owned: false))
        XCTAssertNil(second.ownedProcessID)
        XCTAssertNil(second.lastSpawnedPID, "joining starts no second node")
        second.stop()
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(HealthProbe.probe(port: testPagePort), .prompterRemote, "the first remote still answers")
        XCTAssertNotNil(first.ownedProcessID)
    }

    func testJoinedRemoteThatStopsIsReported() {
        let (first, firstLog) = make()
        first.start()
        XCTAssertEqual(firstLog.waitForLast(within: 15, isRunningOwned), .running(owned: true))
        let (second, secondLog) = make()
        second.watchInterval = 0.25
        second.start()
        XCTAssertEqual(secondLog.waitForLast(within: 5) { $0 == .running(owned: false) }, .running(owned: false))
        first.stop()
        XCTAssertEqual(secondLog.waitForLast(within: 5) { $0 == .failed(.joinedRemoteStopped) }, .failed(.joinedRemoteStopped))
    }

    func testForeignProgramOnThePagePort() throws {
        _ = try listen(testPagePort, .otherHTTP)
        let (supervisor, log) = make()
        supervisor.start()
        XCTAssertEqual(log.waitForLast(within: 5) { $0 != .starting }, .failed(.pagePortTaken(port: testPagePort)))
        XCTAssertNil(supervisor.lastSpawnedPID)
    }

    func testForeignProgramOnTheLinkPort() throws {
        _ = try listen(testLinkPort, .silent)
        let (supervisor, log) = make()
        supervisor.start()
        XCTAssertEqual(log.waitForLast(within: 5) { $0 != .starting }, .failed(.linkPortTaken(port: testLinkPort)))
        XCTAssertNil(supervisor.lastSpawnedPID)
    }

    func testNoNodeGivesNodeMissing() {
        let none = NodeLocator(environment: [:], hints: nil, home: "/nonexistent", isExecutableFile: { _ in false }, listDirectory: { _ in [] })
        let (supervisor, log) = make(locator: none)
        supervisor.start()
        XCTAssertEqual(log.waitForLast(within: 5) { $0 != .starting }, .failed(.nodeMissing))
    }

    func testMissingServerScript() {
        let (supervisor, log) = make(script: dataDir.appendingPathComponent("nope/server.mjs").path)
        supervisor.start()
        XCTAssertEqual(log.waitForLast(within: 5) { $0 != .starting }, .failed(.serverFilesMissing))
    }

    func testKilledNodeGivesRemoteStopped() throws {
        let (supervisor, log) = make()
        supervisor.start()
        XCTAssertEqual(log.waitForLast(within: 15, isRunningOwned), .running(owned: true))
        let pid = try XCTUnwrap(supervisor.ownedProcessID)
        kill(pid, SIGKILL)
        let last = log.waitForLast(within: 5) { if case .failed = $0 { return true } else { return false } }
        XCTAssertEqual(last, .failed(.remoteStopped(exitCode: -SIGKILL)))
        XCTAssertNil(supervisor.ownedProcessID)
    }

    func testRetryAfterTheCauseIsGone() throws {
        let blocker = try listen(testPagePort, .garbage)
        let (supervisor, log) = make()
        supervisor.start()
        XCTAssertEqual(log.waitForLast(within: 5) { $0 != .starting }, .failed(.pagePortTaken(port: testPagePort)))
        blocker.stop()
        supervisor.retry()
        XCTAssertEqual(log.waitForLast(within: 15, isRunningOwned), .running(owned: true))
        XCTAssertEqual(log.all, [.starting, .failed(.pagePortTaken(port: testPagePort)), .starting, .running(owned: true)])
        supervisor.retry() // only from a failure
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(log.all.count, 4)
    }
}
