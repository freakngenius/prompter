import RemoteHost
import XCTest

final class HealthProbeTests: XCTestCase {
    private func response(_ text: String) -> Data { Data(text.utf8) }

    func testRequestNamesTheHostTheServerAccepts() {
        XCTAssertEqual(HealthProbe.request(port: 4868), "GET /api/health HTTP/1.1\r\nHost: 127.0.0.1:4868\r\nConnection: close\r\n\r\n")
    }

    func testClassifiesTheRemotesAnswer() {
        let body = #"{"app":"prompter-remote","version":1}"#
        XCTAssertEqual(HealthProbe.classify(response: response(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        )), .prompterRemote)
    }

    func testClassifiesAChunkedAnswer() {
        let body = #"{"app":"prompter-remote","version":1}"#
        let size = String(body.utf8.count, radix: 16)
        XCTAssertEqual(HealthProbe.classify(response: response(
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n\(size)\r\n\(body)\r\n0\r\n\r\n"
        )), .prompterRemote)
    }

    func testAnythingElseIsAnotherProgram() {
        let cases = [
            "HTTP/1.1 404 Not Found\r\nContent-Length: 39\r\n\r\n{\"app\":\"prompter-remote\",\"version\":1}",
            "HTTP/1.1 200 OK\r\nContent-Length: 15\r\n\r\n{\"app\":\"other\"}",
            "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html>hello</html>",
            "HTTP/1.1 200 OK\r\n\r\n[\"prompter-remote\"]",
            "HTTP/1.1 403 Forbidden\r\n\r\n{\"ok\":false}",
            "SSH-2.0-OpenSSH_9.0\r\n",
            "hello there",
            "",
        ]
        for text in cases {
            XCTAssertEqual(HealthProbe.classify(response: response(text)), .otherProgram, "for \(text.debugDescription)")
        }
        XCTAssertEqual(HealthProbe.classify(response: Data([0xff, 0xfe, 0x00, 0x0d, 0x0a, 0x0d, 0x0a])), .otherProgram)
    }

    func testClosedPortIsFree() {
        XCTAssertEqual(HealthProbe.probe(port: testPagePort), .free)
        XCTAssertFalse(HealthProbe.isListening(port: testPagePort))
    }

    func testListenerThatAnswersLikeTheRemote() throws {
        let listener = try XCTUnwrap(TestListener(port: testPagePort, behavior: .remote))
        defer { listener.stop() }
        XCTAssertEqual(HealthProbe.probe(port: testPagePort), .prompterRemote)
        XCTAssertTrue(HealthProbe.isListening(port: testPagePort))
    }

    func testListenerThatAnswersAsSomethingElse() throws {
        let listener = try XCTUnwrap(TestListener(port: testPagePort, behavior: .otherHTTP))
        defer { listener.stop() }
        XCTAssertEqual(HealthProbe.probe(port: testPagePort), .otherProgram)
    }

    func testListenerThatSendsGarbage() throws {
        let listener = try XCTUnwrap(TestListener(port: testPagePort, behavior: .garbage))
        defer { listener.stop() }
        XCTAssertEqual(HealthProbe.probe(port: testPagePort), .otherProgram)
    }

    func testSilentListenerTimesOutAsAnotherProgram() throws {
        let listener = try XCTUnwrap(TestListener(port: testPagePort, behavior: .silent))
        defer { listener.stop() }
        let started = Date()
        XCTAssertEqual(HealthProbe.probe(port: testPagePort, timeout: 0.5), .otherProgram)
        let took = Date().timeIntervalSince(started)
        XCTAssertGreaterThanOrEqual(took, 0.4)
        XCTAssertLessThan(took, 1.5, "the timeout bounds the whole probe")
    }

    func testLeavesNothingListening() {
        XCTAssertTrue(eventually(within: 2) { portsAreFree() })
    }
}
