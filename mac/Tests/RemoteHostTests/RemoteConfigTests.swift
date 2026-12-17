import RemoteHost
import XCTest

final class RemoteConfigTests: XCTestCase {
    func testDefaultsWhenUnset() {
        let config = RemoteConfig(environment: [:])
        XCTAssertEqual(config.pagePort, 4848)
        XCTAssertEqual(config.linkPort, 4849)
        XCTAssertEqual(config.pageURL.absoluteString, "http://127.0.0.1:4848/")
    }

    func testReadsBothPorts() {
        let config = RemoteConfig(environment: ["PROMPTER_REMOTE_PORT": "4868", "PROMPTER_REMOTE_LAN_PORT": "4869"])
        XCTAssertEqual(config.pagePort, 4868)
        XCTAssertEqual(config.linkPort, 4869)
        XCTAssertEqual(config.pageURL.absoluteString, "http://127.0.0.1:4868/")
    }

    func testUnusableValuesFallBackToTheDefault() {
        for raw in ["", "   ", "abc", "0", "-5", "70000", "65536", "4848.5", "NaN", "Infinity", "inf", "12abc"] {
            XCTAssertEqual(RemoteConfig.port(raw, default: 4848), 4848, "for \(raw.debugDescription)")
        }
        XCTAssertEqual(RemoteConfig.port(nil, default: 4849), 4849)
    }

    func testParsesLikeJavaScriptNumber() {
        XCTAssertEqual(RemoteConfig.port(" 5000 ", default: 1), 5000)
        XCTAssertEqual(RemoteConfig.port("5000\n", default: 1), 5000)
        XCTAssertEqual(RemoteConfig.port("0x1388", default: 1), 5000)
        XCTAssertEqual(RemoteConfig.port("5e3", default: 1), 5000)
        XCTAssertEqual(RemoteConfig.port("+5000", default: 1), 5000)
        XCTAssertEqual(RemoteConfig.port("1", default: 2), 1)
        XCTAssertEqual(RemoteConfig.port("65535", default: 2), 65535)
    }
}
