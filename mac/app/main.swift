// A small window that runs the sharing server and opens its page in the browser.
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let server = Process(), lifeline = Pipe(), output = Pipe()
    private let status = NSTextField(wrappingLabelWithString: "Starting…")
    private let button = NSButton(title: "Open sharing page", target: nil, action: nil)
    private var window: NSWindow!
    private var text = "", page: URL?

    func applicationDidFinishLaunching(_ note: Notification) {
        let menu = NSMenu(), item = NSMenuItem(), sub = NSMenu()
        sub.addItem(withTitle: "Quit Wi-Fi Screen Share", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = sub; menu.addItem(item); NSApp.mainMenu = menu

        button.target = self; button.action = #selector(openPage)
        button.bezelStyle = .rounded; button.isEnabled = false; button.keyEquivalent = "\r"
        let stack = NSStackView(views: [status, button])
        stack.orientation = .vertical; stack.spacing = 18
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        status.alignment = .center; status.preferredMaxLayoutWidth = 330
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 170),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Wi-Fi Screen Share"; window.contentView = stack
        window.isReleasedWhenClosed = false
        window.center(); window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        startServer()
    }

    private func startServer() {
        guard let resources = Bundle.main.resourceURL else { return }
        server.executableURL = resources.appendingPathComponent("node")
        server.arguments = [resources.appendingPathComponent("server.js").path]
        var environment = ProcessInfo.processInfo.environment
        environment["NO_OPEN"] = "1"; environment["EXIT_WITH_PARENT"] = "1"
        environment["NODE_OPTIONS"] = nil
        server.environment = environment
        server.standardInput = lifeline; server.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.read(String(decoding: data, as: UTF8.self)) }
        }
        server.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.status.stringValue = "Sharing stopped unexpectedly. Quit and open the app again."; self?.button.isEnabled = false }
        }
        do { try server.run() } catch { status.stringValue = "Could not start: \(error.localizedDescription)" }
    }

    private func read(_ more: String) {
        guard page == nil else { return }
        text += more
        guard let match = text.range(of: #"http://localhost:\d+(?=\s)"#, options: .regularExpression) else { return }
        page = URL(string: String(text[match]))
        status.stringValue = "Ready. Choose your TV on the page in your browser. Keep this window open while sharing."
        button.isEnabled = true
        if ProcessInfo.processInfo.environment["NO_OPEN"] == nil { openPage() }
    }

    /// Chrome and Edge can share sound as well as the picture, so prefer them over Safari.
    @objc private func openPage() {
        guard let page else { return }
        let browser = ["com.google.Chrome", "com.microsoft.edgemac"].lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
        if let browser { NSWorkspace.shared.open([page], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration()) }
        else { NSWorkspace.shared.open(page) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ note: Notification) {
        server.terminationHandler = nil
        if server.isRunning { server.terminate() }
    }
}

let app = NSApplication.shared, delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
