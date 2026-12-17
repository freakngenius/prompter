import CryptoKit
import XCTest
@testable import PrompterCore

final class RemoteProtocolTests: XCTestCase {
    // Same vector as remote/test/protocol.test.mjs: both sides must sign identical bytes.
    let token = Data((0..<32).map { UInt8($0) })

    func testClientProofMatchesTheMacVector() {
        let message = RemoteAuth.message(role: .client, nonce: "AAAAAAAAAAAAAAAAAAAAAA==", identity: "device-1")
        XCTAssertEqual(String(decoding: message, as: UTF8.self), "prompter-remote/1|client|AAAAAAAAAAAAAAAAAAAAAA==|device-1")
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: token))
        XCTAssertEqual(Data(mac).base64EncodedString(), "OaoiJ4T9tPCbvTqahhDcAZmQ3V5LM/eOq/XjejsV61A=")
    }

    func testServerProofMatchesTheMacVector() {
        let message = RemoteAuth.message(role: .server, nonce: "AQEBAQEBAQEBAQEBAQEBAQ==", identity: "server-1")
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: token))
        XCTAssertEqual(Data(mac).base64EncodedString(), "yQcxgdf0kUxRfmI2j4T/yJsPT90PHnlVPcGPgM9Kak8=")
    }

    func testFramerJoinsChunksAndSplitsLines() throws {
        var framer = LineFramer()
        XCTAssertEqual(try framer.append(Data("{\"t\":\"pl".utf8)), [])
        let lines = try framer.append(Data("ay\"}\n{\"t\":\"pause\"}\r\n\n{\"t\":".utf8))
        XCTAssertEqual(lines.map { String(decoding: $0, as: UTF8.self) }, ["{\"t\":\"play\"}", "{\"t\":\"pause\"}"])
        XCTAssertEqual(try framer.append(Data("\"top\"}\n".utf8)).map { String(decoding: $0, as: UTF8.self) }, ["{\"t\":\"top\"}"])
    }

    func testFramerRejectsAnEndlessLine() {
        var framer = LineFramer(maxLineBytes: 16)
        XCTAssertEqual(try framer.append(Data("0123456789".utf8)), [])
        var failed = false
        do { _ = try framer.append(Data("0123456789".utf8)) } catch { failed = error as? LineFramer.Failure == .lineTooLong }
        XCTAssertTrue(failed)
    }

    func testDecodesCommands() {
        func decode(_ s: String) -> RemoteCommand? { RemoteCommand.decode(Data(s.utf8)) }
        XCTAssertEqual(decode(#"{"t":"challenge","v":1,"server":"s1","name":"Studio Mac","nonce":"n1"}"#), .challenge(server: "s1", name: "Studio Mac", nonce: "n1"))
        XCTAssertEqual(decode(#"{"t":"load","text":"Hello there","at":1765500000000}"#), .load(text: "Hello there", at: 1_765_500_000_000))
        XCTAssertEqual(decode(#"{"t":"play"}"#), .play)
        XCTAssertEqual(decode(#"{"t":"lines","by":-1}"#), .lines(by: -1))
        XCTAssertEqual(decode(#"{"t":"seek","at":42}"#), .seek(at: 42))
        XCTAssertEqual(decode(#"{"t":"set","speed":60,"flipH":false}"#), .set(RemoteSettings(speed: 60, flipHorizontal: false)))
        XCTAssertEqual(decode(#"{"t":"set","fontSize":72.5,"mode":"fixed","align":"left","flipV":true}"#),
                       .set(RemoteSettings(mode: "fixed", fontSize: 72.5, align: "left", flipVertical: true)))
        let box = TextBox(left: 0.1, top: 0.2, right: 0.7, bottom: 0.9, line: 0.25)
        XCTAssertEqual(decode(#"{"t":"set","box":{"left":0.1,"top":0.2,"right":0.7,"bottom":0.9,"line":0.25}}"#),
                       .set(RemoteSettings(box: .set(box))))
        XCTAssertEqual(decode(#"{"t":"set","box":null}"#), .set(RemoteSettings(box: .reset)), "null puts back the standard layout")
        XCTAssertEqual(decode(#"{"t":"set","speed":50,"box":{"left":2}}"#), .set(RemoteSettings(speed: 50)), "a malformed box changes nothing")
    }

    func testIgnoresMalformedCommands() {
        func decode(_ s: String) -> RemoteCommand? { RemoteCommand.decode(Data(s.utf8)) }
        XCTAssertNil(decode("not json"))
        XCTAssertNil(decode(#"["play"]"#))
        XCTAssertNil(decode(#"{"t":"launch-missiles"}"#))
        XCTAssertNil(decode(#"{"t":"seek","at":-3}"#))
        XCTAssertNil(decode(#"{"t":"seek","at":"12"}"#))
        XCTAssertNil(decode(#"{"t":"lines","by":0.5}"#))
        XCTAssertNil(decode(#"{"t":"set","speed":true}"#), "a boolean is not a speed")
        XCTAssertNil(decode(#"{"t":"set","flipH":1}"#), "a number is not a flip")
        XCTAssertNil(decode(#"{"t":"set"}"#))
        XCTAssertNil(decode(#"{"t":"set","box":{"left":0.5,"top":0,"right":0.4,"bottom":1,"line":0}}"#), "right edge before the left")
        XCTAssertNil(decode(#"{"t":"set","box":"full"}"#))
        XCTAssertNil(decode(#"{"t":"challenge","server":"","nonce":"n"}"#))
    }

    func testEncodesReportsAsOneJSONLine() throws {
        let status = RemoteStatus(running: true, listening: false, mode: "fixed", speed: 45, fontSize: 60, align: "center",
                                  flipHorizontal: true, flipVertical: false, glass: true, words: 120)
        let line = try XCTUnwrap(RemoteReport.status(status).encoded())
        XCTAssertEqual(line.last, 0x0A)
        XCTAssertEqual(line.filter { $0 == 0x0A }.count, 1)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: line.dropLast()) as? [String: Any])
        XCTAssertEqual(json["t"] as? String, "status")
        XCTAssertEqual(json["running"] as? Bool, true)
        XCTAssertEqual(json["flipH"] as? Bool, true)
        XCTAssertEqual(json["speed"] as? Int, 45)
        XCTAssertNil(json["box"], "no box from a device without glass mode")

        var glass = status
        glass.screenWidth = 1366
        glass.screenHeight = 1024
        glass.lineHeight = 82
        glass.box = TextBox(left: 0.25, top: 0, right: 0.75, bottom: 0.5, line: 0.4)
        glass.boxCustom = true
        let glassLine = try XCTUnwrap(RemoteReport.status(glass).encoded())
        let glassJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: glassLine.dropLast()) as? [String: Any])
        XCTAssertEqual(glassJSON["screen"] as? [String: Double], ["w": 1366, "h": 1024])
        XCTAssertEqual(glassJSON["lineHeight"] as? Double, 82)
        XCTAssertEqual(TextBox(json: glassJSON["box"]), glass.box)
        XCTAssertEqual(glassJSON["boxCustom"] as? Bool, true)

        let pos = try XCTUnwrap(RemoteReport.position(line: 10..<42, spoken: 7).encoded())
        let posJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: pos.dropLast()) as? [String: Any])
        XCTAssertEqual(posJSON["line"] as? [Int], [10, 42])
        XCTAssertEqual(posJSON["spoken"] as? Int, 7)

        let script = try XCTUnwrap(RemoteReport.script(text: "Line one\nLine \"two\"", at: 5).encoded())
        XCTAssertEqual(script.filter { $0 == 0x0A }.count, 1, "newlines inside the script are escaped")

        let hello = try XCTUnwrap(RemoteReport.hello(device: "d", name: "iPad", nonce: "n", proof: nil).encoded())
        let helloJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: hello.dropLast()) as? [String: Any])
        XCTAssertNil(helloJSON["proof"])
    }

    func testTokenIndexForOffsets() {
        let text = "Don't stop, 1,000 times."
        let tokens = Tokenizer.tokenize(text)
        func word(_ offset: Int) -> String {
            tokens[ScriptPosition.tokenIndex(atUTF16Offset: offset, in: tokens, text: text)].original
        }
        // "Don't" expands to two tokens that share one range; an offset inside lands on the first.
        XCTAssertEqual(ScriptPosition.tokenIndex(atUTF16Offset: 0, in: tokens, text: text), 0)
        XCTAssertEqual(ScriptPosition.tokenIndex(atUTF16Offset: 3, in: tokens, text: text), 0)
        // Between words on one line, the word before wins, and an expanded word is named by its first token.
        XCTAssertEqual(ScriptPosition.tokenIndex(atUTF16Offset: 5, in: tokens, text: text), 0)
        XCTAssertEqual(word(10), "stop")
        XCTAssertEqual(word(12), "1,000")
        XCTAssertEqual(word(999), "times")
        XCTAssertEqual(ScriptPosition.tokenIndex(atUTF16Offset: -3, in: tokens, text: text), 0)
        XCTAssertEqual(ScriptPosition.tokenIndex(atUTF16Offset: 4, in: [], text: ""), 0)
    }

    /// A click on a Mac line past its last word sends the offset of the period or the newline.
    /// The iPad used to take the next word, one line too far.
    func testClickPastALinesLastWordStaysOnThatLine() {
        let text = "Line 33.\nLine 34.\n\n  Line 36 👋.\nEnd"
        let tokens = Tokenizer.tokenize(text)
        func word(_ offset: Int) -> (String, Int) {
            let token = tokens[ScriptPosition.tokenIndex(atUTF16Offset: offset, in: tokens, text: text)]
            return (token.original, token.utf16Range.lowerBound)
        }
        XCTAssertEqual(word(7).0, "33") // the period
        XCTAssertEqual(word(7).1, 5)
        XCTAssertEqual(word(8).1, 5) // the newline
        XCTAssertEqual(word(9).1, 9) // the start of the next line
        XCTAssertEqual(word(17).1, 14) // the newline after "Line 34."
        XCTAssertEqual(word(18).1, 21) // the empty line: the next line's first word
        XCTAssertEqual(word(19).1, 21) // the indent before it
        XCTAssertEqual(word(29).1, 26) // the emoji (two UTF-16 units) after "36"
        XCTAssertEqual(word(32).1, 26) // the newline after it
        XCTAssertEqual(word(33).0, "End")
    }
}
