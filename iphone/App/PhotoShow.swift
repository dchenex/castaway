import CoreMedia
import PhotosUI
import SwiftUI

/// Serves the TV while the app is open, and shows whichever photo is on the phone, as far as it is zoomed in.
@MainActor
final class PhotoShow: ObservableObject {
    enum Source: Sendable { case file(URL), library(PhotosPickerItem) }
    struct Loaded: Sendable { let picture: Picture, width: Int, height: Int }

    @Published private(set) var isOn = false
    @Published private(set) var count = 0
    @Published var index = 0 { didSet { if index != oldValue { part = nil; whole = nil; showCurrent() } } }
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
    /// Why the TV shows no video, or only a less sharp copy, if that is so.
    @Published private(set) var trouble: String?
    private var noted = ""
    private var showID = 0, attempts = 0, port: UInt16 = 0

    init() { SharedPhotos.empty() }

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
        SharedPhotos.empty()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func reset() {
        showID += 1
        loading.values.forEach { $0.cancel() }
        loading = [:]; loaded = [:]; failed = []; sources = []; part = nil; whole = nil; count = 0; index = 0
    }

    // MARK: Serving

    /// iOS pauses the app in the background, so the server stops there and comes back here. Also called every second.
    func wake() {
        if let server {
            if viewers != server.viewerCount { viewers = server.viewerCount }
            watch()
            return
        }
        do {
            guard let page = Bundle.main.url(forResource: "tv", withExtension: "html") else { throw CocoaError(.fileNoSuchFile) }
            // Castaway on a Mac has the same page, so this one says where it comes from.
            let words = try String(contentsOf: page, encoding: .utf8).replacingOccurrences(of: "'your device'", with: "'your iPhone'")
            let server = StreamServer(page: Data(words.utf8), code: Shared.code, maxBacklog: 16_000_000)
            // A TV knows only the usual port. A broadcast that just ended may take a moment to let go of it.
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
        if let still = report["still"] { notes.add("\(tv): small copy up in \(Int(still)) ms, \(place)") }
        if let sharp = report["sharp"] {
            trouble = nil
            notes.add("\(tv): sharp in \(Int(sharp)) ms, of which \(Int((video?.keyWait ?? 0) * 1000)) ms compressing, \(Int(report["behind"] ?? 0)) ms behind, \(Int(report["seeks"] ?? 0)) jumps so far, \(place)")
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
    }

    /// The address on the TV ends in a new code.
    func restart() { sleep(); wake() }

    // MARK: Loading

    private func showCurrent() {
        guard isOn, count > 0 else { return }
        // Keep the photos on either side ready, and let go of the rest.
        let near = [index, index + 1, index - 1].filter { $0 >= 0 && $0 < count }
        for (i, task) in loading where !near.contains(i) { task.cancel(); loading[i] = nil }
        for i in loaded.keys where !near.contains(i) { loaded[i] = nil }
        near.forEach(load)
        if loaded[index] != nil { draw() }
    }

    private nonisolated static func open(_ source: Source) async -> CGImageSource? {
        switch source {
        case .file(let url): return CGImageSourceCreateWithURL(url as CFURL, nil)
        case .library(let item): return (try? await item.loadTransferable(type: Data.self)).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
        }
    }

    private func load(_ i: Int) {
        guard loaded[i] == nil, loading[i] == nil, !failed.contains(i) else { return }
        let source = sources[i], show = showID
        loading[i] = Task {
            let photo = await Task.detached(priority: .userInitiated) { () -> Loaded? in
                guard let image = await Self.open(source), let picture = PhotoRenderer.load(image) else { return nil }
                let facts = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
                return Loaded(picture: picture, width: facts?[kCGImagePropertyPixelWidth] as? Int ?? 0, height: facts?[kCGImagePropertyPixelHeight] as? Int ?? 0)
            }.value
            guard show == showID, !Task.isCancelled else { return }
            loading[i] = nil
            if let photo { loaded[i] = photo } else { failed.insert(i) }
            if i == index { draw() }
        }
    }

    /// Follows the fingers: `new` is the part of photo `i` on the phone's screen, in shares from its top left, or nil for all of it.
    func zoom(_ i: Int, to new: CGRect?) {
        guard isOn, i == index, new != part else { return }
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
            guard show == showID, i == index, part != nil, let photo else { return }
            whole = photo
            draw()
        }
    }

    // MARK: Drawing

    private var isDrawing = false, isStale = false, pictures: UInt32 = 0

    /// Draws the latest state for the TV. Changes that arrive during a drawing are drawn together after it.
    private func draw() {
        isStale = true
        guard !isDrawing else { return }
        isDrawing = true
        Task {
            while isStale {
                isStale = false
                await drawOnce(quickly: part != nil, isNew: true)
                if part != nil, !isStale { // once it rests, draw it properly
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    if !isStale { await drawOnce(quickly: false, isNew: false) }
                }
            }
            isDrawing = false
        }
    }

    private func drawOnce(quickly: Bool, isNew: Bool) async {
        let picture = part == nil ? loaded[index]?.picture : whole ?? loaded[index]?.picture, part = part
        guard let server, let video, picture != nil || !isOn else { return } // still loading: keep the last one up
        pictures += 1
        let id = pictures
        // The TV shows a small copy at once, until the sharp video has caught up.
        if isNew, let copy = await Task.detached(priority: .userInitiated, operation: { PhotoRenderer.still(picture, part: part) }).value {
            server.sendStill(copy, id: id, time: .infinity)
            if isStale { return }
        }
        guard let frame = await Task.detached(priority: .userInitiated, operation: { PhotoRenderer.compose(picture, part: part, quickly: quickly) }).value else { return }
        let time = CMClockGetTime(CMClockGetHostTimeClock())
        video.capture(frame.buffer, orientation: .up, time: time, now: true, whole: isNew && part == nil)
        if isNew { server.sendStill(Data(), id: id, time: video.streamTime(time.seconds) ?? .infinity) }
    }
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
                    }.ignoresSafeArea().tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never)).ignoresSafeArea()
            if details || show.viewers == 0 { bar }
        }
        .statusBarHidden(!details)
    }

    private var bar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    if let problem = show.problem { Text(problem).foregroundStyle(.red) }
                    else if show.viewers == 0 { Label("Not on a TV yet", systemImage: "tv.slash").font(.headline) }
                    else { Label("On your TV now", systemImage: "dot.radiowaves.left.and.right").font(.headline).foregroundStyle(.red) }
                    if let photo = show.loaded[show.index] {
                        Text("\(show.index + 1) of \(show.count) · \(String(photo.width)) × \(String(photo.height))").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Done") { show.end() }.font(.headline)
            }
            if show.viewers == 0 { TVList(tvs: tvs) }
        }
        .padding(16).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16)).padding(.horizontal, 12)
        .environment(\.colorScheme, .dark)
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
