import CryptoKit
import Foundation
import Network
import Observation
import os
import Security
import UIKit

/// What the link needs from the app: a picture of the prompter, and a way to steer it.
protocol RemoteHost: AnyObject {
    var remoteStatus: RemoteStatus { get }
    var remoteScript: (text: String, at: Double) { get }
    var remotePosition: (line: NSRange, spoken: Int)? { get }
    func perform(_ command: RemoteCommand)
}

/// The iPad side of the Mac remote (remote/PROTOCOL.md): finds the Mac over Bonjour, proves
/// who it is, reports what the glass shows and carries out the Mac's commands. Main thread,
/// like the rest of the app: the browser, the connection and the timer all run on main.
@Observable
final class RemoteLink {
    enum Phase: Equatable {
        case off
        case searching
        case connecting(String)
        case waitingForApproval(String)
        case connected(String)
        /// Local Network access is off for Prompter.
        case denied
        /// Paired, but the only remote around has another identity (another Mac, or this Mac's
        /// remote after its data was reset); it is left alone.
        case otherMac(String)
        /// The paired Mac answered without knowing this iPad's key (its pairing was reset).
        case notRecognised(String)
    }

    private(set) var phase: Phase = .off
    /// Paired with a Mac before, so the glass says when that Mac cannot be found.
    private(set) var hasPaired: Bool

    @ObservationIgnored weak var host: RemoteHost?

    private enum Stage { case idle, connecting, awaitingChallenge, awaitingVerdict, awaitingApproval, authenticated }

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var results: [NWBrowser.Result] = []
    @ObservationIgnored private var browserDenied = false
    @ObservationIgnored private var connection: NWConnection?
    @ObservationIgnored private var stage = Stage.idle
    @ObservationIgnored private var framer = LineFramer()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var nextAttempt: TimeInterval = 0
    @ObservationIgnored private var retryDelay: TimeInterval = 0.5
    @ObservationIgnored private var stageStarted: TimeInterval = 0
    @ObservationIgnored private var lastHeard: TimeInterval = 0
    @ObservationIgnored private var serverID = ""
    @ObservationIgnored private var serverName = ""
    @ObservationIgnored private var helloNonce = ""
    /// Whether the hello carried a proof, i.e. this iPad already holds a key for that Mac.
    @ObservationIgnored private var offeredProof = false
    @ObservationIgnored private var notRecognisedBy: String?
    /// That Mac is not asked again until Forget or a relaunch: each attempt would raise an Allow
    /// banner on its page that vanishes before it can be pressed.
    @ObservationIgnored private var notRecognisedID: String?
    @ObservationIgnored private var sentStatus: RemoteStatus?
    @ObservationIgnored private var sentScript: (text: String, at: Double)?
    @ObservationIgnored private var sentPosition: (line: Range<Int>, spoken: Int)?
    /// Tokens the Keychain refused to keep: the pairing then lasts until Prompter quits,
    /// instead of asking for Allow on every reconnect.
    @ObservationIgnored private var sessionTokens: [String: String] = [:]
    @ObservationIgnored private let log = Logger(subsystem: "com.example.prompter", category: "remote")

    private let deviceID: String
    private let defaults: UserDefaults

    private enum Key {
        static let deviceID = "remote.deviceID"
        static let pairedServers = "remote.pairedServers"
    }

    /// The Mac pings every 2 s; silence for this long means the link is gone.
    private static let silenceLimit: TimeInterval = 6
    private static let handshakeLimit: TimeInterval = 5
    /// After the Mac turns this iPad away (Ignore), ask again only this often.
    private static let turnedAwayDelay: TimeInterval = 10

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let id = defaults.string(forKey: Key.deviceID) {
            deviceID = id
        } else {
            deviceID = UUID().uuidString
            defaults.set(deviceID, forKey: Key.deviceID)
        }
        hasPaired = !(defaults.stringArray(forKey: Key.pairedServers) ?? []).isEmpty
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private var pairedServers: [String] { defaults.stringArray(forKey: Key.pairedServers) ?? [] }

    // MARK: - Lifecycle

