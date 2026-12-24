import AVFoundation
import CoreMedia
import SafariServices
import SwiftUI

/// Shows the photo that is open in Google Photos in Safari, while this app is in the background.
@MainActor
final class SafariShow: ObservableObject {
    @Published private(set) var isOn = false
    @Published private(set) var isLinked = false
    /// What of Safari's is on the TV, such as "A photo", or nil.
    @Published private(set) var showing: String?
    /// Whether the extension is switched on in Settings, or nil if iOS does not say.
    @Published private(set) var isInstalled: Bool?
    let notes: TestNotes
    private let show: PhotoShow
    private var photos: PhotoFollower?
    private var silence: AVAudioPlayer?, timer: Timer?, watcher: NSObjectProtocol?
    private var lastTick = Date(), lastState = ""

    init(_ show: PhotoShow) { self.show = show; notes = show.notes }

    func start() {
        guard !isOn else { return }
        isOn = true; lastTick = Date(); lastState = ""
        notes.add("Started on iOS \(UIDevice.current.systemVersion)")
        stayAwake()
        let photos = photos ?? PhotoFollower()
        self.photos = photos
        show.wake()
        connect(photos)
        photos.start()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        guard isOn else { return }
        isOn = false; isLinked = false; showing = nil
        notes.add("Stopped")
        timer?.invalidate(); timer = nil
        photos?.stop()
        show.end()
        if let watcher { NotificationCenter.default.removeObserver(watcher); self.watcher = nil }
        silence?.stop(); silence = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// The same as the Mac app does with a photo from its browser.
    private func connect(_ photos: PhotoFollower) {
        photos.rests = 6
        photos.hasTV = { [weak self] in (self?.show.viewers ?? 0) > 0 }
        photos.otherHold = (isOn: { [weak self] in self?.show.holdsOwn == true }, letGo: { [weak self] in self?.show.letGo() })
        show.safariHolds = { [weak photos] in photos?.isHeld == true }
        show.letGoSafari = { [weak photos] in photos?.setHold(false) }
        show.showSafari = { [weak photos] in
            guard let photos, photos.isOn else { return false }
            photos.again()
            return true
        }
        photos.show = { [weak self, weak photos] picture, orientation, isNew in
            let time = CMClockGetTime(CMClockGetHostTimeClock())
            guard let self, !self.show.isInFront, !self.show.holdsOwn else { return time.seconds }
            self.show.video?.capture(picture, orientation: orientation, time: time, now: photos?.isFilm == false, whole: isNew)
            return time.seconds
        }
        photos.still = { [weak self] id, copy in
            guard let show = self?.show, !show.isInFront, !show.holdsOwn else { return }
            show.server?.sendStill(copy, id: id)
        }
        photos.uncover = { [weak self] time in
            guard let show = self?.show, !show.isInFront, !show.holdsOwn else { return }
            show.server?.showVideo(from: show.video?.streamTime(time) ?? .infinity)
        }
        photos.drawsLarge = { [weak self] in self?.show.server?.drawsLarge == true }
        photos.prepare = { [weak self] film in
            self?.show.video?.setQuality(film ? .smooth : .sharp)
            self?.notes.add(film ? "A video plays" : "The video ended")
        }
        photos.playsOnTV = { [weak self] in (self?.show.server?.viewerCount ?? 0) > 0 }
        if let server = show.server, let video = show.video {
            photos.sound = { samples, rate, time in if server.viewerCount > 0, let time = video.streamTime(time) { server.sendAudio(samples, rate: rate, time: time) } }
        }
        photos.noted = { [weak self] in self?.notes.add($0) }
        show.onReport = { [weak photos] report in
            photos?.report(report)
        }
    }

    // MARK: The extension

    private static let link = (Bundle.main.bundleIdentifier ?? "") + ".SafariLink"

    func checkExtension() {
        guard #available(iOS 26.2, *) else { return }
        SFSafariExtensionManager.getStateOfExtension(withIdentifier: Self.link) { [weak self] state, error in
            let isOn = state?.isEnabled, problem = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.isInstalled != isOn || self.extensionProblem != problem else { return }
                self.isInstalled = isOn; self.extensionProblem = problem
                self.notes.add("The Safari extension is \(isOn.map { $0 ? "on" : "off" } ?? "unknown: \(problem ?? "no answer")")")
            }
        }
    }
    private var extensionProblem: String?

    /// Its own page in Settings, or, on older versions of iOS, nothing.
    func openExtensionSettings() {
        guard #available(iOS 26.2, *) else { return }
        SFSafariSettings.openExtensionsSettings(forIdentifiers: [Self.link]) { [weak self] error in
            if let error { self?.notes.add("Settings did not open: \(error.localizedDescription)") }
        }
    }

    // MARK: Staying awake

