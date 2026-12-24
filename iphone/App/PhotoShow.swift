import CoreMedia
import PhotosUI
import SwiftUI

/// Serves the TV while the app is open, and shows whichever photo is on the phone, as far as it is zoomed in.
@MainActor
final class PhotoShow: ObservableObject {
    enum Source: Sendable {
        case chosen(PhotosPickerItem), file(URL) // files are for tests
        func data() async -> Data? {
            switch self {
            case .chosen(let item): return try? await item.loadTransferable(type: Data.self)
            case .file(let url): return try? Data(contentsOf: url)
            }
        }
    }
    struct Loaded: Sendable { let picture: Picture, small: Data, full: Data, width: Int, height: Int, took: String }

    @Published private(set) var isOn = false
    @Published private(set) var count = 0
    @Published var index = 0 { didSet { if index != oldValue { pass(index) } } }
    private var at = 0, step = 1 // the photo on the TV, which changes halfway through a swipe, and in which direction they go
    @Published private(set) var loaded: [Int: Loaded] = [:]
    @Published private(set) var failed: Set<Int> = []
    @Published private(set) var problem: String?
    @Published private(set) var viewers = 0

    private var sources: [Source] = []
    private var loading: [Int: Task<Void, Never>] = [:]
    private var part: CGRect?, whole: Picture?, isLoadingWhole = false // for zooming in
    private(set) var server: StreamServer?, video: VideoPipeline?
    var onReport: ([String: Double]) -> Void = { _ in } // what a TV says
    let notes = TestNotes()
    /// Why the TV shows nothing, or no videos, if that is so.
    @Published private(set) var trouble: String?
    /// Whether a projector runs our app from before version 3, which cannot show photos any more.
    @Published private(set) var hasOldApp = false
    private var noted = "", wasLarge = false
    private var showID = 0, attempts = 0, port: UInt16 = 0

    func start(_ new: [Source]) {
        reset()
        sources = new; count = new.count; isOn = true
        UIApplication.shared.isIdleTimerDisabled = true
        wake()
        if let server { UsualTV.open(port: port, server: server) }
        showCurrent()
    }