    /// Idempotent: the app calls this whenever it becomes active.
    func start() {
        guard timer == nil else { return }
        phase = .searching
        nextAttempt = 0
        retryDelay = 0.5
        startBrowser()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        // .common keeps it firing while the script is being dragged.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// The app left the screen: the Mac sees the iPad go, and it comes back on start().
    func stop() {
        timer?.invalidate()
        timer = nil
        browser?.cancel()
        browser = nil
        results = []
        closeConnection()
        phase = .off
    }

    // MARK: - Finding the Mac

    private func startBrowser() {
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: RemoteProtocol.serviceType, domain: nil), using: parameters)
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard let self, let browser, browser === self.browser else { return }
            self.browserStateChanged(state)
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            guard let self, let browser, browser === self.browser else { return }
            self.results = Array(results)
            self.showIdlePhase()
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    private func browserStateChanged(_ state: NWBrowser.State) {
        switch state {
        case .ready:
            browserDenied = false
        case .waiting(let error):
            // kDNSServiceErr_PolicyDenied: the Local Network switch for Prompter is off.
            if case .dns(let code) = error, code == -65570 { browserDenied = true }
            log.notice("Bonjour browsing is waiting: \(error.debugDescription, privacy: .public)")
        case .failed(let error):
            log.error("Bonjour browsing failed: \(error.debugDescription, privacy: .public)")
            browser?.cancel()
            browser = nil
            results = []
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.timer != nil, self.browser == nil else { return }
                self.startBrowser()
            }
        default:
            break
        }
        showIdlePhase()
    }

    /// Trust on first use: an iPad that never paired takes the first Prompter remote it finds;
    /// once paired it only talks to that Mac, so another remote on the network gets nothing.
    private func pickResult() -> NWBrowser.Result? {
        let paired = Set(pairedServers)
        guard !paired.isEmpty else { return results.first }
        return results.first { result in
            guard let id = Self.advertisedID(of: result) else { return false }
            return paired.contains(id) && id != notRecognisedID
        }
    }

    private static func advertisedID(of result: NWBrowser.Result) -> String? {
        guard case .bonjour(let record) = result.metadata else { return nil }
        return record["id"]
    }

    /// The Mac's name as its remote advertises it ("Prompter remote on <name>").
    private static func displayName(of result: NWBrowser.Result) -> String {
        guard case .service(let name, _, _, _) = result.endpoint else { return "a Mac" }
        let prefix = "Prompter remote on "
        return name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
    }

    private func showIdlePhase() {
        guard timer != nil, stage == .idle else { return }
        if browserDenied {
            phase = .denied
        } else if let name = notRecognisedBy {
            phase = .notRecognised(name)
        } else if !pairedServers.isEmpty, pickResult() == nil, let other = results.first {
            phase = .otherMac(Self.displayName(of: other))
        } else {
            phase = .searching
        }
    }

    /// Forgets every Mac this iPad paired with; the next remote it finds asks for Allow again.
    func forgetPairedMacs() {
        for server in pairedServers { RemoteKeychain.delete(for: server) }
        defaults.removeObject(forKey: Key.pairedServers)
        sessionTokens = [:]
        hasPaired = false
        notRecognisedBy = nil
        notRecognisedID = nil
        guard timer != nil else { return }
        closeConnection()
        nextAttempt = 0
        retryDelay = 0.5
        showIdlePhase()
    }

    // MARK: - Connection

    private func tick() {
        let time = now
        switch stage {
        case .idle:
            if time >= nextAttempt, let result = pickResult() { connect(to: result.endpoint) }
        case .connecting, .awaitingChallenge, .awaitingVerdict:
            if time - stageStarted > Self.handshakeLimit { drop("the Mac did not finish the handshake") }
        case .awaitingApproval:
            if time - lastHeard > Self.silenceLimit { drop("the Mac went quiet") }
        case .authenticated:
            if time - lastHeard > Self.silenceLimit {
                drop("the Mac went quiet")
            } else {
                pushState()
            }
        }
    }

    private func connect(to endpoint: NWEndpoint) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.includePeerToPeer = false
        let connection = NWConnection(to: endpoint, using: parameters)
        self.connection = connection
        framer = LineFramer()
        stage = .connecting
        stageStarted = now
        lastHeard = now
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, connection === self.connection else { return }
            switch state {
            case .ready:
                self.stage = .awaitingChallenge
                self.stageStarted = self.now
            case .waiting(let error), .failed(let error):
                // Waiting would retry on its own schedule; ours is quicker and also re-resolves.
                self.drop("could not connect (\(error.debugDescription))")
            default:
                break
            }
        }
        connection.start(queue: .main)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection, connection === self.connection else { return }
            if let data, !data.isEmpty {
                self.lastHeard = self.now
                let lines: [Data]
                do {
                    lines = try self.framer.append(data)
                } catch {
                    self.drop("the Mac sent a line that was too long")
                    return
                }
                for line in lines {
                    if let command = RemoteCommand.decode(line) { self.handle(command) }
                    // A command can end the connection (a bad proof); stop reading it then.
                    guard connection === self.connection else { return }
                }
            }
            if isComplete || error != nil {
                // Closed before any answer to our hello: the Mac turned this iPad away.
                let turnedAway = self.stage == .awaitingVerdict
                self.drop(turnedAway ? "the Mac turned this iPad away" : "the Mac closed the connection",
                          after: turnedAway ? Self.turnedAwayDelay : nil)
                return
            }
            self.receive(on: connection)
        }
    }

    private func handle(_ command: RemoteCommand) {
        if case .ping = command {
            send(.pong)
            return
        }
        switch stage {
        case .awaitingChallenge:
            guard case let .challenge(server, name, nonce) = command else { return }
            serverID = server
            serverName = name
            helloNonce = RemoteCrypto.nonce()
            let proof = token(for: server).flatMap {
                RemoteCrypto.proof(token: $0, role: .client, nonce: nonce, identity: deviceID)
            }
            offeredProof = proof != nil
            stage = .awaitingVerdict
            stageStarted = now
            phase = .connecting(name)
            send(.hello(device: deviceID, name: UIDevice.current.name, nonce: helloNonce, proof: proof))
        case .awaitingVerdict, .awaitingApproval:
            switch command {
            case let .welcome(proof):
                // A Mac that cannot show it holds this iPad's token is not the Mac it paired with.
                guard stage == .awaitingVerdict, let token = token(for: serverID),
                      RemoteCrypto.verify(proof, token: token, role: .server, nonce: helloNonce, identity: serverID) else {
                    drop("\(serverName) could not prove it is the paired Mac", after: Self.turnedAwayDelay)
                    return
                }
                authenticated()
            case .pending:
                // Holding a key that the Mac does not accept: pairing again would replace that key,
                // and a stranger copying the Mac's id could do the same, so only Forget does it.
                guard !offeredProof else {
                    notRecognisedBy = serverName
                    notRecognisedID = serverID
                    drop("\(serverName) does not know this iPad's key", after: Self.turnedAwayDelay)
                    return
                }
                log.notice("Waiting for Allow on \(self.serverName, privacy: .public)")
                stage = .awaitingApproval
                phase = .waitingForApproval(serverName)
            case let .paired(token):
                guard !offeredProof else {
                    drop("\(serverName) offered a new key to an iPad that already has one", after: Self.turnedAwayDelay)
                    return
                }
                guard Data(base64Encoded: token)?.count == 32 else {
                    drop("\(serverName) sent a malformed token")
                    return
                }
                let status = RemoteKeychain.save(token, for: serverID)
                if status != errSecSuccess {
                    // Unsigned Simulator builds have no Keychain (-34018); a signed build always does.
                    log.error("The Keychain refused the pairing (OSStatus \(status)); it lasts until Prompter quits")
                    sessionTokens[serverID] = token
                }
                rememberPaired(serverID)
                authenticated()
            default:
                break
            }
        case .authenticated:
            // Report the script after a load even if it was refused, so the Mac shows what the glass shows.
            if case .load = command { sentScript = nil }
            host?.perform(command)
        case .idle, .connecting:
            break
        }
    }

    private func token(for server: String) -> String? {
        RemoteKeychain.token(for: server) ?? sessionTokens[server]
    }

    private func authenticated() {
        log.notice("Connected to \(self.serverName, privacy: .public)")
        notRecognisedBy = nil
        stage = .authenticated
        phase = .connected(serverName)
        retryDelay = 0.5
        sentStatus = nil
        sentScript = nil
        sentPosition = nil
        pushState()
    }

    private func rememberPaired(_ id: String) {
        var paired = pairedServers
        if !paired.contains(id) { paired.append(id) }
        defaults.set(paired, forKey: Key.pairedServers)
        hasPaired = true
    }

    /// Sends what changed since the last report: status, then the script, then the position
    /// (which counts characters of that script). Runs ten times a second.
    private func pushState() {
        guard let host else { return }
        let status = host.remoteStatus
        if status != sentStatus {
            send(.status(status))
            sentStatus = status
        }
        let script = host.remoteScript
        if sentScript?.text != script.text || sentScript?.at != script.at {
            send(.script(text: script.text, at: script.at))
            sentScript = script
            sentPosition = nil
        }
        if let position = host.remotePosition, position.line.location != NSNotFound {
            let line = position.line.location..<(position.line.location + position.line.length)
            if sentPosition?.line != line || sentPosition?.spoken != position.spoken {
                send(.position(line: line, spoken: position.spoken))
                sentPosition = (line, position.spoken)
            }
        }
    }

    private func send(_ report: RemoteReport) {
        guard let connection, let data = report.encoded() else { return }
        connection.send(content: data, completion: .contentProcessed { [weak self, weak connection] error in
            guard let error, let self, let connection, connection === self.connection else { return }
            self.drop("sending failed (\(error.debugDescription))")
        })
    }

    /// Ends the connection and tries again after `delay`, or after a short backoff that
    /// tops out at 2 s, so a Wi-Fi blip heals within the 5 s the intent allows.
    private func drop(_ reason: String, after delay: TimeInterval? = nil) {
        log.notice("Link dropped: \(reason, privacy: .public)")
        closeConnection()
        if let delay {
            nextAttempt = now + delay
        } else {
            nextAttempt = now + retryDelay
            retryDelay = min(2, retryDelay * 2)
        }
        showIdlePhase()
    }

    private func closeConnection() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        stage = .idle
    }
}

