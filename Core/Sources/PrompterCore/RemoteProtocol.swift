import Foundation

// The iPad side of the Mac remote's wire format (remote/PROTOCOL.md). One JSON object per
// line over TCP. Foundation-only so the tests run with Command Line Tools; the app does the
// HMAC itself with CryptoKit over the bytes `RemoteAuth.message` builds.

public enum RemoteProtocol {
    public static let version = 1
    public static let serviceType = "_prompter._tcp"
    /// A script is a few hundred KB at most; anything near this is not a Prompter remote.
    public static let maxLineBytes = 8 * 1024 * 1024
}

/// Bytes both sides sign. The role stops a proof from one direction being replayed in the
/// other, the nonce makes it fresh, and the identity ties it to one device or one Mac.
public enum RemoteAuth {
    public enum Role: String { case client, server }

    public static func message(role: Role, nonce: String, identity: String) -> Data {
        Data("prompter-remote/1|\(role.rawValue)|\(nonce)|\(identity)".utf8)
    }
}

/// Splits a byte stream into lines. Holds a partial line until its newline arrives.
public struct LineFramer {
    public enum Failure: Error, Equatable { case lineTooLong }

    private var buffer = Data()
    private let maxLineBytes: Int

    public init(maxLineBytes: Int = RemoteProtocol.maxLineBytes) {
        self.maxLineBytes = maxLineBytes
    }

    /// Complete lines in `data` (newline and a trailing carriage return removed; blank lines skipped).
    public mutating func append(_ data: Data) throws -> [Data] {
        buffer.append(data)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            var line = buffer[buffer.startIndex..<newline]
            if line.last == 0x0D { line = line.dropLast() }
            if !line.isEmpty { lines.append(Data(line)) }
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        if buffer.count > maxLineBytes {
            buffer.removeAll()
            throw Failure.lineTooLong
        }
        return lines
    }
}

/// Settings the Mac may change. Absent fields stay as they are.
public struct RemoteSettings: Equatable {
    public var speed: Int?
    public var mode: String?
    public var fontSize: Double?
    public var align: String?
    public var flipHorizontal: Bool?
    public var flipVertical: Bool?
    /// Glass mode's text box: a new one, or `reset` for the standard layout (`"box": null`).
    public var box: TextBoxChange?

    public init(speed: Int? = nil, mode: String? = nil, fontSize: Double? = nil, align: String? = nil, flipHorizontal: Bool? = nil, flipVertical: Bool? = nil, box: TextBoxChange? = nil) {
        self.speed = speed
        self.mode = mode
        self.fontSize = fontSize
        self.align = align
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
        self.box = box
    }

    public var isEmpty: Bool { self == RemoteSettings() }
}

/// Messages from the Mac.
public enum RemoteCommand: Equatable {
    case challenge(server: String, name: String, nonce: String)
    case welcome(proof: String)
    case pending
    case paired(token: String)
    /// `at`: when the script last changed, in milliseconds since 1970 (newest copy wins on reconnect).
    case load(text: String, at: Double)
    case play
    case pause
    case top
    case lines(by: Int)
    /// A UTF-16 offset into the script.
    case seek(at: Int)
    case set(RemoteSettings)
    case ping

    /// Nil for anything malformed or unknown, which the iPad ignores.
    public static func decode(_ line: Data) -> RemoteCommand? {
        guard let object = try? JSONSerialization.jsonObject(with: line),
              let json = object as? [String: Any],
              let type = json["t"] as? String else { return nil }
        switch type {
        case "challenge":
            guard let server = nonEmptyString(json["server"]), let nonce = nonEmptyString(json["nonce"]) else { return nil }
            return .challenge(server: server, name: json["name"] as? String ?? "Mac", nonce: nonce)
        case "welcome":
            guard let proof = nonEmptyString(json["proof"]) else { return nil }
            return .welcome(proof: proof)
        case "pending":
            return .pending
        case "paired":
            guard let token = nonEmptyString(json["token"]) else { return nil }
            return .paired(token: token)
        case "load":
            guard let text = json["text"] as? String else { return nil }
            return .load(text: text, at: number(json["at"]) ?? 0)
        case "play": return .play
        case "pause": return .pause
        case "top": return .top
        case "ping": return .ping
        case "lines":
            guard let by = integer(json["by"]), by != 0 else { return nil }
            return .lines(by: max(-50, min(50, by)))
        case "seek":
            guard let at = integer(json["at"]), at >= 0 else { return nil }
            return .seek(at: at)
        case "set":
            let settings = RemoteSettings(
                speed: integer(json["speed"]),
                mode: json["mode"] as? String,
                fontSize: number(json["fontSize"]),
                align: json["align"] as? String,
                flipHorizontal: boolean(json["flipH"]),
                flipVertical: boolean(json["flipV"]),
                box: boxChange(json["box"])
            )
            return settings.isEmpty ? nil : .set(settings)
        default:
            return nil
        }
    }

