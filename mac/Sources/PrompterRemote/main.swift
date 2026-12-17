// Prompter Remote: the Mac remote (remote/server.mjs and its control page) in its own window.
//
// On launch it joins a remote that is already running on the page port (from Terminal, say) or starts
// one with node and stops it on quit. RemoteHost decides which and owns the process; this file is the
// window, the menus and the status view. Build and install with Scripts/build-mac.sh.

import Cocoa
import RemoteHost
import WebKit

let environment = ProcessInfo.processInfo.environment
let background = NSColor(srgbRed: 0x11 / 255.0, green: 0x12 / 255.0, blue: 0x14 / 255.0, alpha: 1)
let minZoom: CGFloat = 0.5, maxZoom: CGFloat = 3

// Test affordance: the lifecycle test runs the real app with no window or Dock icon, so it never takes
// focus from the person at the Mac or remembers a frame a test chose. Everything else, the page load included, runs for real.
let headless = environment["PROMPTER_REMOTE_HEADLESS"] == "1"
// Test affordance: a machine-readable trail of what the app did, one JSON object per line.
let reporter = StateReporter(path: environment["PROMPTER_REMOTE_STATE_FILE"])
// Test affordance: a picture of each new thing the window settles on, for checking it by eye later.
let snapshotPath = environment["PROMPTER_REMOTE_SNAPSHOT"].flatMap { $0.isEmpty ? nil : $0 }

/// Unhandled keys reach the end of the responder chain and beep; the control page already handled or
/// ignored them on purpose.
final class RemoteWindow: NSWindow {
    override func noResponder(for eventSelector: Selector) {
        if eventSelector == #selector(NSResponder.keyDown(with:)) { return }
        super.noResponder(for: eventSelector)
    }
}

/// A native view (not HTML) for starting and failures, so the web view only ever shows the control page.
final class StatusView: NSView {
    let spinner = NSProgressIndicator()
    let title = NSTextField(labelWithString: "")
    let detail = NSTextField(wrappingLabelWithString: "")
    let retry = NSButton(title: "Try again", target: nil, action: nil)
    let log = NSButton(title: "Show log", target: nil, action: nil)
    private let buttons: NSStackView

