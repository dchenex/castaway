#if os(macOS)
import AppKit
#endif
import CoreMedia
import ImageIO
import SwiftUI

/// Shows the photo that is open in the browser, and black when none is.
@MainActor
final class PhotoFollower: ObservableObject {
    @Published private(set) var photo: Picture?
    @Published private(set) var problem: String?
    /// Whether the extension has been heard from lately.
    @Published private(set) var isLinked = false
    /// Where the extension is older than the one this app came with, if it is.
    enum Outdated { case chromium, firefox }
    @Published private(set) var outdated: Outdated?

    /// Whether a video is open instead of a photo.
    @Published private(set) var isFilm = false

    /// Whether it is the row of small photos, for browsing.
    @Published private(set) var isRow = false

    /// What goes to the TV: normally what is open in the browser.
    struct Shown { var number = 0, photo: Picture?, original: Picture?, view: CGRect?, isRow = false }
    /// The photo that stays on the TV while something else is open, if one is held.
    @Published private(set) var hold: Shown?
    var isHeld: Bool { hold != nil }
    var shown: Shown { hold ?? Shown(number: number, photo: photo, original: original, view: view, isRow: isRow) }
    var canHold: Bool { isOn && hold == nil && !isFilm && !isRow && photo != nil }

    /// How long the last change of photo took, in seconds since it was opened in the browser.
    struct Timing { var ahead = false, arrived = 0.0, drawn = 0.0, onTV: Double?, sharp: Double? }
    @Published private(set) var timing: Timing?

    /// Sends a picture to the TV, and returns when that was on this Mac's clock.
    var show: (CVPixelBuffer, CGImagePropertyOrientation, _ isNew: Bool) -> Double = { _, _, _ in 0 }
    /// Covers the TV with a picture, as a JPEG file. A better copy may follow under the same `id`.
    var still: (_ id: UInt32, _ copy: Data) -> Void = { _, _ in }
    /// Takes that away once the TV has reached what `show` sent at `time`.
    var uncover: (_ time: Double) -> Void = { _ in }
    /// On the iPhone, the app's own photos can be held too. Nothing here goes to the TV then.
    var otherHold: (isOn: () -> Bool, letGo: () -> Void)?
    private var isHeldElsewhere: Bool { otherHold?.isOn() == true }
    /// Whether anyone sees what is sent.
    var hasTV: () -> Bool = { true }
    /// Whether a TV gains from pictures larger than 1080p.
    var drawsLarge: () -> Bool = { false }
    /// How long a picture must stay before the video below it follows, in steps of 50 ms. Making that holds up the next picture.
    var rests = 0
    /// Called before the first picture of a video, and again when photos are back.
    var prepare: (_ film: Bool) -> Void = { _ in }
    var sound: FilmPlayer.Sound = { _, _, _ in }
    /// Whether a TV plays the sound of videos, so that the browser should not.
    var playsOnTV: () -> Bool = { false }

    #if os(iOS)
    /// What the extension in Safari reports about itself.
    var noted: (String) -> Void = { _ in }
    #endif

    private(set) var isOn = false
    private var link: PhotoLink?
    private var number = 0, step = 0, decoding = 0
    private var idleSince: Date?, lastHeard = Date.distantPast, lastFilm = Date.distantPast, filmNumber = 0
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
    func stop() { isOn = false; hold = nil; forget() }

    /// Keeps the open photo on the TV, or lets go and shows what is open now.
    func setHold(_ on: Bool) {
        if on {
            guard canHold else { return }
            film?.stop(); film = nil // one that has not begun yet
            hold = shown
        } else if hold != nil {
            hold = nil; timing = nil
            // An open video takes over by itself in a moment. Until then the TV keeps what it has.
            if filmNumber != number || Date().timeIntervalSince(lastFilm) > 2 { draw() }
        }
    }

    /// Shows what is open again, after something else was on the TV.
    func again() { if isOn { draw() } }

    /// What is open has changed.
    private func changed() { if hold == nil { draw() } }

    /// Called every second. Goes black if the browser went away without saying so.
    func check() {
        let heard = Date().timeIntervalSince(lastHeard) < 8
        if heard != isLinked { isLinked = heard }
        if !heard, number != 0, isOn { clear() }
        if film != nil, Date().timeIntervalSince(lastFilm) > 5 { endFilm(); changed() }
        if isOn, !isFilm, !isDrawing, !isLarge, drawsLarge() { draw() } // a TV that gains from it has joined since
    }