    func end() {
        reset()
        isOn = false
        draw() // black
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func reset() {
        showID += 1
        loading.values.forEach { $0.cancel() }
        loading = [:]; loaded = [:]; failed = []; sources = []; part = nil; whole = nil; count = 0; index = 0; at = 0; step = 1
        changed = .distantPast; before = .distantPast
    }

    /// Photo `i` now covers most of the phone's screen.
    func pass(_ i: Int) {
        guard isOn, i != at, i >= 0, i < count else { return }
        step = i < at ? -1 : 1; at = i; part = nil; whole = nil
        before = changed; changed = Date()
        showCurrent()
    }

    // MARK: Holding

    private var isHeld = false
    /// Whether the TV keeps its photo, whatever is opened here or in Safari.
    @Published private(set) var isHolding = false
    /// Google Photos in Safari has a hold of its own.
    var safariHolds: () -> Bool = { false }, letGoSafari: () -> Void = {}
    var showSafari: () -> Bool = { false } // false if Safari is not followed
    private var holds: Bool { isHeld || safariHolds() }
    var holdsOwn: Bool { isHeld }

    func hold() {
        guard isOn, loaded[at] != nil, viewers > 0, !holds else { return }
        isHeld = true; isHolding = true
        notes.add("Held on the TV")
    }

    /// The TV shows what is open now.
    func letGo() {
        isHeld = false; letGoSafari(); isHolding = false
        changed = .distantPast; before = .distantPast // the swipes meanwhile say nothing about how fast this one is
        notes.add("Let go")
        if isInFront || !showSafari() { draw() }
    }

    /// Whether these photos are what the phone shows, so that Safari's stay off the TV.
    var isInFront: Bool { isOn && UIApplication.shared.applicationState == .active }
    /// Back from Safari, whose photo may be on the TV.
    func resume() { wake(); if isOn { showCurrent() } }

    // MARK: Serving

    /// iOS pauses the app in the background, so the server stops there and comes back here. Also called every second.
    func wake() {
        if let server {
            if viewers != server.viewerCount { viewers = server.viewerCount }
            watch()
            if isHolding != holds { isHolding = holds }
            if hasOldApp != server.hasOldApp { hasOldApp = server.hasOldApp; if hasOldApp { notes.add("A projector has the old Castaway app") } }
            if wasLarge != server.drawsLarge { wasLarge = server.drawsLarge; if wasLarge, isOn { draw() } } // a TV that draws in 4K joined
            return
        }
        do {
            guard let page = Bundle.main.url(forResource: "tv", withExtension: "html") else { throw CocoaError(.fileNoSuchFile) }
            // Castaway on a Mac has the same page, so this one says where it comes from.
            let words = try String(contentsOf: page, encoding: .utf8).replacingOccurrences(of: "'your device'", with: "'your iPhone'")
            let server = StreamServer(page: Data(words.utf8), code: Shared.code, maxBacklog: 16_000_000)
            // A TV knows only the usual port, which may take a moment to be free again.
            attempts += 1
            guard let port = try? server.start(first: Shared.usualPort, tries: attempts < 4 ? 1 : 10) else {
                if attempts >= 4 { problem = "Could not start on this network. Close Castaway and open it again." }
                return
            }
            let video = VideoPipeline(server: server, quality: .sharp, framed: true)
            server.onReport = { [weak self] report in Task { @MainActor in self?.heard(report) } }
            server.onNeedsKeyFrame = { [weak video] in video?.requestKeyFrame() }
            self.server = server; self.video = video; self.port = port
            Shared.port = Int(port); attempts = 0; problem = nil
            if isOn { showCurrent() }
        } catch { problem = "Castaway is damaged. Install it again. (\(error.localizedDescription))" }
    }

    private func heard(_ report: [String: Double]) {
        onReport(report)
        let tv = report["lg"] == nil ? "Browser" : "LG", place = SafariShow.state
        if let still = report["still"] {
            if trouble?.hasPrefix("The TV") == true { trouble = nil } // photos need no video
            let swipe = report["id"].flatMap { UInt32(exactly: $0) }.flatMap { sent.removeValue(forKey: $0) }.flatMap { $0 == .distantPast ? nil : $0 } // the first one came without a swipe
            notes.add("\(tv): photo up in \(Int(still)) ms\(swipe.map { ", \(Self.ms($0, Date())) ms after the swipe" } ?? ""), \(place)")
        }
        if let hidden = report["hidden"] {
            let behind = "Another page is in front on the TV. Close the TV's browser, then tap Open again."
            if hidden == 1 { trouble = behind } else if trouble == behind { trouble = nil }
            notes.add("\(tv): Castaway's page is \(hidden == 1 ? "behind another one" : "in front")")
        }
        if let label = report["label"] { notes.add("\(tv): took the video under another label (\(Int(label)))") }
        if let refused = report["refused"] { trouble = "The TV refuses the video."; notes.add("\(tv): refuses the video labelled \(String(Int(refused), radix: 16))") }
        if let broken = report["broken"] { trouble = "The TV could not play the video."; notes.add("\(tv): could not play the video (\(Int(broken)))") }
    }

    /// Writes down what changed about the stream.
    private func watch() {
        guard let video else { return }
        let error = video.error, now = "\(viewers) TV\(viewers == 1 ? "" : "s"), port \(port), video \(video.label)\(error == 0 ? "" : ", encoder error \(error)")"
        if now != noted { noted = now; notes.add(now) }
        let failing = "This iPhone could not compress the picture (\(error))."
        if error != 0 { if trouble != failing { trouble = failing } }
        else if viewers == 0 || trouble?.hasPrefix("This iPhone") == true { if trouble != nil { trouble = nil } }
    }

    func sleep() {
        video?.stop(); server?.stop()
        video = nil; server = nil; viewers = 0; attempts = 0
        isHeld = false; isHolding = false; hasOldApp = false // nothing keeps it for a TV that comes back
    }

    /// The address on the TV ends in a new code.
    func restart() { sleep(); wake() }

    // MARK: Loading

    private func showCurrent() {
        guard isOn, count > 0 else { return }
        // Keep the photos on either side ready, more of them in the direction of the swipes, and let go of the rest.
        let near = [0, 1, 2, -1, 3, 4, -2].map { at + $0 * step }.filter { $0 >= 0 && $0 < count }
        for (i, task) in loading where !near.contains(i) { task.cancel(); loading[i] = nil }
        for i in loaded.keys where !near.contains(i) { loaded[i] = nil }
        near.forEach(load)
        if loaded[at] != nil { draw() }
    }

    private nonisolated static func open(_ source: Source) async -> CGImageSource? {
        await source.data().flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
    }

    /// The photo for the phone's screen, and as files for the TV.
    fileprivate nonisolated static func make(_ data: Data) -> Loaded? {
        let from = Date()
        guard let image = CGImageSourceCreateWithData(data as CFData, nil), let picture = PhotoRenderer.load(image) else { return nil }
        let opened = Date()
        guard let small = PhotoRenderer.still(picture, small: true), let full = PhotoRenderer.still(picture) else { return nil }
        let facts = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
        return Loaded(picture: picture, small: small, full: full, width: facts?[kCGImagePropertyPixelWidth] as? Int ?? 0, height: facts?[kCGImagePropertyPixelHeight] as? Int ?? 0,
                      took: "opened in \(Self.ms(from, opened)) ms, made ready for the TV in \(Self.ms(opened, Date())) ms, \(full.count / 1000) kB and \(small.count / 1000) kB")
    }
    private nonisolated static func ms(_ from: Date, _ to: Date) -> Int { Int(to.timeIntervalSince(from) * 1000) }

    private func load(_ i: Int) {
        guard loaded[i] == nil, loading[i] == nil, !failed.contains(i) else { return }
        let source = sources[i], show = showID, from = Date()
        loading[i] = Task {
            let data = await source.data()
            guard show == showID, !Task.isCancelled else { return }
            let came = Date()
            var photo: Loaded?
            if let data { photo = i == at ? await Task.detached(priority: .userInitiated) { Self.make(data) }.value : await Preparer.shared.make(data) }
            guard show == showID, !Task.isCancelled else { return }
            loading[i] = nil
            if let photo {
                loaded[i] = photo
                notes.add("Photo \(i + 1): came in \(Self.ms(from, came)) ms (\((data?.count ?? 0) / 1000) kB), \(photo.took), after \(Self.ms(from, Date())) ms\(i == at ? ", while you waited" : "")")
            } else { failed.insert(i) }
            if i == at { draw() }
        }
    }

    /// Follows the fingers: `new` is the part of photo `i` on the phone's screen, in shares from its top left, or nil for all of it.
    func zoom(_ i: Int, to new: CGRect?) {
        guard isOn, i == at, new != part else { return }
        part = new
        draw()
        guard new != nil, whole == nil, !isLoadingWhole, sources.indices.contains(i) else { return }
        isLoadingWhole = true
        let source = sources[i], show = showID
        Task {
            // Up to 8000 pixels a side, so that even the largest photos fit in the phone's memory.
            let photo = await Task.detached(priority: .userInitiated) { () -> Picture? in
                guard let image = await Self.open(source) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(image, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: 8000] as [CFString: Any] as CFDictionary).map(Picture.init)
            }.value
            isLoadingWhole = false
            guard show == showID, i == at, part != nil, let photo else { return }
            whole = photo
            draw()
        }
    }

