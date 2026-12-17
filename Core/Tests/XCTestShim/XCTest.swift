// Minimal XCTest-compatible shim so the test suite runs with Command Line Tools only
// (XCTest.framework ships with Xcode, not the CLT). Test files use the standard XCTest
// API and run unchanged under real `swift test` once Xcode is installed.
@_exported import Foundation
@_exported import CoreGraphics

public enum TestRun {
    public struct Failure { public let test: String; public let message: String; public let file: String; public let line: UInt }
    public static var currentTest = ""
    public static var failures: [Failure] = []
    public static var failureCountForCurrentTest = 0

    public static func record(_ message: String, file: StaticString, line: UInt) {
        failures.append(Failure(test: currentTest, message: message, file: "\(file)", line: line))
        failureCountForCurrentTest += 1
        let f = "\(file)".split(separator: "/").last.map(String.init) ?? "\(file)"
        print("    \u{1F534} \(f):\(line): \(message)")
    }
}

open class XCTestCase {
    public required init() {}
    open func setUp() {}
    open func tearDown() {}
    /// Runs the block 1 time; timing is printed but not enforced.
    public func measure(_ block: () -> Void) {
        let s = DispatchTime.now()
        block()
        let ms = Double(DispatchTime.now().uptimeNanoseconds - s.uptimeNanoseconds) / 1e6
        print("    measured: \(String(format: "%.3f", ms)) ms")
    }
}

private func desc(_ v: Any) -> String { "\(v)" }

private func check(_ ok: Bool, _ msg: String, _ user: String, file: StaticString, line: UInt) {
    if !ok { TestRun.record(user.isEmpty ? msg : "\(msg) - \(user)", file: file, line: line) }
}

private func run<T>(_ expr: () throws -> T, _ user: String, file: StaticString, line: UInt) -> T? {
    do { return try expr() } catch { TestRun.record("threw \(error) \(user)", file: file, line: line); return nil }
}

public func XCTAssertEqual<T: Equatable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    guard let x = run(a, m(), file: file, line: line), let y = run(b, m(), file: file, line: line) else { return }
    check(x == y, "XCTAssertEqual failed: (\"\(desc(x))\") is not equal to (\"\(desc(y))\")", m(), file: file, line: line)
}
public func XCTAssertEqual<T: FloatingPoint>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, accuracy: T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    guard let x = run(a, m(), file: file, line: line), let y = run(b, m(), file: file, line: line) else { return }
    check(abs(x - y) <= accuracy, "XCTAssertEqual failed: (\"\(desc(x))\") is not equal to (\"\(desc(y))\") +/- \(accuracy)", m(), file: file, line: line)
}
public func XCTAssertNotEqual<T: Equatable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    guard let x = run(a, m(), file: file, line: line), let y = run(b, m(), file: file, line: line) else { return }
    check(x != y, "XCTAssertNotEqual failed: (\"\(desc(x))\") is equal to (\"\(desc(y))\")", m(), file: file, line: line)
}
public func XCTAssertTrue(_ a: @autoclosure () throws -> Bool, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    guard let x = run(a, m(), file: file, line: line) else { return }
    check(x, "XCTAssertTrue failed", m(), file: file, line: line)
}
public func XCTAssert(_ a: @autoclosure () throws -> Bool, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(try a(), m(), file: file, line: line)
}
public func XCTAssertFalse(_ a: @autoclosure () throws -> Bool, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    guard let x = run(a, m(), file: file, line: line) else { return }
    check(!x, "XCTAssertFalse failed", m(), file: file, line: line)
}
public func XCTAssertNil(_ a: @autoclosure () throws -> Any?, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    guard let x = run(a, m(), file: file, line: line) else { return }
    check(x == nil, "XCTAssertNil failed: \"\(desc(x as Any))\"", m(), file: file, line: line)
}
public func XCTAssertNotNil(_ a: @autoclosure () throws -> Any?, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    guard let x = run(a, m(), file: file, line: line) else { return }
    check(x != nil, "XCTAssertNotNil failed", m(), file: file, line: line)
}
public func XCTAssertGreaterThan<T: Comparable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    guard let x = run(a, m(), file: file, line: line), let y = run(b, m(), file: file, line: line) else { return }
    check(x > y, "XCTAssertGreaterThan failed: (\"\(desc(x))\") is not greater than (\"\(desc(y))\")", m(), file: file, line: line)
}
public func XCTAssertGreaterThanOrEqual<T: Comparable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    guard let x = run(a, m(), file: file, line: line), let y = run(b, m(), file: file, line: line) else { return }
    check(x >= y, "XCTAssertGreaterThanOrEqual failed: (\"\(desc(x))\") is less than (\"\(desc(y))\")", m(), file: file, line: line)
}
public func XCTAssertLessThan<T: Comparable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    guard let x = run(a, m(), file: file, line: line), let y = run(b, m(), file: file, line: line) else { return }
    check(x < y, "XCTAssertLessThan failed: (\"\(desc(x))\") is not less than (\"\(desc(y))\")", m(), file: file, line: line)
}
public func XCTAssertLessThanOrEqual<T: Comparable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    guard let x = run(a, m(), file: file, line: line), let y = run(b, m(), file: file, line: line) else { return }
    check(x <= y, "XCTAssertLessThanOrEqual failed: (\"\(desc(x))\") is greater than (\"\(desc(y))\")", m(), file: file, line: line)
}
public func XCTAssertNoThrow<T>(_ a: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    _ = run(a, m(), file: file, line: line)
}
public func XCTAssertThrowsError<T>(_ a: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line, _ handler: (Error) -> Void = { _ in }) {
    do { _ = try a(); TestRun.record("XCTAssertThrowsError failed: did not throw \(m())", file: file, line: line) } catch { handler(error) }
}
public struct XCTUnwrapFailure: Error, CustomStringConvertible {
    public let description: String
}
public func XCTUnwrap<T>(_ a: @autoclosure () throws -> T?, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) throws -> T {
    guard let value = try a() else {
        TestRun.record("XCTUnwrap failed: expected a \(T.self), got nil \(m())", file: file, line: line)
        throw XCTUnwrapFailure(description: "XCTUnwrap failed")
    }
    return value
}
public func XCTFail(_ m: String = "", file: StaticString = #filePath, line: UInt = #line) {
    TestRun.record("XCTFail: \(m)", file: file, line: line)
}

/// Executes a generated registry of tests and exits non-zero on any failure.
public func XCTMain(_ suites: [(String, [(String, () throws -> Void)])]) -> Never {
    var total = 0
    var failed = 0
    let start = Date()
    for (suite, tests) in suites {
        print("Test Suite '\(suite)' started")
        for (name, body) in tests {
            total += 1
            TestRun.currentTest = "\(suite).\(name)"
            TestRun.failureCountForCurrentTest = 0
            let s = Date()
            do { try body() } catch { TestRun.record("unexpected error: \(error)", file: #filePath, line: #line) }
            let ms = Date().timeIntervalSince(s) * 1000
            if TestRun.failureCountForCurrentTest > 0 {
                failed += 1
                print("  ✗ \(name) failed (\(String(format: "%.1f", ms)) ms)")
            } else {
                print("  ✓ \(name) passed (\(String(format: "%.1f", ms)) ms)")
            }
        }
    }
    let secs = Date().timeIntervalSince(start)
    print("")
    print("Executed \(total) tests, with \(TestRun.failures.count) failures (\(failed) tests failed) in \(String(format: "%.3f", secs)) seconds")
    exit(failed == 0 ? 0 : 1)
}