    private func receive(_ message: PhotoLink.Message, _ new: Int) -> String {
        lastHeard = Date()
        if case .beat(let version, let isChromium) = message {
            let old: Outdated? = version == BrowserExtension.version ? nil : isChromium ? .chromium : .firefox
            if old != outdated { outdated = old }
        }
        #if os(iOS)
        if case .note(let text) = message { noted(text); return "ok" }
        #endif
        if case .hold(let on) = message {
            if on == false, isHeldElsewhere { otherHold?.letGo() } else if let on { setHold(on) }
            return isHeld || isHeldElsewhere ? "held" : canHold && hasTV() ? "free" : "none"
        }
        guard isOn else { return "off" }
        switch message {
        case .beat:
            // Looking at Google Photos, but not at one photo. A single one may be left over from just before a photo was opened.
            if new == 0, number != 0 {
                if let idleSince { if Date().timeIntervalSince(idleSince) > 3 { clear() } } else { idleSince = Date() }
            } else if new != 0 {
                idleSince = nil
                if new != number { return "resend" }
            }
        case .clear:
            if new >= number { clear() }
        case .photo(let data, let newStep, let ahead, let row):
            // Never let an older photo, or a rougher copy of this one, replace what is showing.
            guard new > number || (new == number && newStep > step) else { return "old" }
            if new > number {
                endFilm(); original = nil; view = nil
                opened = Double(new) / 1000; sent = [:]
                if row != isRow { isRow = row }
                timing = row || isHeld ? nil : Timing(ahead: ahead, arrived: Date().timeIntervalSince1970 - opened)
            }
            number = new; step = newStep; idleSince = nil
            decode(data, whole: newStep == 3)
        case .view(let part):
            guard new == number else { return "old" }
            view = part
            changed()
        case .film(let now):
            guard new >= number else { return "old" }
            if new > number { number = new; step = 0; original = nil; view = nil; isRow = false }
            lastFilm = Date(); filmNumber = new
            if isHeld || isHeldElsewhere { return "quiet" }
            if film?.isSame(now) != true {
                film?.stop()
                var isFirst = true
                film = FilmPlayer(now, show: { [weak self] picture, orientation in
                    guard let self, self.isOn else { return }
                    let starts = isFirst
                    if isFirst { isFirst = false; self.isFilm = true; self.prepare(true) }
                    let time = self.show(picture, orientation, false)
                    if starts { self.uncover(time) }
                }, sound: sound)
            }
            film?.follow(now)
            return playsOnTV() ? "sound" : "quiet"
        case .filmEnd:
            if new == number { lastFilm = .distantPast; endFilm(); changed() }
        case .bytes(let data, let from): film?.bytes.deliver(data, from: from)
        case .want, .hold: break
        #if os(iOS)
        case .note: break
        #endif
        }
        return "ok"
    }

    private func endFilm() {
        guard film != nil else { return }
        film?.stop(); film = nil
        if isFilm { isFilm = false; prepare(false) }
    }

    private func forget() { isRow = false; idleSince = nil; number = 0; step = 0; decoding += 1; photo = nil; original = nil; view = nil; endFilm() }
    private func clear() { forget(); changed() }

    private func decode(_ data: Data, whole: Bool) {
        decoding += 1
        let id = decoding
        Task {
            let photo = await Task.detached(priority: .userInitiated) {
                CGImageSourceCreateWithData(data as CFData, nil).flatMap { whole ? PhotoRenderer.loadWhole($0) : PhotoRenderer.load($0) }
            }.value
            guard id == decoding, let photo else { return } // unreadable: keep what is showing
            if whole { original = photo } else { self.photo = photo }
            if hold?.number == number { // a better copy of the held one
                if whole { hold?.original = photo } else { hold?.photo = photo }
                draw()
            } else { changed() }
        }
    }

    private var isDrawing = false, isStale = false, isLarge = false // whether the latest picture went out in 4K too
    private var opened = 0.0, sent: [UInt32: (time: Double, step: Int)] = [:], pictures: UInt32 = 0 // when, in seconds since 1970

