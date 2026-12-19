// Native host for the Finance app bundle.
//
// Responsibilities:
//   * own a Dock tile, a menu bar item and a window with a WKWebView
//   * keep running when the window is closed (Dock click reopens it)
//   * start `Contents/Resources/launcher` as a child and stop it on Quit
//   * clean up a server orphaned by an earlier force quit
//
// Why this exists at all: a BEAM never talks to the window server, so a bundle
// whose executable is just a shell script never "finishes launching" — the Dock
// keeps the launch animation running and the app has no menu, no Quit and no
// window. An NSApplication fixes all four.
//
// The shell part still owns environment, SECRET_KEY_BASE and migrations.

import Cocoa
import WebKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    private var server: Process?
    private var terminating = false
    private var didLoadUI = false

    private var statusItem: NSStatusItem?
    private var window: NSWindow?
    private var webView: WKWebView?

    /// Page to return to after the window was closed and the session locked.
    private var lastReturnTo = "/"
    private var windowWasClosed = false

    /// Chosen destination and in-progress temp file per running download.
    private var destinations: [ObjectIdentifier: (URL, URL)] = [:]

    private let port = ProcessInfo.processInfo.environment["FINANCE_PORT"] ?? "4100"

    private var appURL: URL { URL(string: "http://localhost:\(port)/")! }

    private var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/finance.log")
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        startServer()
        waitForServer(remaining: 300)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        terminating = true

        guard let server, server.isRunning else { return .terminateNow }

        // The launcher execs into the release, so the child PID is the BEAM by
        // the time we get here. SIGTERM starts its graceful shutdown.
        server.terminate()

        let deadline = Date().addingTimeInterval(8)
        while server.isRunning && Date() < deadline {
            usleep(50_000)
        }

        if server.isRunning {
            kill(server.processIdentifier, SIGKILL)
        }

        return .terminateNow
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        showWindow()
        return true
    }

    // MARK: - Server

    private func startServer() {
        let resources = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources", isDirectory: true)
        let launcher = resources.appendingPathComponent("launcher")

        guard FileManager.default.isExecutableFile(atPath: launcher.path) else {
            fail("Der Launcher fehlt im Bundle:\n\(launcher.path)")
            return
        }

        if let other = otherRunningInstance() {
            appendLog("--- another Finance instance is running (pid \(other.processIdentifier)) ---")
            fail(
                """
                Finance läuft bereits.

                Es ist eine zweite Kopie aktiv (PID \(other.processIdentifier), \
                \(other.bundleURL?.path ?? "unbekannter Pfad")), die Port \(port) hält.

                Beende sie über das Menüleistensymbol → „Beenden“ oder mit:

                    osascript -e 'quit app "Finance"'

                und starte diese Version erneut. Es kann immer nur eine Instanz laufen.
                """
            )
            return
        }

        if let listener = portListener(port), stopOrphanedServer(pid: listener.pid) {
            appendLog("--- stopped orphaned Finance server (pid \(listener.pid)) ---")
        }

        if let listener = portListener(port) {
            appendLog("--- port \(port) in use by pid \(listener.pid) (\(listener.command)) ---")
            fail(
                """
                Port \(port) ist belegt: \(listener.command) (PID \(listener.pid)).

                Das ist keine Finance-Instanz, sondern ein anderer Prozess — meist \
                eine Dev-Version (mix phx.server) oder ein zweiter Webserver.

                Beende ihn mit:

                    kill \(listener.pid)

                und starte Finance erneut. Ein anderer Port ist bewusst nicht \
                vorgesehen: er wäre eine andere Cookie-Domain und damit ein neuer Login.
                """
            )
            return
        }

        let task = Process()
        task.executableURL = launcher
        var environment = ProcessInfo.processInfo.environment
        environment["FINANCE_PORT"] = port
        task.environment = environment

        if let log = openLog() {
            task.standardOutput = log
            task.standardError = log
        }

        task.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                guard let self else { return }

                self.server = nil
                // A deliberate Quit already stopped the child; anything else is
                // the launcher giving up (bad port, failed migration, crash).
                guard !self.terminating else { return }

                self.reportUnexpectedExit(status: finished.terminationStatus)
                NSApp.terminate(nil)
            }
        }

        do {
            try task.run()
            server = task
        } catch {
            fail("Server konnte nicht gestartet werden:\n\(error.localizedDescription)")
        }
    }

    private func waitForServer(remaining: Int) {
        var request = URLRequest(url: appURL)
        request.timeoutInterval = 2

        URLSession.shared.dataTask(with: request) { [weak self] _, response, _ in
            DispatchQueue.main.async {
                guard let self else { return }

                if let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode) {
                    self.appendLog("--- server ready ---")
                    self.loadUI()
                } else if remaining > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        self.waitForServer(remaining: remaining - 1)
                    }
                } else {
                    self.appendLog("--- server did not answer within 5 minutes ---")
                    self.showWindow()
                }
            }
        }.resume()
    }

    /// Another copy of the bundle (e.g. the installed one in /Applications while
    /// this window was opened from a DMG) is already running.
    private func otherRunningInstance() -> NSRunningApplication? {
        guard let bundleID = Bundle.main.bundleIdentifier else { return nil }

        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first { $0.processIdentifier != getpid() }
    }

    /// A Finance server left behind by a host that was force quit: a BEAM from a
    /// Finance bundle whose parent is gone (reparented to launchd). Stops it and
    /// returns true; leaves every other listener alone.
    private func stopOrphanedServer(pid: String) -> Bool {
        guard let pidValue = pid_t(pid) else { return false }

        let ps = Process()
        let pipe = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-o", "ppid=,command=", "-p", pid]
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice

        guard (try? ps.run()) != nil else { return false }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()

        let fields = output.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ", maxSplits: 1)
        guard fields.count == 2,
              fields[0] == "1",
              fields[1].contains(".app/Contents/Resources/finance_app/")
        else { return false }

        kill(pidValue, SIGTERM)
        let deadline = Date().addingTimeInterval(8)
        while kill(pidValue, 0) == 0 && Date() < deadline {
            usleep(100_000)
        }
        if kill(pidValue, 0) == 0 {
            kill(pidValue, SIGKILL)
            usleep(200_000)
        }
        return true
    }

    /// PID and command of the process listening on `port`, if any.
    private func portListener(_ port: String) -> (pid: String, command: String)? {
        let lsof = Process()
        let pipe = Pipe()
        lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        lsof.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpc"]
        lsof.standardOutput = pipe
        lsof.standardError = FileHandle.nullDevice

        guard (try? lsof.run()) != nil else { return nil }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        lsof.waitUntilExit()

        guard lsof.terminationStatus == 0 else { return nil }

        var pid: String?
        var command: String?

        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            if line.hasPrefix("p") {
                pid = String(line.dropFirst())
            } else if line.hasPrefix("c") {
                command = String(line.dropFirst())
            }
        }

        guard let pid else { return nil }
        return (pid, command ?? "unbekannter Prozess")
    }

    // MARK: - UI

    private func loadUI() {
        makeWindowIfNeeded()
        guard let webView else { return }

        if !didLoadUI {
            didLoadUI = true
            webView.load(URLRequest(url: appURL))
        }

        showWindow()
    }

    private func makeWindowIfNeeded() {
        guard window == nil else { return }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()

        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = self
        // Window requests (`target="_blank"`) only arrive via the UI delegate.
        web.uiDelegate = self

        let frame = NSRect(x: 0, y: 0, width: 1240, height: 820)
        let newWindow = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = "Finance"
        newWindow.contentView = web
        newWindow.minSize = NSSize(width: 900, height: 600)
        newWindow.setFrameAutosaveName("FinanceMainWindow")
        newWindow.isReleasedWhenClosed = false
        newWindow.delegate = self
        newWindow.center()

        webView = web
        window = newWindow
    }

    private func showWindow() {
        makeWindowIfNeeded()

        // Closing the window ends the UI session. If the lock navigation did
        // not finish before the window disappeared, run it now so reopening
        // never shows the previous page again.
        if windowWasClosed {
            windowWasClosed = false
            if webView?.url?.path != "/users/locked" {
                loadLockPage(returnTo: lastReturnTo)
            }
        }

        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        appendLog("--- window shown ---")
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard !terminating else { return }

        let path = currentPath
        if !path.hasPrefix("/users/locked") {
            lastReturnTo = path
        }

        windowWasClosed = true
        loadLockPage(returnTo: lastReturnTo)
    }

    private var currentPath: String {
        guard let url = webView?.url else { return "/" }

        let path = url.path.isEmpty ? "/" : url.path
        if let query = url.query { return "\(path)?\(query)" }
        return path
    }

    private func loadLockPage(returnTo: String) {
        guard let webView,
              var components = URLComponents(
                  url: URL(string: "http://localhost:\(port)/users/session-lock")!,
                  resolvingAgainstBaseURL: false
              )
        else { return }

        components.queryItems = [URLQueryItem(name: "return_to", value: returnTo)]
        guard let url = components.url else { return }
        webView.load(URLRequest(url: url))
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = item.button {
            button.image = NSImage(
                systemSymbolName: "chart.line.uptrend.xyaxis",
                accessibilityDescription: "Finance"
            )
            button.image?.isTemplate = true
            button.toolTip = "Finance"
        }

        let menu = NSMenu()
        add(menu, "Finance öffnen", #selector(menuOpenWindow), "o")
        add(menu, "Im Browser öffnen", #selector(menuOpenBrowser), "")
        add(menu, "Neu laden", #selector(menuReload), "r")
        menu.addItem(.separator())
        add(menu, "Beenden", #selector(menuQuit), "q")

        item.menu = menu
        statusItem = item
    }

    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = self
    }

    @objc private func menuOpenWindow() {
        if didLoadUI {
            showWindow()
        } else {
            // Still starting: make the wait visible instead of doing nothing.
            showWindow()
            waitForServer(remaining: 300)
        }
    }

    @objc private func menuOpenBrowser() {
        NSWorkspace.shared.open(appURL)
    }

    @objc private func menuReload() {
        webView?.reload()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        // Keep the app's own pages inside the window; everything else belongs
        // in the user's default browser.
        let isLocal = url.host == "localhost" || url.host == "127.0.0.1"
        if isLocal {
            decisionHandler(.allow)
        } else {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        }
    }

    /// The window shows the app; files (CSV, XLSX, OFX, PDF …) are saved to
    /// disk instead of replacing the page. Sub-frames stay inline so the
    /// statement preview can still show a PDF.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        decisionHandler(shouldDownload(navigationResponse) ? .download : .allow)
    }

    private func shouldDownload(_ response: WKNavigationResponse) -> Bool {
        guard response.isForMainFrame else { return false }

        if let http = response.response as? HTTPURLResponse,
           let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
           disposition.lowercased().hasPrefix("attachment") {
            return true
        }

        // Anything WebKit cannot render as a page is a file.
        return !(response.response.mimeType ?? "").hasPrefix("text/html")
    }

    // MARK: - WKUIDelegate

    /// `target="_blank"` links (exports, statement PDFs) get a window request
    /// the single-window app cannot honour. Loading them here is safe: the
    /// response is never rendered, because anything that is a file rather than
    /// a page becomes a download (see `decidePolicyFor navigationResponse`).
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        webView.load(navigationAction.request)
        return nil
    }

    // MARK: - WKDownloadDelegate

    func webView(
        _ webView: WKWebView,
        navigationResponse: WKNavigationResponse,
        didBecome download: WKDownload
    ) {
        download.delegate = self
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFilename
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first

        let finish: (NSApplication.ModalResponse) -> Void = { result in
            guard result == .OK, let destination = panel.url else {
                completionHandler(nil)
                return
            }

            // WebKit refuses to write onto an existing file, so the transfer
            // goes to a hidden sibling that replaces the target when it is done.
            let temporary = destination.deletingLastPathComponent()
                .appendingPathComponent(".\(UUID().uuidString)-\(destination.lastPathComponent)")
            self.destinations[ObjectIdentifier(download)] = (destination, temporary)
            completionHandler(temporary)
        }

        if let window, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let (destination, temporary) = destinations.removeValue(
            forKey: ObjectIdentifier(download)
        ) else { return }

        do {
            try replace(temporary, with: destination)
            appendLog("--- download: \(destination.path) ---")
        } catch {
            appendLog("--- download could not be saved: \(error.localizedDescription) ---")
            alert("Der Download konnte nicht gespeichert werden:\n\(error.localizedDescription)", style: .warning)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        // Without a destination the save panel was cancelled — not worth an alert.
        guard let (_, temporary) = destinations.removeValue(forKey: ObjectIdentifier(download))
        else { return }

        try? FileManager.default.removeItem(at: temporary)
        appendLog("--- download failed: \(error.localizedDescription) ---")
        alert("Der Download ist fehlgeschlagen:\n\(error.localizedDescription)", style: .warning)
    }

    private func replace(_ temporary: URL, with destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }

    // MARK: - Menu (key equivalents)

    func buildMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "Über Finance",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        let quit = appMenu.addItem(
            withTitle: "Finance beenden",
            action: #selector(menuQuit),
            keyEquivalent: "q"
        )
        quit.target = self
        appItem.submenu = appMenu

        // Without an Edit menu ⌘C/⌘V inside the web view do nothing.
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Bearbeiten")
        editMenu.addItem(withTitle: "Widerrufen", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Wiederholen", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Ausschneiden", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Kopieren", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Einsetzen", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Alles auswählen", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Helpers

    private func reportUnexpectedExit(status: Int32) {
        alert(
            "Der Server wurde beendet (Status \(status)). Details stehen in ~/Library/Logs/finance.log.",
            style: .warning
        )
    }

    private func fail(_ message: String) {
        appendLog("--- \(message) ---")
        alert(message, style: .critical)
        NSApp.terminate(nil)
    }

    private func alert(_ message: String, style: NSAlert.Style) {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = "Finance"
        alert.informativeText = message
        alert.alertStyle = style
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func openLog() -> FileHandle? {
        try? FileManager.default.createDirectory(
            at: logURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }

        let handle = try? FileHandle(forWritingTo: logURL)
        handle?.seekToEndOfFile()
        return handle
    }

    private func appendLog(_ line: String) {
        guard let handle = openLog() else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let text = "\(formatter.string(from: Date())) \(line)\n"
        handle.write(Data(text.utf8))
        try? handle.close()
    }
}

let application = NSApplication.shared
// Regular app: Dock tile, menu bar, ⌘Q and "Quit" from the Dock all work.
application.setActivationPolicy(.regular)

let delegate = AppDelegate()
application.delegate = delegate
delegate.buildMenu()

application.run()