extension RemoteLink.Phase {
    /// One line for the settings panel.
    var summary: String {
        switch self {
        case .off: return "Off"
        case .searching: return "Looking for the Prompter remote on your Mac."
        case .connecting(let name): return "Connecting to \(name)."
        case .waitingForApproval(let name): return "Press Allow on the Prompter remote page on \(name)."
        case .connected(let name): return "Connected to \(name)."
        case .denied: return "Local Network access is off. Turn it on in Settings, Privacy & Security, Local Network."
        case .otherMac(let name): return "The remote on \(name) is not the one this iPad paired with. To use it, forget the paired Mac below."
        case .notRecognised(let name): return "The remote on \(name) no longer knows this iPad. Forget the paired Mac below, then press Allow on the Mac."
        }
    }
}

extension RemoteLink {
    /// A dim line on the glass, only when the user has to act or a known Mac is missing. Nil
    /// keeps the glass clean.
    var glassNote: String? {
        switch phase {
        case .waitingForApproval(let name): return "Press Allow on the Prompter remote page on \(name)"
        case .denied: return "Turn on Local Network for Prompter in Settings to use the Mac remote"
        case .searching, .connecting: return hasPaired ? "Looking for the Mac remote…" : nil
        case .otherMac(let name): return "The remote on \(name) is not the one this iPad paired with. Forget the paired Mac in settings to use it"
        case .notRecognised(let name): return "The remote on \(name) no longer knows this iPad. Forget the paired Mac in settings to pair again"
        case .off, .connected: return nil
        }
    }
}