    // MARK: Drawing

    private static let firstID: UInt32 = 1_000_000 // PhotoFollower counts its pictures from 1
    private var isDrawing = false, isStale = false, pictures = PhotoShow.firstID, isSmall = false
    private var sent: [UInt32: Date] = [:], changed = Date.distantPast, before = Date.distantPast // when the photo changed, now and the time before

    private func send(_ copy: Data, again: Bool = false) {
        if !again { pictures += 1; if sent.count > 30 { sent = [:] }; sent[pictures] = changed }
        server?.sendStill(copy, id: pictures)
        video?.pause() // photos never become video
    }

    /// Sends the latest state to the TV. A whole photo is ready by then and goes at once, whatever is still being drawn.
    private func draw() {
        if holds { return }
        if isOn, part == nil, let photo = loaded[at] {
            isSmall = changed != .distantPast && changed.timeIntervalSince(before) < 0.4 // they fly past: a small one keeps up
            send(isSmall ? photo.small : photo.full)
        }
        isStale = true
        guard !isDrawing else { return }
        isDrawing = true
        Task {
            while isStale { isStale = false; await drawOnce() }
            isDrawing = false
        }
    }

    /// Whether nothing changes for a while.
    private func rests(_ steps: Int) async -> Bool {
        for _ in 0..<steps { try? await Task.sleep(nanoseconds: 30_000_000); if isStale { return false } }
        return true
    }