    /// Absent: no change. Null: back to the standard layout. A malformed box is ignored.
    private static func boxChange(_ value: Any?) -> TextBoxChange? {
        if value is NSNull { return .reset }
        return TextBox(json: value).map(TextBoxChange.set)
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let s = value as? String, !s.isEmpty else { return nil }
        return s
    }

    /// JSON numbers only (JSONSerialization also hands booleans over as NSNumber).
    static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, !isBoolean(n) else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let d = number(value), d == d.rounded(), abs(d) < 1e15 else { return nil }
        return Int(d)
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let n = value as? NSNumber, isBoolean(n) else { return nil }
        return n.boolValue
    }

    private static func isBoolean(_ n: NSNumber) -> Bool {
        CFGetTypeID(n) == CFBooleanGetTypeID()
    }
}

/// What the iPad tells the Mac about itself.
public struct RemoteStatus: Equatable {
    public var running: Bool
    public var listening: Bool
    public var mode: String
    public var speed: Int
    public var fontSize: Double
    public var align: String
    public var flipHorizontal: Bool
    public var flipVertical: Bool
    public var glass: Bool
    public var words: Int
    /// The screen in points, turned as the iPad is now, and one line of script at the current size.
    public var screenWidth: Double = 0
    public var screenHeight: Double = 0
    public var lineHeight: Double = 0
    /// Glass mode's text box as laid out (nil on iPhone, which has no glass mode).
    public var box: TextBox?
    /// False while the box is the standard layout.
    public var boxCustom = false

    public init(running: Bool, listening: Bool, mode: String, speed: Int, fontSize: Double, align: String, flipHorizontal: Bool, flipVertical: Bool, glass: Bool, words: Int) {
        self.running = running
        self.listening = listening
        self.mode = mode
        self.speed = speed
        self.fontSize = fontSize
        self.align = align
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
        self.glass = glass
        self.words = words
    }
}

/// Messages from the iPad.
public enum RemoteReport: Equatable {
    case hello(device: String, name: String, nonce: String, proof: String?)
    case status(RemoteStatus)
    case script(text: String, at: Double)
    /// The line on the reading line (UTF-16, end exclusive) and how much text is faded as spoken.
    case position(line: Range<Int>, spoken: Int)
    case pong

    /// One line of JSON with its newline, ready to send. Nil only if a value cannot be JSON.
    public func encoded() -> Data? {
        var json: [String: Any]
        switch self {
        case let .hello(device, name, nonce, proof):
            json = ["t": "hello", "v": RemoteProtocol.version, "device": device, "name": name, "nonce": nonce]
            if let proof { json["proof"] = proof }
        case let .status(s):
            json = [
                "t": "status", "running": s.running, "listening": s.listening, "mode": s.mode,
                "speed": s.speed, "fontSize": s.fontSize, "align": s.align,
                "flipH": s.flipHorizontal, "flipV": s.flipVertical, "glass": s.glass, "words": s.words,
                "screen": ["w": s.screenWidth, "h": s.screenHeight], "lineHeight": s.lineHeight,
            ]
            if let box = s.box {
                json["box"] = box.json
                json["boxCustom"] = s.boxCustom
            }
        case let .script(text, at):
            json = ["t": "script", "text": text, "at": at]
        case let .position(line, spoken):
            json = ["t": "pos", "line": [line.lowerBound, line.upperBound], "spoken": spoken]
        case .pong:
            json = ["t": "pong"]
        }
        guard JSONSerialization.isValidJSONObject(json), var data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        data.append(0x0A)
        return data
    }
}
