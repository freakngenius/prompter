import RemoteHost
import XCTest

final class LaunchFailureTests: XCTestCase {
    private let all: [LaunchFailure] = [
        .nodeMissing,
        .serverFilesMissing,
        .pagePortTaken(port: 4848),
        .linkPortTaken(port: 4849),
        .startTimedOut,
        .couldNotStart("The file is not executable"),
        .remoteStopped(exitCode: 1),
        .joinedRemoteStopped,
    ]

    func testReasonsAreStableAndUnique() {
        XCTAssertEqual(all.map(\.reason), [
            "nodeMissing", "serverFilesMissing", "pagePortTaken", "linkPortTaken",
            "startTimedOut", "couldNotStart", "remoteStopped", "joinedRemoteStopped",
        ])
        XCTAssertEqual(Set(all.map(\.reason)).count, all.count)
    }

    func testEveryCaseHasPlainCopy() {
        for failure in all {
            XCTAssertFalse(failure.title.isEmpty, failure.reason)
            XCTAssertFalse(failure.detail.isEmpty, failure.reason)
            XCTAssertTrue(failure.title.first?.isUppercase ?? false, "\(failure.reason) title starts with a capital")
            XCTAssertFalse(failure.title.hasSuffix("."), "\(failure.reason) title is a heading, not a sentence")
            XCTAssertTrue(failure.detail.hasSuffix("."), "\(failure.reason) detail ends as a sentence")
            for jargon in ["EADDRINUSE", "ECONN", "stdin", "SIGTERM", "SIGKILL", "errno", "localhost"] {
                XCTAssertFalse(failure.title.contains(jargon) || failure.detail.contains(jargon), "\(failure.reason) says \(jargon)")
            }
        }
    }

    func testPortNumbersAppear() {
        XCTAssertTrue(LaunchFailure.pagePortTaken(port: 4868).title.contains("4868"))
        XCTAssertTrue(LaunchFailure.pagePortTaken(port: 4868).detail.contains("4868"))
        XCTAssertTrue(LaunchFailure.linkPortTaken(port: 4869).title.contains("4869"))
        XCTAssertTrue(LaunchFailure.linkPortTaken(port: 4869).detail.contains("4869"))
        XCTAssertTrue(LaunchFailure.pagePortTaken(port: 4868).detail.contains("control page"))
        XCTAssertTrue(LaunchFailure.linkPortTaken(port: 4869).detail.contains("iPad"))
    }

    func testSpecificDetails() {
        XCTAssertTrue(LaunchFailure.serverFilesMissing.detail.contains("Scripts/build-mac.sh"))
        XCTAssertTrue(LaunchFailure.remoteStopped(exitCode: 3).detail.contains("3"))
        XCTAssertTrue(LaunchFailure.remoteStopped(exitCode: 3).detail.contains("exit code 3"))
        XCTAssertTrue(LaunchFailure.remoteStopped(exitCode: -9).detail.contains("stopped by signal 9"))
        XCTAssertFalse(LaunchFailure.remoteStopped(exitCode: -9).detail.contains("exit code"))
        XCTAssertTrue(LaunchFailure.couldNotStart("boom").detail.contains("boom"))
        XCTAssertTrue(LaunchFailure.joinedRemoteStopped.detail.contains("Terminal"))
    }
}
