import AVFoundation
import CoreMedia
import SwiftUI
import VideoToolbox

/// Shows the photo that is open in Google Photos in Safari, while this app is in the background.
/// A test: it writes down what iOS allows.
@MainActor
final class SafariShow: ObservableObject {
    @Published private(set) var isOn = false
    @Published private(set) var isLinked = false
    /// Whether Safari has had someone's photos open. Without a sign-in, Google shows an advertisement without a way to sign in.
    @Published private(set) var isSignedIn = Shared.defaults.bool(forKey: "googleSignedIn") {
        didSet { if isSignedIn != oldValue { Shared.defaults.set(isSignedIn, forKey: "googleSignedIn") } }
    }
    let notes = TestNotes()
    private let show: PhotoShow
    private var photos: PhotoFollower?
    private var silence: AVAudioPlayer?, timer: Timer?, watcher: NSObjectProtocol?
    private var lastTick = Date(), lastState = "", lastProbe = Date.distantPast, started = Date()

    init(_ show: PhotoShow) { self.show = show }

    func start() {
        guard !isOn else { return }
        isOn = true; started = Date(); lastTick = Date(); lastState = ""; lastProbe = .distantPast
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
        isOn = false; isLinked = false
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
        photos.show = { [weak self, weak photos] picture, orientation, isNew in
            let time = CMClockGetTime(CMClockGetHostTimeClock())
            self?.show.video?.capture(picture, orientation: orientation, time: time, now: photos?.isFilm == false, whole: isNew)
            return time.seconds
        }
        photos.still = { [weak self] id, copy, time in
            guard let show = self?.show, let server = show.server, let video = show.video else { return }
            server.sendStill(copy, id: id, time: time.flatMap(video.streamTime) ?? .infinity)
        }
        photos.prepare = { [weak self] film in
            self?.show.video?.setQuality(film ? .smooth : .sharp)
            self?.notes.add(film ? "A video plays" : "The video ended")
        }
        photos.playsOnTV = { [weak self] in (self?.show.server?.viewerCount ?? 0) > 0 }
        if let server = show.server, let video = show.video {
            photos.sound = { samples, rate, time in if server.viewerCount > 0, let time = video.streamTime(time) { server.sendAudio(samples, rate: rate, time: time) } }
        }
        photos.noted = { [weak self] text in
            self?.notes.add(text)
            // The extension only describes pages of the photos themselves. Google sends people who are not signed in elsewhere.
            if text.contains("address /"), !text.contains("address /login") { self?.isSignedIn = true }
        }
        show.onReport = { [weak self, weak photos] report in
            photos?.report(report)
            if let still = report["still"] { self?.notes.add("TV: small copy up in \(Int(still)) ms, \(Self.state)") }
            if let sharp = report["sharp"] {
                let wait = Int((self?.show.video?.keyWait ?? 0) * 1000)
                self?.notes.add("TV: sharp in \(Int(sharp)) ms, of which \(wait) ms compressing, \(Int(report["behind"] ?? 0)) ms behind, \(Self.state)")
            }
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

    private static var state: String {
        UIApplication.shared.applicationState == .active ? "in front" : UIApplication.shared.isProtectedDataAvailable ? "in the background" : "locked"
    }

    private func tick() {
        photos?.check()
        if let linked = photos?.isLinked, linked != isLinked { isLinked = linked; notes.add(linked ? "Safari is talking to the app" : "Safari went quiet") }
        show.wake()
        let gap = Date().timeIntervalSince(lastTick)
        if gap > 4 { notes.add("iOS held the app for \(Int(gap)) s") }
        lastTick = Date()
        let state = "\(Self.state), \(show.viewers) TV\(show.viewers == 1 ? "" : "s")"
        guard state != lastState || Date().timeIntervalSince(lastProbe) > 60 else { return }
        lastState = state; lastProbe = Date()
        let after = Int(Date().timeIntervalSince(started))
        Task {
            let result = await EncoderCheck.run()
            notes.add("After \(after / 60) min \(after % 60) s: \(state), 4K video \(result)")
        }
    }
}

/// Whether iOS lets the app compress video right now.
enum EncoderCheck {
    static func run() async -> String {
        let hardware = await attempt(software: false)
        return hardware.hasPrefix("works") ? hardware : "\(hardware); in software \(await attempt(software: true))"
    }

    private static func attempt(software: Bool) async -> String {
        await withCheckedContinuation { done in
            let once = Once(done)
            DispatchQueue.global().async { once.finish(encode(software: software)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) { once.finish("hangs") }
        }
    }

    private static func encode(software: Bool) -> String {
        guard let frame = PhotoRenderer.compose(nil) else { return "has no memory" }
        var wish: CFDictionary?
        if software {
            guard #available(iOS 17.4, *) else { return "needs iOS 17.4" }
            wish = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: false] as CFDictionary
        }
        var session: VTCompressionSession?
        let from = Date()
        let made = VTCompressionSessionCreate(allocator: nil, width: 3840, height: 2160, codecType: kCMVideoCodecType_H264, encoderSpecification: wish,
                                              imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        guard made == noErr, let session else { return "cannot start (\(made))" }
        defer { VTCompressionSessionInvalidate(session) }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        let result = Result()
        let given = VTCompressionSessionEncodeFrame(session, imageBuffer: frame.buffer, presentationTimeStamp: .zero, duration: .invalid,
                                                    frameProperties: nil, infoFlagsOut: nil) { status, _, sample in result.set(status == noErr && sample == nil ? -1 : status) }
        guard given == noErr else { return "is refused (\(given))" }
        let finished = VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        guard finished == noErr, result.value == noErr else { return "fails (\(finished), \(result.value.map(String.init) ?? "no answer"))" }
        return "works (\(Int(Date().timeIntervalSince(from) * 1000)) ms)"
    }

    private final class Result: @unchecked Sendable {
        private let lock = NSLock(); private var status: OSStatus?
        func set(_ new: OSStatus) { lock.lock(); status = new; lock.unlock() }
        var value: OSStatus? { lock.lock(); defer { lock.unlock() }; return status }
    }
    private final class Once: @unchecked Sendable {
        private let lock = NSLock(); private var done: CheckedContinuation<String, Never>?
        init(_ done: CheckedContinuation<String, Never>) { self.done = done }
        func finish(_ text: String) { lock.lock(); let one = done; done = nil; lock.unlock(); one?.resume(returning: text) }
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
    // The usual address would open the Google Photos app instead of Safari.
    private static let photos = "x-safari-https://photos.google.com/"
    /// Goes on to the photos by itself, at once if someone is signed in already.
    private static let signIn = "x-safari-https://accounts.google.com/ServiceLogin?continue=https%3A%2F%2Fphotos.google.com%2F"
    private func open(_ address: String) { UIApplication.shared.open(URL(string: address)!) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Google Photos in Safari (test)").font(.headline)
            Text("Open a photo in Safari, and only that photo goes to your TV.")
            Toggle("Show photos I open in Safari", isOn: Binding(get: { safari.isOn }, set: { $0 ? safari.start() : safari.stop() }))
            if safari.isOn {
                if safari.isLinked { Label("Safari is connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                Button { open(safari.isSignedIn ? Self.photos : Self.signIn) } label: {
                    Text("Open Google Photos in Safari").font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 50).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            if safari.isOn, safari.isSignedIn { Button("Google asks you to get the app? Sign in again") { open(Self.signIn) }.font(.footnote) }
            Text("The first time: Settings > Apps > Safari > Extensions > Castaway. Turn it on and allow all its websites.").font(.footnote).foregroundStyle(.secondary)
            NotesView(notes: safari.notes)
        }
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
