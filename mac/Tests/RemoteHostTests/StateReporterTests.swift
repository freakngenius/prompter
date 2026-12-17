import RemoteHost
import XCTest

final class StateReporterTests: XCTestCase {
    private let url = URL(string: "http://127.0.0.1:4848/")!

    private func object(_ line: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]) ?? [:]
    }

    func testStartingLine() {
        let fields = object(StateReporter.stateLine(.starting, pid: nil, url: url))
        XCTAssertEqual(fields.count, 2)
        XCTAssertEqual(fields["event"] as? String, "state")
        XCTAssertEqual(fields["state"] as? String, "starting")
    }

    func testRunningOwnedCarriesThePid() {
        let line = StateReporter.stateLine(.running(owned: true), pid: 4242, url: url)
        let fields = object(line)
        XCTAssertEqual(fields["event"] as? String, "state")
        XCTAssertEqual(fields["state"] as? String, "running")
        XCTAssertEqual(fields["owned"] as? Bool, true)
        XCTAssertEqual(fields["pid"] as? Int, 4242)
        XCTAssertEqual(fields["url"] as? String, "http://127.0.0.1:4848/")
        XCTAssertTrue(line.contains(#""owned":true"#), "a JSON boolean, not a number")
        XCTAssertFalse(line.contains("\n"))
    }

    func testRunningJoinedHasNoPid() {
        let fields = object(StateReporter.stateLine(.running(owned: false), pid: 4242, url: url))
        XCTAssertEqual(fields["owned"] as? Bool, false)
        XCTAssertNil(fields["pid"])
    }

    func testFailedLine() {
        let failure = LaunchFailure.pagePortTaken(port: 4848)
        let fields = object(StateReporter.stateLine(.failed(failure), pid: nil, url: url))
        XCTAssertEqual(fields["state"] as? String, "failed")
        XCTAssertEqual(fields["reason"] as? String, "pagePortTaken")
        XCTAssertEqual(fields["title"] as? String, failure.title)
        XCTAssertEqual(fields["detail"] as? String, failure.detail)
    }

    func testPageLines() {
        let loaded = object(StateReporter.pageLine(loaded: true, url: "http://127.0.0.1:4848/", error: nil))
        XCTAssertEqual(loaded["event"] as? String, "page")
        XCTAssertEqual(loaded["loaded"] as? Bool, true)
        XCTAssertEqual(loaded["url"] as? String, "http://127.0.0.1:4848/")
        XCTAssertNil(loaded["error"])
        let failed = object(StateReporter.pageLine(loaded: false, url: nil, error: "Could not connect"))
        XCTAssertEqual(failed["loaded"] as? Bool, false)
        XCTAssertEqual(failed["error"] as? String, "Could not connect")
        XCTAssertNil(failed["url"])
    }

    func testWritesOneLinePerEventToTheFile() throws {
        let dir = temporaryDirectory("reporter")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("state.jsonl").path
        let reporter = try XCTUnwrap(StateReporter(path: path))
        reporter.state(.starting, pid: nil, url: url)
        reporter.state(.running(owned: true), pid: 7, url: url)
        reporter.page(loaded: true, url: url.absoluteString, error: nil)
        reporter.snapshot(path: "/tmp/shot.png")
        reporter.quit()
        // Read without closing: each line must already be on disk.
        let lines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 5)
        XCTAssertEqual(object(lines[1])["pid"] as? Int, 7)
        XCTAssertEqual(object(lines[3])["event"] as? String, "snapshot")
        XCTAssertEqual(object(lines[3])["path"] as? String, "/tmp/shot.png")
        XCTAssertEqual(lines[4], #"{"event":"quit"}"#)
    }

    func testNoPathMeansNoReporter() {
        XCTAssertNil(StateReporter(path: nil))
        XCTAssertNil(StateReporter(path: ""))
    }
}