    override init(frame: NSRect) {
        buttons = NSStackView(views: [retry, log])
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = background.cgColor
        spinner.style = .spinning
        spinner.controlSize = .regular
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        title.textColor = .white
        title.alignment = .center
        detail.font = .systemFont(ofSize: 14)
        detail.textColor = NSColor(white: 0.72, alpha: 1)
        detail.alignment = .center
        detail.preferredMaxLayoutWidth = 460
        retry.bezelStyle = .rounded
        retry.keyEquivalent = "\r"
        log.bezelStyle = .rounded
        buttons.spacing = 12
        let stack = NSStackView(views: [spinner, title, detail, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.setCustomSpacing(20, after: detail)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 32),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    func showStarting(_ message: String) {
        spinner.isHidden = false
        spinner.startAnimation(nil)
        title.stringValue = message
        detail.isHidden = true
        buttons.isHidden = true
    }

    func showFailure(title text: String, detail more: String) {
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        title.stringValue = text
        detail.stringValue = more
        detail.isHidden = false
        buttons.isHidden = false
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate {
    private let config = RemoteConfig(environment: environment)
    private let logURL = environment["PROMPTER_REMOTE_LOG"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? LogFile.defaultURL()
    private var supervisor: RemoteSupervisor!
    private var window: RemoteWindow!
    private var web: WKWebView!
    private var status: StatusView!
    private var signalSources: [DispatchSourceSignal] = []
    /// One automatic reload per page failure before the window gives up and asks.
    private var reloadedOnce = false
    /// Set when the page itself failed while the remote runs, so Try again reloads instead of restarting.
    private var pageFailed = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // kill and Ctrl-C quit the same way the menu does, so the remote this app started stops too.
        // A no-op handler, never SIG_IGN: an ignored signal stays ignored in node and in every process it starts.
        for number in [SIGTERM, SIGINT] {
            signal(number) { _ in }
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }

        LogFile.rotateIfNeeded(logURL)
        let script = environment["PROMPTER_REMOTE_SERVER"].flatMap { $0.isEmpty ? nil : $0 }
            ?? Bundle.main.resourceURL?.appendingPathComponent("remote/server.mjs").path ?? ""
        let hints = BuildHints.load(from: Bundle.main.url(forResource: "config", withExtension: "json"))
        supervisor = RemoteSupervisor(
            config: config,
            serverScript: script,
            logURL: logURL,
            locator: NodeLocator(environment: environment, hints: hints),
            environment: environment,
            callbackQueue: .main
        )
        supervisor.onState = { [weak self] state in
            MainActor.assumeIsolated { self?.remoteChanged(state) }
        }

        buildMenu()
        buildWindow()
        supervisor.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // Synchronous on purpose: while a quit is pending AppKit runs a modal run loop, and queued async work
    // (or .terminateLater) never completed there in an earlier app built the same way.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        supervisor?.stop()
        reporter?.quit()
        return .terminateNow
    }

    // MARK: Remote state

    private func remoteChanged(_ state: RemoteState) {
        let pid = state == .running(owned: true) ? supervisor.lastSpawnedPID : nil
        reporter?.state(state, pid: pid, url: config.pageURL)
        switch state {
        case .starting:
            showStarting()
        case .running:
            reloadedOnce = false
            pageFailed = false
            loadPage()
        case .failed(let failure):
            web.stopLoading()
            showFailure(title: failure.title, detail: failure.detail)
        }
    }

    private func showStarting() {
        status.showStarting("Starting the remote…")
        status.isHidden = false
        web.isHidden = true
    }

    private func showFailure(title: String, detail: String) {
        status.showFailure(title: title, detail: detail)
        status.isHidden = false
        web.isHidden = true
        window.makeFirstResponder(status.retry)
        snapshot()
    }

    @objc private func tryAgain() {
        if pageFailed, case .running = supervisor.state {
            pageFailed = false
            reloadedOnce = false
            showStarting()
            loadPage()
        } else {
            supervisor.retry()
        }
    }

    // MARK: Page

    private func loadPage() {
        web.load(URLRequest(url: config.pageURL))
    }

    private func isPage(_ url: URL) -> Bool {
        url.scheme == "http" && url.host == "127.0.0.1" && url.port == config.pagePort
    }

    private func pageProblem(_ message: String) {
        reporter?.page(loaded: false, url: nil, error: message)
        guard case .running = supervisor.state else { return }
        if !reloadedOnce {
            reloadedOnce = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.loadPage() }
            return
        }
        pageFailed = true
        showFailure(
            title: "The control page didn't open",
            detail: "The remote is running, but its page didn't load in this window (\(message)). Click Try again to load it again."
        )
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url, isPage(url) else { return }
        reloadedOnce = false
        pageFailed = false
        reporter?.page(loaded: true, url: url.absoluteString, error: nil)
        web.isHidden = false
        status.isHidden = true
        window.makeFirstResponder(web)
        snapshot()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        failed(error)
    }

    private func failed(_ error: any Error) {
        let nsError = error as NSError
        // Cancelled: a newer load replaced this one. 102: the policy decision moved the link elsewhere.
        if nsError.code == NSURLErrorCancelled || (nsError.domain == "WebKitErrorDomain" && nsError.code == 102) { return }
        pageProblem(nsError.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pageProblem("the page stopped unexpectedly")
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
        if isPage(url) { return decisionHandler(.allow) }
        // Links in a script (help pages, say) belong in the browser, not in the remote's window.
        if url.scheme == "http" || url.scheme == "https", navigationAction.targetFrame?.isMainFrame ?? true {
            NSWorkspace.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            if isPage(url) {
                webView.load(navigationAction.request)
            } else if url.scheme == "http" || url.scheme == "https" {
                NSWorkspace.shared.open(url)
            }
        }
        return nil
    }

    // MARK: Panels

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = !parameters.allowsDirectories
        panel.beginSheetModal(for: window) { response in
            completionHandler(response == .OK ? panel.urls : nil)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: window) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in completionHandler(response == .alertFirstButtonReturn) }
    }

    // MARK: Snapshot

    private func snapshot() {
        guard let path = snapshotPath else { return }
        if !web.isHidden {
            web.takeSnapshot(with: nil) { image, _ in
                guard let image, let png = AppDelegate.png(image) else { return }
                AppDelegate.write(png, to: path)
            }
        } else if let rep = status.bitmapImageRepForCachingDisplay(in: status.bounds) {
            status.cacheDisplay(in: status.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) { AppDelegate.write(png, to: path) }
        }
    }

    private static func png(_ image: NSImage) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    private static func write(_ png: Data, to path: String) {
        guard (try? png.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil else { return }
        reporter?.snapshot(path: path)
    }

    // MARK: Window

    private func buildWindow() {
        window = RemoteWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Prompter Remote"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = background
        window.minSize = NSSize(width: 760, height: 520)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.center()
        if !headless {
            window.setFrameUsingName("PrompterRemoteMain")
            window.setFrameAutosaveName("PrompterRemoteMain")
        }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.underPageBackgroundColor = background
        // No white flash before the page paints. A private key, so only when this macOS still has it.
        if web.responds(to: Selector(("_setDrawsBackground:"))) { web.setValue(false, forKey: "drawsBackground") }
        web.isInspectable = true
        let zoom = UserDefaults.standard.double(forKey: "pageZoom")
        web.pageZoom = zoom > 0 ? min(max(CGFloat(zoom), minZoom), maxZoom) : 1
        web.isHidden = true

        status = StatusView(frame: .zero)
        status.retry.target = self
        status.retry.action = #selector(tryAgain)
        status.log.target = self
        status.log.action = #selector(showLog)

        let content = NSView()
        content.wantsLayer = true
        content.layer?.backgroundColor = background.cgColor
        for view in [web!, status!] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                view.topAnchor.constraint(equalTo: content.topAnchor),
                view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
        }
        window.contentView = content
        showStarting()
        if !headless {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }

    // MARK: Menu actions

    @objc private func reloadPage() {
        if case .failed = supervisor.state {
            supervisor.retry()
        } else if case .running = supervisor.state {
            reloadedOnce = false
            pageFailed = false
            loadPage()
        }
    }

    private func setZoom(_ value: CGFloat) {
        web.pageZoom = min(max((value * 10).rounded() / 10, minZoom), maxZoom)
        UserDefaults.standard.set(Double(web.pageZoom), forKey: "pageZoom")
    }

    @objc private func zoomIn() { setZoom(web.pageZoom + 0.1) }
    @objc private func zoomOut() { setZoom(web.pageZoom - 0.1) }
    @objc private func zoomReset() { setZoom(1) }

    @objc private func showLog() {
        if FileManager.default.fileExists(atPath: logURL.path) { NSWorkspace.shared.open(logURL) } else { NSSound.beep() }
    }

    private func buildMenu() {
        let bar = NSMenu()
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, mine: Bool = false) -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
            entry.keyEquivalentModifierMask = modifiers
            if mine { entry.target = self }
            return entry
        }
        @discardableResult func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let submenu = NSMenu(title: title)
            items.forEach(submenu.addItem)
            let host = NSMenuItem()
            host.submenu = submenu
            bar.addItem(host)
            return submenu
        }
        menu("Prompter Remote", [
            item("About Prompter Remote", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Hide Prompter Remote", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Prompter Remote", #selector(NSApplication.terminate(_:)), "q"),
        ])
        menu("File", [
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        // Without these items Cmd-C, Cmd-V and friends never reach the web view.
        menu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        // Cmd-= is what a US keyboard types for Cmd-+, so a hidden twin answers to it.
        let zoomInTwin = item("Zoom In", #selector(zoomIn), "=", mine: true)
        zoomInTwin.isHidden = true
        zoomInTwin.allowsKeyEquivalentWhenHidden = true
        menu("View", [
            item("Reload Page", #selector(reloadPage), "r", mine: true),
            .separator(),
            item("Actual Size", #selector(zoomReset), "0", mine: true),
            item("Zoom In", #selector(zoomIn), "+", mine: true),
            zoomInTwin,
            item("Zoom Out", #selector(zoomOut), "-", mine: true),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        NSApp.windowsMenu = menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
        ])
        NSApp.helpMenu = menu("Help", [item("Show remote log", #selector(showLog), mine: true)])
        NSApp.mainMenu = bar
    }
}

// Top-level code runs on the main thread; this says so to the compiler.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(headless ? .accessory : .regular)
    app.run()
}