    private func drawOnce() async {
        let i = at, wasOn = isOn, part = part, photo = loaded[i], picture = part == nil ? photo?.picture : whole ?? photo?.picture
        guard server != nil, picture != nil || !isOn else { return } // still loading: keep the last one up
        func make(large: Bool = false, quickly: Bool = false) async -> Data? {
            await Task.detached(priority: .userInitiated) { PhotoRenderer.still(picture, part: part, large: large, quickly: quickly) }.value
        }
        if part != nil || !isOn {
            guard let copy = await make(quickly: part != nil), i == at, wasOn == isOn, (part == nil) == (self.part == nil) else { return }
            send(copy)
            if part != nil { // once it rests, draw it properly
                guard await rests(4), let copy = await make(), !isStale else { return }
                send(copy, again: true)
            }
        } else if isSmall, let photo {
            guard await rests(5) else { return }
            send(photo.full, again: true)
        }
        if server?.drawsLarge == true, isOn {
            guard await rests(3), let copy = await make(large: true), !isStale else { return }
            send(copy, again: true)
        }
    }
}

/// Makes the photos around the current one ready, one after the other, so that they don't fill the memory or slow the current one down.
private actor Preparer {
    static let shared = Preparer()
    func make(_ data: Data) -> PhotoShow.Loaded? { Task.isCancelled ? nil : PhotoShow.make(data) }
}

/// Full-screen photos. Swiping and zooming here changes the TV.
struct PhotoViewer: View {
    @ObservedObject var show: PhotoShow
    @ObservedObject var tvs: TVs
    @State private var details = true

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            TabView(selection: $show.index) {
                ForEach(0..<show.count, id: \.self) { i in
                    ZStack {
                        Color.black
                        if let photo = show.loaded[i] {
                            ZoomPhoto(image: photo.picture.image, isCurrent: i == show.index, tapped: { details.toggle() }) { show.zoom(i, to: $0) }
                        }
                        else if show.failed.contains(i) { Text("This photo could not be opened.").foregroundStyle(.white) }
                        else { ProgressView().tint(.white) }
                    }
                    .background(GeometryReader { page in // the TV follows as soon as a photo covers more than half of the screen
                        let middle = page.frame(in: .global).midX
                        Color.clear.onChange(of: middle > 0 && middle < page.size.width) { if $0 { show.pass(i) } }
                    })
                    .ignoresSafeArea().tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never)).ignoresSafeArea()
            if details || show.viewers == 0 { bar }
            else if show.isHolding { VStack { Spacer(); HoldButton(show: show) }.padding(.horizontal, 24).padding(.bottom, 12) }
        }
        .statusBarHidden(!details)
    }

    private var bar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    if let problem = show.problem { Text(problem).foregroundStyle(.red) }
                    else if show.viewers == 0 { Label("Not on a TV yet", systemImage: "tv.slash").font(.headline) }
                    else { Label(show.isHolding ? "Another photo is held on your TV" : "On your TV now", systemImage: show.isHolding ? "pin.fill" : "dot.radiowaves.left.and.right").font(.headline).foregroundStyle(show.isHolding ? .yellow : .red) }
                    if let photo = show.loaded[show.index] {
                        Text("\(show.index + 1) of \(show.count) · \(String(photo.width)) × \(String(photo.height))").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Done") { show.end() }.font(.headline)
            }
            if show.viewers == 0 { TVList(tvs: tvs) } else { HoldButton(show: show) }
        }
        .padding(16).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16)).padding(.horizontal, 12)
        .environment(\.colorScheme, .dark)
    }
}