    /// What a TV says about a picture: after how many milliseconds it was up.
    func report(_ report: [String: Double]) {
        guard let id = report["id"].flatMap({ UInt32(exactly: $0) }), let sent = sent[id], timing != nil else { return }
        guard let still = report["still"] else { return }
        if timing?.onTV == nil { timing?.onTV = sent.time - opened + still / 1000 }
        if sent.step > 1, timing?.sharp == nil { timing?.sharp = sent.time - opened + still / 1000 }
    }

    /// Draws the latest state. While zooming, changes that arrive during a drawing are drawn together after it.
    private func draw() {
        isStale = true
        guard !isDrawing else { return }
        isDrawing = true
        Task {
            while isStale {
                isStale = false
                await drawOnce(quickly: shown.view != nil, isNew: true)
                if shown.view != nil, !isStale { // once it rests, draw it properly
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    if !isStale { await drawOnce(quickly: false, isNew: false) }
                }
            }
            isDrawing = false
        }
    }

    private func drawOnce(quickly: Bool, isNew: Bool) async {
        guard isOn, !isFilm else { return }
        let now = shown, part = now.view, picture = part == nil ? now.photo : now.original ?? now.photo
        pictures += 1
        let id = pictures, step = step
        if let copy = await Task.detached(priority: .userInitiated, operation: { PhotoRenderer.still(picture, part: part, quickly: quickly) }).value {
            guard isOn, !isFilm else { return }
            still(id, copy); isLarge = false
            let now = Date().timeIntervalSince1970
            if sent.isEmpty, picture != nil { timing?.drawn = now - opened - (timing?.arrived ?? 0) }
            sent[id] = (now, step)
            if sent.count > 50 { sent = [id: (now, step)] }
            if isStale { return } // already something newer to draw
        }
        if !quickly, drawsLarge(), let copy = await Task.detached(priority: .userInitiated, operation: { PhotoRenderer.still(picture, part: part, large: true) }).value {
            guard isOn, !isFilm else { return }
            still(id, copy); isLarge = true
            if isStale { return }
        }
        if rests > 0 {
            if quickly { return }
            for _ in 0..<rests { try? await Task.sleep(nanoseconds: 50_000_000); if isStale { return } }
        }
        // The projector app shows the video. Everywhere else it plays below the picture, out of sight.
        let frame = await Task.detached(priority: .userInitiated) { PhotoRenderer.compose(picture, part: part, quickly: quickly) }.value
        guard let frame, isOn, !isFilm else { return }
        _ = show(frame.buffer, .up, isNew && part == nil)
    }
}

#if os(iOS)
enum BrowserExtension { static let version: String? = nil } // it comes with the app, so it is never older
#else
/// The browsers that can run the extension, and how it gets into them.
enum BrowserExtension {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Castaway Extension", isDirectory: true)
    /// The browsers on this Mac that are built on Firefox, which all carry this file.
    static var firefoxes: [URL] {
        NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://photos.google.com")!)
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("Contents/Resources/omni.ja").path) }
    }

    static let version = Bundle.main.url(forResource: "manifest", withExtension: "json", subdirectory: "extension")
        .flatMap { try? JSONSerialization.jsonObject(with: Data(contentsOf: $0)) as? [String: Any] }?["version"] as? String

    /// Opens the add-on file in a browser built on Firefox, which asks whether to add it.
    static func add(to browser: URL) throws {
        guard let file = Bundle.main.url(forResource: "photos", withExtension: "xpi") else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent("photos.xpi")
        try Data(contentsOf: file).write(to: copy)
        NSWorkspace.shared.open([copy], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Browsers built on Chromium load the extension from a folder.
    static func saveForChromium() throws {
        guard let inside = Bundle.main.url(forResource: "extension", withExtension: nil) else { throw CocoaError(.fileNoSuchFile) }
        for name in try FileManager.default.subpathsOfDirectory(atPath: inside.path) where !(name as NSString).pathExtension.isEmpty {
            let copy = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contentsOf: inside.appendingPathComponent(name)).write(to: copy)
        }
    }

    /// Keeps a copy that was saved earlier in step with this version of the app.
    static func refresh() { if FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path) { try? saveForChromium() } }
}
#endif
