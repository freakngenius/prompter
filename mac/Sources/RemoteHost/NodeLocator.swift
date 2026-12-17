import Foundation

/// What Scripts/build-mac.sh recorded about node, in the app's Resources/config.json.
public struct BuildHints: Equatable, Sendable, Decodable {
    public var node: String?
    public var path: String?

    public init(node: String? = nil, path: String? = nil) {
        self.node = node
        self.path = path
    }

    /// A missing or unreadable file just means there are no hints.
    public static func load(from url: URL?) -> BuildHints? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BuildHints.self, from: data)
    }
}

/// Finds a node binary. An app opened from the Dock gets a bare PATH, so this also looks where node
/// was at build time and in the usual install folders. File access is injected so the order can be tested.
public struct NodeLocator {
    public var environment: [String: String]
    public var hints: BuildHints?
    public var home: String
    public var isExecutableFile: (String) -> Bool
    public var listDirectory: (String) -> [String]

    public init(
        environment: [String: String],
        hints: BuildHints?,
        home: String = NSHomeDirectory(),
        isExecutableFile: @escaping (String) -> Bool = NodeLocator.isExecutableRegularFile,
        listDirectory: @escaping (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
    ) {
        self.environment = environment
        self.hints = hints
        self.home = home
        self.isExecutableFile = isExecutableFile
        self.listDirectory = listDirectory
    }

    public func candidates() -> [String] {
        if let override = environment["PROMPTER_REMOTE_NODE"], !override.isEmpty {
            return [expand(override)]
        }
        var list: [String] = []
        if let node = hints?.node, !node.isEmpty { list.append(expand(node)) }
        for path in [hints?.path, environment["PATH"]] {
            for dir in (path ?? "").split(separator: ":") where !dir.isEmpty {
                list.append((expand(String(dir)) as NSString).appendingPathComponent("node"))
            }
        }
        list += ["/opt/homebrew/bin/node", "/usr/local/bin/node", "\(home)/.volta/bin/node", "\(home)/.local/bin/node", "/opt/local/bin/node"]
        let nvm = "\(home)/.nvm/versions/node"
        for version in listDirectory(nvm).sorted(by: NodeLocator.newerVersionFirst) {
            list.append("\(nvm)/\(version)/bin/node")
        }
        var seen = Set<String>()
        return list.filter { $0.hasPrefix("/") && seen.insert($0).inserted }
    }

    public func find() -> String? {
        candidates().first(where: isExecutableFile)
    }

    private func expand(_ path: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst(1) }
        return path
    }

    /// "v22.3.0" before "v20.11.1" before "v9.0.0"; names that are not versions go last.
    public static func newerVersionFirst(_ a: String, _ b: String) -> Bool {
        func parts(_ name: String) -> [Int]? {
            let digits = name.hasPrefix("v") ? String(name.dropFirst()) : name
            let numbers = digits.split(separator: ".").map { Int($0) }
            return numbers.isEmpty || numbers.contains(nil) ? nil : numbers.compactMap { $0 }
        }
        switch (parts(a), parts(b)) {
        case let (x?, y?):
            for i in 0..<max(x.count, y.count) {
                let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
                if l != r { return l > r }
            }
            return a < b
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return a < b
        }
    }

    /// Follows symlinks for the check (Homebrew's node is one), so a dangling link does not count.
    public static func isExecutableRegularFile(_ path: String) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return false }
        return access(path, X_OK) == 0
    }
}