/// Keeps the photo on the TV while you look for the next one, and lets go again.
struct HoldButton: View {
    @ObservedObject var show: PhotoShow

    var body: some View {
        Button { if show.isHolding { show.letGo() } else { show.hold() } } label: {
            Label(show.isHolding ? "Held on TV · Let go" : "Hold on TV", systemImage: show.isHolding ? "pin.slash.fill" : "pin.fill")
                .font(.headline).foregroundStyle(show.isHolding ? Color.black : Color.white)
                .frame(maxWidth: .infinity).frame(height: 50)
                .background(show.isHolding ? Color.yellow : Color.gray.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
        }
    }
}

/// A photo that zooms like in the Photos app and tells which part of it is in sight.
struct ZoomPhoto: UIViewRepresentable {
    let image: CGImage, isCurrent: Bool
    let tapped: () -> Void, moved: (CGRect?) -> Void

    func makeUIView(context: Context) -> ZoomView { ZoomView() }
    func updateUIView(_ view: ZoomView, context: Context) {
        view.tapped = tapped; view.moved = moved
        view.show(image)
        if !isCurrent, view.zoomScale != 1 { view.zoomScale = 1 }
    }
}

final class ZoomView: UIScrollView, UIScrollViewDelegate {
    var tapped: () -> Void = {}, moved: (CGRect?) -> Void = { _ in }
    private let picture = UIImageView()
    private var image: CGImage?, room = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        maximumZoomScale = 8
        showsVerticalScrollIndicator = false; showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        addSubview(picture)
        let once = UITapGestureRecognizer(target: self, action: #selector(tap)), twice = UITapGestureRecognizer(target: self, action: #selector(doubleTap))
        twice.numberOfTapsRequired = 2
        once.require(toFail: twice)
        addGestureRecognizer(once); addGestureRecognizer(twice)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ new: CGImage) {
        guard new !== image else { return }
        image = new; picture.image = UIImage(cgImage: new)
        room = .zero; setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if room != bounds.size, let image, bounds.width > 0, bounds.height > 0 { // new, or the phone was turned
            room = bounds.size
            zoomScale = 1
            let scale = min(room.width / CGFloat(image.width), room.height / CGFloat(image.height))
            picture.frame = CGRect(x: 0, y: 0, width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            contentSize = picture.frame.size
        }
        // Keeps it in the middle while it is smaller than the screen.
        let side = max(0, (bounds.width - contentSize.width) / 2), top = max(0, (bounds.height - contentSize.height) / 2)
        let inset = UIEdgeInsets(top: top, left: side, bottom: top, right: side)
        if contentInset != inset { contentInset = inset; if zoomScale == 1 { contentOffset = CGPoint(x: -side, y: -top) } }
    }

    func viewForZooming(in view: UIScrollView) -> UIView? { picture }
    func scrollViewDidScroll(_ view: UIScrollView) { tell() }
    func scrollViewDidZoom(_ view: UIScrollView) { tell() }

    private func tell() {
        guard picture.bounds.width > 0, picture.bounds.height > 0 else { return }
        guard zoomScale > 1.02 else { return moved(nil) }
        let seen = convert(bounds, to: picture).intersection(picture.bounds)
        guard !seen.isNull, seen.width > 0, seen.height > 0 else { return }
        moved(CGRect(x: seen.minX / picture.bounds.width, y: seen.minY / picture.bounds.height,
                     width: seen.width / picture.bounds.width, height: seen.height / picture.bounds.height))
    }

    @objc private func tap() { tapped() }
    @objc private func doubleTap(_ tap: UITapGestureRecognizer) {
        if zoomScale > 1 { return setZoomScale(1, animated: true) }
        let at = tap.location(in: picture), size = CGSize(width: bounds.width / 3, height: bounds.height / 3)
        zoom(to: CGRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
}