/// HMAC proofs over the bytes PrompterCore's RemoteAuth builds (same vector as the Mac's tests).
enum RemoteCrypto {
    static func proof(token: String, role: RemoteAuth.Role, nonce: String, identity: String) -> String? {
        guard let key = Data(base64Encoded: token) else { return nil }
        let code = HMAC<SHA256>.authenticationCode(
            for: RemoteAuth.message(role: role, nonce: nonce, identity: identity),
            using: SymmetricKey(data: key)
        )
        return Data(code).base64EncodedString()
    }

    /// Constant-time check of a proof from the Mac.
    static func verify(_ proof: String, token: String, role: RemoteAuth.Role, nonce: String, identity: String) -> Bool {
        guard let key = Data(base64Encoded: token), let given = Data(base64Encoded: proof) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(
            given,
            authenticating: RemoteAuth.message(role: role, nonce: nonce, identity: identity),
            using: SymmetricKey(data: key)
        )
    }

    static func nonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = withUnsafeBytes(of: UUID().uuid) { Array($0) }
        }
        return Data(bytes).base64EncodedString()
    }
}

/// One token per paired Mac, kept in the Keychain on this device only.
enum RemoteKeychain {
    private static let service = "com.example.prompter.remote"

    static func token(for server: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: server,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String, for server: String) -> OSStatus {
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: server,
        ]
        SecItemDelete(match as CFDictionary)
        var item = match
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil)
    }

    static func delete(for server: String) {
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: server,
        ]
        SecItemDelete(match as CFDictionary)
    }
}
