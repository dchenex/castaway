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

    /// Whether a video is open instead of a photo.
    @Published private(set) var isFilm = false

    /// Whether it is the row of small photos, for browsing.
    @Published private(set) var isRow = false

    /// How long the last change of photo took, in seconds since it was opened in the browser.
    struct Timing { var ahead = false, arrived = 0.0, drawn = 0.0, onTV: Double?, sharp: Double?, behind: Double? }
    @Published private(set) var timing: Timing?

    /// Sends a picture to the TV, and returns when that was on this Mac's clock.
    var show: (CVPixelBuffer, CGImagePropertyOrientation) -> Double = { _, _ in 0 }
    /// Sends a small copy ahead of picture `id`, or, without a copy, the time at which `show` sent it.
    var still: (_ id: UInt32, _ copy: Data, _ time: Double?) -> Void = { _, _, _ in }
    /// Called before the first picture of a video, and again when photos are back.
    var prepare: (_ film: Bool) -> Void = { _ in }
    var sound: FilmPlayer.Sound = { _, _, _ in }
    /// Whether a TV plays the sound of videos, so that the browser should not.
    var playsOnTV: () -> Bool = { false }

    private(set) var isOn = false
    private var link: PhotoLink?
    private var number = 0, step = 0, decoding = 0
    private var lastHeard = Date.distantPast, lastFilm = Date.distantPast
    private var original: Picture?, view: CGRect? // the part that is zoomed in on
    private var film: FilmPlayer?

    init() {
        do {
            link = try PhotoLink(handle: { [weak self] message, number in
                if case .want = message { return await self?.film?.bytes.want() ?? "" } // may take a few seconds
                return await self?.receive(message, number) ?? ""
            }, failed: { [weak self] text in Task { @MainActor in self?.problem = "Could not listen for the browser extension (\(text)). Is the app open twice?" } })
        } catch { problem = "Could not listen for the browser extension: \(error.localizedDescription)" }
    }

    func start() { isOn = true; clear() }
    func stop() { isOn = false; forget() }

    /// Called every second. Goes black if the browser went away without saying so.
    func check() {
        let heard = Date().timeIntervalSince(lastHeard) < 8
        if heard != isLinked { isLinked = heard }
        if !heard, number != 0, isOn { clear() }
        if film != nil, Date().timeIntervalSince(lastFilm) > 5 { endFilm(); draw() }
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
        case .photo(let data, let newStep, let ahead, let row):
            // Never let an older photo, or a rougher copy of this one, replace what is showing.
            guard new > number || (new == number && newStep > step) else { return "old" }
            if new > number {
                endFilm(); original = nil; view = nil
                opened = Double(new) / 1000; sent = [:]
                if row != isRow { isRow = row }
                timing = row ? nil : Timing(ahead: ahead, arrived: Date().timeIntervalSince1970 - opened)
            }
            number = new; step = newStep
            decode(data, whole: newStep == 3)
        case .view(let part):
            guard new == number else { return "old" }
            view = part
            draw()
        case .film(let now):
            guard new >= number else { return "old" }
            if new > number { number = new; step = 0; original = nil; view = nil; isRow = false }
            lastFilm = Date()
            if film?.isSame(now) != true {
                film?.stop()
                var isFirst = true
                film = FilmPlayer(now, show: { [weak self] picture, orientation in
                    guard let self, self.isOn else { return }
                    if isFirst { isFirst = false; self.isFilm = true; self.prepare(true) }
                    _ = self.show(picture, orientation)
                }, sound: sound)
            }
            film?.follow(now)
            return playsOnTV() ? "sound" : "quiet"
        case .filmEnd:
            if new == number { endFilm(); draw() }
        case .bytes(let data, let from): film?.bytes.deliver(data, from: from)
        case .want: break
        }
        return "ok"
    }

    private func endFilm() {
        guard film != nil else { return }
        film?.stop(); film = nil
        if isFilm { isFilm = false; prepare(false) }
    }

    private func forget() { isRow = false; number = 0; step = 0; decoding += 1; photo = nil; original = nil; view = nil; endFilm() }
    private func clear() { forget(); draw() }

    private func decode(_ data: Data, whole: Bool) {
        decoding += 1
        let id = decoding
        Task {
            let photo = await Task.detached(priority: .userInitiated) {
                CGImageSourceCreateWithData(data as CFData, nil).flatMap { whole ? PhotoRenderer.loadWhole($0) : PhotoRenderer.load($0) }
            }.value
            guard id == decoding, let photo else { return } // unreadable: keep what is showing
            if whole { original = photo } else { self.photo = photo }
            draw()
        }
    }

    private var isDrawing = false, isStale = false
    private var opened = 0.0, sent: [UInt32: Double] = [:], pictures: UInt32 = 0 // when, in seconds since 1970

    /// What a TV says about a picture: that its small copy is up, or that the sharp one is.
    func report(_ report: [String: Double]) {
        guard let id = report["id"].flatMap({ UInt32(exactly: $0) }), let sent = sent[id], timing != nil else { return }
        if let still = report["still"], timing?.onTV == nil { timing?.onTV = sent - opened + still / 1000 }
        if let sharp = report["sharp"], step > 1, timing?.sharp == nil { timing?.sharp = sent - opened + sharp / 1000 }
        if let behind = report["behind"] { timing?.behind = behind / 1000 }
    }

    /// Draws the latest state. While zooming, changes that arrive during a drawing are drawn together after it.
    private func draw() {
        isStale = true
        guard !isDrawing else { return }
        isDrawing = true
        Task {
            while isStale {
                isStale = false
                await drawOnce(quickly: view != nil, isNew: true)
                if view != nil, !isStale { // once it rests, draw it properly
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    if !isStale { await drawOnce(quickly: false, isNew: false) }
                }
            }
            isDrawing = false
        }
    }

    private func drawOnce(quickly: Bool, isNew: Bool) async {
        guard isOn, !isFilm else { return }
        let picture = view == nil ? photo : original ?? photo, part = view
        pictures += 1
        let id = pictures
        if isNew, let copy = await Task.detached(priority: .userInitiated, operation: { PhotoRenderer.still(picture, part: part) }).value {
            guard isOn, !isFilm else { return }
            still(id, copy, nil)
            let now = Date().timeIntervalSince1970
            if sent.isEmpty, picture != nil { timing?.drawn = now - opened - (timing?.arrived ?? 0) }
            sent[id] = now
            if sent.count > 50 { sent = [id: now] }
            if isStale { return } // already something newer to draw
        }
        let frame = await Task.detached(priority: .userInitiated) { PhotoRenderer.compose(picture, part: part, quickly: quickly) }.value
        guard let frame, isOn, !isFilm else { return }
        let time = show(frame.buffer, .up)
        if isNew { still(id, Data(), time) }
    }
}

/// The browsers that can run the extension, and how it gets into them.
enum BrowserExtension {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Castaway Extension", isDirectory: true)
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
        for name in try FileManager.default.subpathsOfDirectory(atPath: inside.path) where !(name as NSString).pathExtension.isEmpty {
            let copy = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contentsOf: inside.appendingPathComponent(name)).write(to: copy)
        }
    }

    /// Keeps a copy that was saved earlier in step with this version of the app.
    static func refresh() { if FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path) { try? saveForChrome() } }
}