    /// iOS lets an app that plays sound run in the background, so this plays silence, along with whatever else is playing.
    private func stayAwake() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try silence ?? AVAudioPlayer(data: Self.quiet)
            player.numberOfLoops = -1
            silence = player
            if !player.play() { notes.add("Silence did not start") }
        } catch { notes.add("Silence failed: \(error.localizedDescription)") }
        guard watcher == nil else { return }
        watcher = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let ended = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.ended.rawValue
            MainActor.assumeIsolated {
                self?.notes.add(ended ? "Sound may go on" : "Another app took over the sound")
                if ended, self?.isOn == true { self?.stayAwake() }
            }
        }
    }

    /// One second of silence as a WAV file.
    private static let quiet: Data = {
        func little<T: FixedWidthInteger>(_ n: T) -> Data { withUnsafeBytes(of: n.littleEndian) { Data($0) } }
        let size = UInt32(16_000)
        var file = Data("RIFF".utf8) + little(size + 36) + Data("WAVEfmt ".utf8) + little(UInt32(16))
        file += little(UInt16(1)) + little(UInt16(1)) + little(UInt32(8000)) + little(UInt32(16_000)) + little(UInt16(2)) + little(UInt16(16))
        return file + Data("data".utf8) + little(size) + Data(count: Int(size))
    }()

    // MARK: Watching itself

    static var state: String {
        UIApplication.shared.applicationState == .active ? "in front" : UIApplication.shared.isProtectedDataAvailable ? "in the background" : "locked"
    }

    private func tick() {
        photos?.check()
        if let linked = photos?.isLinked, linked != isLinked { isLinked = linked; notes.add(linked ? "Safari is talking to the app" : "Safari went quiet") }
        show.wake()
        let gap = Date().timeIntervalSince(lastTick)
        if gap > 4 { notes.add("iOS held the app for \(Int(gap)) s") }
        lastTick = Date()
        let now = photos.flatMap { $0.isFilm ? "A video" : $0.shown.photo == nil || $0.shown.isRow ? nil : "A photo" }
        if now != showing { showing = now }
        if Self.state != lastState { lastState = Self.state; notes.add("Castaway is \(lastState)") }
    }
}

/// What happened, kept in a file in case iOS closes the app. No photos, names or addresses.
@MainActor
final class TestNotes: ObservableObject {
    @Published private(set) var lines: [String]
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("notes.txt")

    init() {
        lines = (try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        if !lines.isEmpty { add("Castaway was opened") }
    }
    func add(_ text: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        lines.append("\(time) \(text.replacingOccurrences(of: "\n", with: " | "))")
        if lines.count > 600 { lines.removeFirst(lines.count - 600) }
        try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    }
    func clear() { lines = []; try? FileManager.default.removeItem(at: file) }
}

struct SafariSection: View {
    @ObservedObject var safari: SafariShow
    @State private var refused = false

    /// The usual address would open the Google Photos app, or whichever browser is the usual one. The extension works only in Safari.
    /// Google's sign-in may go on to the photos by itself, but iOS can then open their app, so that is a step of its own.
    private func open(_ address: String, _ what: String) {
        UIApplication.shared.open(URL(string: "x-safari-https://" + address)!) { worked in
            refused = !worked
            safari.notes.add("Opening \(what) in Safari: \(worked ? "yes" : "iOS refused")")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Google Photos").font(.headline)
            Text("Open a photo in Safari, and only that photo goes to your TV. Leave Castaway open in the background.")
            Toggle("Show photos I open in Safari", isOn: Binding(get: { safari.isOn }, set: { Shared.followsSafari = $0; if $0 { safari.start() } else { safari.stop() } }))
            if safari.isOn {
                if !safari.isLinked { setup }
                if safari.isLinked { Label("Safari is connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                Button { open("photos.google.com/", "the photos") } label: {
                    Text("Open Google Photos in Safari").font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 50).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            if safari.isOn {
                if refused { Text("iOS did not open Safari. Open Safari yourself and type photos.google.com.").foregroundStyle(.red) }
                Button { open("accounts.google.com/ServiceLogin", "the sign-in") } label: {
                    Text("Google shows no photos? Sign in first, then tap the button again").font(.footnote)
                        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// What to do until the extension has been heard from.
    private var setup: some View {
        VStack(alignment: .leading, spacing: 8) {
            if safari.isInstalled == false {
                Text("Castaway is switched off in Safari").font(.headline)
                Text("Turn on **Allow Extension**, and set **All Websites** to **Allow**.")
            } else {
                Text("Safari hasn't reached Castaway yet").font(.headline)
                Text("1. In Settings > Apps > Safari > Extensions > Castaway, turn it on and set **All Websites** to **Allow**.")
                Text("2. Open photos.google.com in Safari, not in the Google Photos app or a private tab, and reload the page once.")
                Text("3. Still nothing? In Safari, tap the button at the left of the address bar, then **Castaway**. It says what is missing.")
            }
            if #available(iOS 26.2, *) { Button("Open Castaway's Safari settings") { safari.openExtensionSettings() }.buttonStyle(.bordered) }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct NotesView: View {
    @ObservedObject var notes: TestNotes
    @State private var copied = false

    var body: some View {
        DisclosureGroup("Test notes (\(notes.lines.count))") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button(copied ? "Copied" : "Copy") { UIPasteboard.general.string = notes.lines.joined(separator: "\n"); copied = true }
                    Spacer()
                    Button("Clear", role: .destructive) { notes.clear(); copied = false }
                }
                Text(verbatim: notes.lines.suffix(40).joined(separator: "\n")).font(.caption.monospaced())
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        }
    }
}
