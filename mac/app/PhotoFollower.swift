import AppKit
import ImageIO

/// Shows the photo that is open in the browser, and black when none is.
@MainActor
final class PhotoFollower: ObservableObject {
    @Published private(set) var photo: Picture?
    @Published private(set) var problem: String?
    /// Whether the extension has been heard from lately.
    @Published private(set) var isLinked = false
    /// Where the extension is older than the one this app came with, if it is.
    enum Outdated { case chrome, zen }
    @Published private(set) var outdated: Outdated?

    var show: (CVPixelBuffer) -> Void = { _ in }
    private(set) var isOn = false
    private var link: PhotoLink?
    private var number = 0, step = 0, drawing = 0
    private var lastHeard = Date.distantPast

    init() {
        do {
            link = try PhotoLink(handle: { [weak self] message, number in await self?.receive(message, number) ?? "" },
                                 failed: { [weak self] text in Task { @MainActor in self?.problem = "Could not listen for the browser extension (\(text)). Is the app open twice?" } })
        } catch { problem = "Could not listen for the browser extension: \(error.localizedDescription)" }
    }

    func start() { isOn = true; clear() }
    func stop() { isOn = false; number = 0; step = 0; drawing += 1; photo = nil }

    /// Called every second. Goes black if the browser went away without saying so.
    func check() {
        let heard = Date().timeIntervalSince(lastHeard) < 8
        if heard != isLinked { isLinked = heard }
        if !heard, number != 0, isOn { clear() }
    }

    private func receive(_ message: PhotoLink.Message, _ new: Int) -> String {
        lastHeard = Date()
        if case .beat(let version, let inChrome) = message {
            let old: Outdated? = version == BrowserExtension.version ? nil : inChrome ? .chrome : .zen
            if old != outdated { outdated = old }
        }
        guard isOn else { return "off" }
        switch message {
        case .beat:
            if new == 0 { if number != 0 { clear() } } // looking at Google Photos, but not at one photo
            else if new != number { return "resend" }
        case .clear:
            if new >= number { clear() }
        case .photo(let data, let newStep):
            // Never let an older photo, or a rougher copy of this one, replace what is showing.
            guard new > number || (new == number && newStep > step) else { return "old" }
            number = new; step = newStep
            draw(data)
        }
        return "ok"
    }

    private func clear() { number = 0; step = 0; draw(nil) }

    private func draw(_ data: Data?) {
        drawing += 1
        let id = drawing
        Task {
            let (photo, frame) = await Task.detached(priority: .userInitiated) { () -> (Picture?, Frame?) in
                let photo = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap(PhotoRenderer.load)
                if data != nil && photo == nil { return (nil, nil) } // unreadable: keep what is showing
                return (photo, PhotoRenderer.compose(photo))
            }.value
            guard id == drawing, let frame else { return }
            self.photo = photo
            show(frame.buffer)
        }
    }
}

/// The browsers that can run the extension, and how it gets into them.
enum BrowserExtension {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Wi-Fi Screen Share Extension", isDirectory: true)
    static var zen: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "app.zen-browser.zen") }

    static let version = Bundle.main.url(forResource: "manifest", withExtension: "json", subdirectory: "extension")
        .flatMap { try? JSONSerialization.jsonObject(with: Data(contentsOf: $0)) as? [String: Any] }?["version"] as? String

    /// Opens the add-on file in Zen, which asks whether to add it.
    static func addToZen() throws {
        guard let zen, let file = Bundle.main.url(forResource: "photos", withExtension: "xpi") else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent("photos.xpi")
        try Data(contentsOf: file).write(to: copy)
        NSWorkspace.shared.open([copy], withApplicationAt: zen, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Chrome loads its extension from a folder.
    static func saveForChrome() throws {
        guard let inside = Bundle.main.url(forResource: "extension", withExtension: nil) else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["manifest.json", "background.js", "watch.js"] {
            try Data(contentsOf: inside.appendingPathComponent(name)).write(to: folder.appendingPathComponent(name))
        }
    }

    /// Keeps a copy that was saved earlier in step with this version of the app.
    static func refresh() { if FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path) { try? saveForChrome() } }
}
