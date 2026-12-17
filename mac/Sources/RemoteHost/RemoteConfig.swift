import Foundation

/// The two ports the remote uses, read from the same environment variables as remote/server.mjs.
public struct RemoteConfig: Equatable, Sendable {
    public static let defaultPagePort = 4848
    public static let defaultLinkPort = 4849

    public let pagePort: Int
    public let linkPort: Int

    public init(pagePort: Int = RemoteConfig.defaultPagePort, linkPort: Int = RemoteConfig.defaultLinkPort) {
        self.pagePort = pagePort
        self.linkPort = linkPort
    }

    public init(environment: [String: String]) {
        pagePort = RemoteConfig.port(environment["PROMPTER_REMOTE_PORT"], default: RemoteConfig.defaultPagePort)
        linkPort = RemoteConfig.port(environment["PROMPTER_REMOTE_LAN_PORT"], default: RemoteConfig.defaultLinkPort)
    }

    public var pageURL: URL { URL(string: "http://127.0.0.1:\(pagePort)/")! }

    /// Mirrors the server's `Number(x) || default`, so the app and the server agree on the port even for odd
    /// values, and also falls back when the number is not a usable port.
    public static func port(_ raw: String?, default fallback: Int) -> Int {
        guard let raw else { return fallback }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return fallback }
        var value: Double?
        let lower = text.lowercased()
        for (prefix, radix) in [("0x", 16), ("0o", 8), ("0b", 2)] where lower.hasPrefix(prefix) {
            value = Int(lower.dropFirst(2), radix: radix).map(Double.init)
        }
        if value == nil && !lower.hasPrefix("0x") && !lower.hasPrefix("0o") && !lower.hasPrefix("0b") {
            // Swift's Double accepts "nan" and "inf" spellings JavaScript does not; neither is a port anyway.
            value = Double(text)
        }
        guard let number = value, number.isFinite, number.rounded() == number, number >= 1, number <= 65535 else {
            return fallback
        }
        return Int(number)
    }
}
