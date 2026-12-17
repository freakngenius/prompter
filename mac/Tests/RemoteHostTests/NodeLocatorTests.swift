import RemoteHost
import XCTest

final class NodeLocatorTests: XCTestCase {
    private func locator(
        env: [String: String] = [:],
        hints: BuildHints? = nil,
        nvm: [String] = [],
        executable: Set<String> = []
    ) -> NodeLocator {
        NodeLocator(
            environment: env,
            hints: hints,
            home: "/Users/me",
            isExecutableFile: { executable.contains($0) },
            listDirectory: { $0 == "/Users/me/.nvm/versions/node" ? nvm : [] }
        )
    }

    func testOverrideIsTheOnlyCandidate() {
        let found = locator(
            env: ["PROMPTER_REMOTE_NODE": "/custom/node", "PATH": "/usr/bin"],
            hints: BuildHints(node: "/h/node", path: "/a"),
            executable: ["/opt/homebrew/bin/node"]
        )
        XCTAssertEqual(found.candidates(), ["/custom/node"])
        XCTAssertNil(found.find(), "an override that is not there must not fall back")
    }

    func testOrder() {
        let found = locator(
            env: ["PATH": "/b:/c:relative/dir"],
            hints: BuildHints(node: "/h/bin/node", path: "/a:/b"),
            nvm: ["v9.1.0", "v20.11.1", "notes", "v22.3.0"]
        )
        XCTAssertEqual(found.candidates(), [
            "/h/bin/node",
            "/a/node", "/b/node",
            "/c/node",
            "/opt/homebrew/bin/node", "/usr/local/bin/node", "/Users/me/.volta/bin/node", "/Users/me/.local/bin/node", "/opt/local/bin/node",
            "/Users/me/.nvm/versions/node/v22.3.0/bin/node",
            "/Users/me/.nvm/versions/node/v20.11.1/bin/node",
            "/Users/me/.nvm/versions/node/v9.1.0/bin/node",
            "/Users/me/.nvm/versions/node/notes/bin/node",
        ])
    }

    func testDeduplicatesKeepingTheFirstPlace() {
        let found = locator(
            env: ["PATH": "/opt/homebrew/bin:/usr/bin:/opt/homebrew/bin"],
            hints: BuildHints(node: "/opt/homebrew/bin/node", path: "/opt/homebrew/bin")
        )
        let list = found.candidates()
        XCTAssertEqual(list.filter { $0 == "/opt/homebrew/bin/node" }.count, 1)
        XCTAssertEqual(list.first, "/opt/homebrew/bin/node")
        XCTAssertEqual(list[1], "/usr/bin/node")
        XCTAssertEqual(Set(list).count, list.count)
    }

    func testNvmVersionsCompareNumerically() {
        XCTAssertTrue(NodeLocator.newerVersionFirst("v10.0.0", "v9.9.9"))
        XCTAssertTrue(NodeLocator.newerVersionFirst("v20.11.1", "v20.9.0"))
        XCTAssertFalse(NodeLocator.newerVersionFirst("v18.0.0", "v18.0.1"))
        XCTAssertTrue(NodeLocator.newerVersionFirst("v1.0.0", "system"))
    }

    func testTildeInHintsExpandsToHome() {
        let found = locator(hints: BuildHints(node: "~/.volta/bin/node", path: "~/bin"))
        XCTAssertEqual(Array(found.candidates().prefix(2)), ["/Users/me/.volta/bin/node", "/Users/me/bin/node"])
    }

    func testFindReturnsTheFirstExecutableCandidate() {
        let found = locator(env: ["PATH": "/a"], executable: ["/usr/local/bin/node", "/opt/homebrew/bin/node"])
        XCTAssertEqual(found.find(), "/opt/homebrew/bin/node")
    }

    func testNothingFound() {
        XCTAssertNil(locator(env: ["PATH": "/a:/b"], nvm: ["v20.0.0"]).find())
    }

    func testExecutableCheckFollowsSymlinks() throws {
        let dir = temporaryDirectory("locator")
        defer { try? FileManager.default.removeItem(at: dir) }
        let manager = FileManager.default
        let tool = dir.appendingPathComponent("tool").path
        let plain = dir.appendingPathComponent("plain").path
        manager.createFile(atPath: tool, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        manager.createFile(atPath: plain, contents: Data(), attributes: [.posixPermissions: 0o644])
        try manager.createSymbolicLink(atPath: dir.appendingPathComponent("link").path, withDestinationPath: tool)
        try manager.createSymbolicLink(atPath: dir.appendingPathComponent("dangling").path, withDestinationPath: dir.appendingPathComponent("gone").path)

        XCTAssertTrue(NodeLocator.isExecutableRegularFile(tool))
        XCTAssertTrue(NodeLocator.isExecutableRegularFile(dir.appendingPathComponent("link").path))
        XCTAssertFalse(NodeLocator.isExecutableRegularFile(plain))
        XCTAssertFalse(NodeLocator.isExecutableRegularFile(dir.path), "a folder is not a program")
        XCTAssertFalse(NodeLocator.isExecutableRegularFile(dir.appendingPathComponent("dangling").path))

        let viaLink = NodeLocator(environment: ["PROMPTER_REMOTE_NODE": dir.appendingPathComponent("link").path], hints: nil)
        XCTAssertEqual(viaLink.find(), dir.appendingPathComponent("link").path, "the path comes back as given, not resolved")
    }

    func testBuildHintsLoad() throws {
        let dir = temporaryDirectory("hints")
        defer { try? FileManager.default.removeItem(at: dir) }
        let good = dir.appendingPathComponent("config.json")
        try Data(#"{"node":"/opt/homebrew/bin/node","path":"/opt/homebrew/bin:/usr/bin"}"#.utf8).write(to: good)
        let bad = dir.appendingPathComponent("bad.json")
        try Data("not json".utf8).write(to: bad)

        XCTAssertEqual(BuildHints.load(from: good), BuildHints(node: "/opt/homebrew/bin/node", path: "/opt/homebrew/bin:/usr/bin"))
        XCTAssertNil(BuildHints.load(from: bad))
        XCTAssertNil(BuildHints.load(from: dir.appendingPathComponent("missing.json")))
        XCTAssertNil(BuildHints.load(from: nil))
    }
}
