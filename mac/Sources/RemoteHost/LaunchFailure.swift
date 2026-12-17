import Foundation

/// Why the window cannot show the remote, in plain words. `reason` is stable: tests and the state
/// file use it, so never rename one.
public enum LaunchFailure: Equatable, Sendable {
    case nodeMissing
    case serverFilesMissing
    case pagePortTaken(port: Int)
    case linkPortTaken(port: Int)
    case startTimedOut
    case couldNotStart(String)
    case remoteStopped(exitCode: Int32)
    case joinedRemoteStopped

    public var reason: String {
        switch self {
        case .nodeMissing: return "nodeMissing"
        case .serverFilesMissing: return "serverFilesMissing"
        case .pagePortTaken: return "pagePortTaken"
        case .linkPortTaken: return "linkPortTaken"
        case .startTimedOut: return "startTimedOut"
        case .couldNotStart: return "couldNotStart"
        case .remoteStopped: return "remoteStopped"
        case .joinedRemoteStopped: return "joinedRemoteStopped"
        }
    }

    public var title: String {
        switch self {
        case .nodeMissing: return "Node.js isn't installed"
        case .serverFilesMissing: return "This copy of the app is incomplete"
        case .pagePortTaken(let port), .linkPortTaken(let port): return "Another program is using port \(port)"
        case .startTimedOut: return "The remote didn't start in time"
        case .couldNotStart: return "The remote couldn't start"
        case .remoteStopped, .joinedRemoteStopped: return "The remote stopped"
        }
    }

    public var detail: String {
        switch self {
        case .nodeMissing:
            return "Prompter Remote runs the remote with Node.js and couldn't find it on this Mac. Install it (for example with brew install node in Terminal), then click Try again."
        case .serverFilesMissing:
            return "The remote's files are missing from the app. Rebuild it with Scripts/build-mac.sh in the Prompter folder, then open it again."
        case .pagePortTaken(let port):
            return "The control page needs port \(port) on this Mac, and another program is already using it. Quit that program, then click Try again."
        case .linkPortTaken(let port):
            return "The iPad connects to this Mac on port \(port), and another program is already using it. Quit that program, then click Try again."
        case .startTimedOut:
            return "The remote didn't answer within 15 seconds, so the app stopped it. Click Try again, or open the log to see what happened."
        case .couldNotStart(let message):
            return "macOS couldn't run Node.js: \(message). Click Try again, or open the log to see what happened."
        case .remoteStopped(let code):
            let how = code < 0 ? "stopped by signal \(-code)" : "exit code \(code)"
            return "The remote this app started stopped while the app was open (\(how)). Click Try again to start it again, or open the log to see why."
        case .joinedRemoteStopped:
            return "The remote that was already running, for example from Terminal, stopped. Click Try again to start one from this app."
        }
    }
}

public enum RemoteState: Equatable, Sendable {
    case starting
    case running(owned: Bool)
    case failed(LaunchFailure)
}
