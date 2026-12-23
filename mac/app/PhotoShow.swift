import AppKit
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The photos picked for the TV, and which one is showing.
@MainActor
final class PhotoShow: ObservableObject {
    enum Source: Sendable {
        case file(URL), library(PhotosPickerItem), google(GooglePhotos, String)

        func read(thumbnail: Bool) async -> CGImageSource? {
            let data: Data?
            switch self {
            case .file(let url): return CGImageSourceCreateWithURL(url as CFURL, nil)
            case .library(let item): data = try? await item.loadTransferable(type: Data.self)
            case .google(let google, let id): data = try? await google.photo(id, size: thumbnail ? .thumbnail : .tv)
            }
            return data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
        }
    }

    @Published private(set) var photo: Picture?
    @Published private(set) var message: String?
    @Published private(set) var index = 0
    @Published private(set) var count = 0
    @Published private(set) var thumbnails: [Int: Picture] = [:]
    /// Browsing shows the strip of thumbnails. Otherwise one photo fills the TV.
    @Published var browsing = true { didSet { if browsing != oldValue { if browsing { secondsPerPhoto = 0 }; draw() } } }
    @Published var secondsPerPhoto = 0 { didSet { if secondsPerPhoto > 0 { browsing = false }; restartTimer() } }

    var show: (CVPixelBuffer) -> Void = { _ in }
    private var sources: [Source] = []
    private var ready: [Int: Task<Picture?, Never>] = [:]
    private var wantedThumbnails: [Int] = [], loadingThumbnails: Set<Int> = [], failedThumbnails: Set<Int> = []
    private var timer: Timer?, redraw: Task<Void, Never>?
    private var drawing = 0, showID = 0

    func start(_ new: [Source]) {
        clear()
        sources = new; count = new.count; browsing = true
        go(to: 0)
    }

    func clear() {
        showID += 1; drawing += 1
        timer?.invalidate(); timer = nil; redraw?.cancel(); redraw = nil
        ready.values.forEach { $0.cancel() }
        ready = [:]; sources = []; count = 0; index = 0; photo = nil; message = nil
        thumbnails = [:]; wantedThumbnails = []; loadingThumbnails = []; failedThumbnails = []
        secondsPerPhoto = 0
    }

    func next() { go(to: index + 1); restartTimer() }
    func previous() { go(to: index - 1); restartTimer() }

    func go(to wanted: Int) {
        guard count > 0 else { return }
        index = (wanted + count) % count
        let now = index, show = showID
        // Photos on either side are prepared early, so moving on is instant. Others are let go.
        let near = Set([0, 1, -1, 2].map { ((now + $0) % count + count) % count })
        for (key, task) in ready where !near.contains(key) { task.cancel(); ready[key] = nil }
        for i in (now - 8)...(now + 8) { wantThumbnail(i) }
        let current = prepare(now)
        Task {
            let photo = await current.value
            guard show == showID else { return }
            if now == index { for other in near { _ = prepare(other) } }
            guard now == index else { return }
            self.photo = photo
            message = photo == nil ? "This photo could not be opened." : nil
            draw()
        }
    }

    private func prepare(_ i: Int) -> Task<Picture?, Never> {
        if let task = ready[i] { return task }
        let source = sources[i]
        let task = Task.detached(priority: .userInitiated) { () -> Picture? in
            guard let image = await source.read(thumbnail: false), !Task.isCancelled else { return nil }
            return PhotoRenderer.load(image)
        }
        ready[i] = task
        return task
    }

    // MARK: Drawing for the TV

    private func draw() {
        guard let photo, count > 0 else { return }
        drawing += 1
        let id = drawing, strip = browsing && count > 1 ? Strip(thumbnails: (0..<count).map { thumbnails[$0] }, current: index) : nil
        Task {
            let frame = await Task.detached(priority: .userInitiated) { PhotoRenderer.compose(photo, strip: strip) }.value
            if id == drawing, let frame { show(frame.buffer) } // a newer drawing replaces this one
        }
    }

    // MARK: Thumbnails

    /// Loads a few at a time, those asked for most recently first.
    func wantThumbnail(_ i: Int) {
        guard i >= 0, i < count, thumbnails[i] == nil, !loadingThumbnails.contains(i), !failedThumbnails.contains(i) else { return }
        wantedThumbnails.removeAll { $0 == i }
        wantedThumbnails.append(i)
        loadThumbnails()
    }

    private func loadThumbnails() {
        while loadingThumbnails.count < 4, let i = wantedThumbnails.popLast() {
            loadingThumbnails.insert(i)
            let source = sources[i], show = showID
            Task {
                let picture = await Task.detached(priority: .utility) { () -> Picture? in
                    await source.read(thumbnail: true).flatMap(PhotoRenderer.loadThumbnail)
                }.value
                guard show == showID else { return }
                loadingThumbnails.remove(i)
                if let picture { thumbnails[i] = picture } else { failedThumbnails.insert(i) }
                loadThumbnails()
                if browsing, abs(i - index) < 14, redraw == nil { // gather arrivals into one new picture
                    redraw = Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled else { return }
                        redraw = nil; draw()
                    }
                }
            }
        }
    }

    private func restartTimer() {
        timer?.invalidate(); timer = nil
        guard secondsPerPhoto > 0, count > 1 else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Double(secondsPerPhoto), repeats: true) { [weak self] _ in
            Task { @MainActor in if let self { self.go(to: self.index + 1) } }
        }
    }

    // MARK: Files

    /// Asks for image files or folders. A folder adds the images directly inside it.
    static func pickFiles() -> [Source] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .folder]
        panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        panel.message = "Choose photos, or a folder of photos"
        guard panel.runModal() == .OK else { return [] }
        return images(in: panel.urls).map(Source.file)
    }

    private static func images(in urls: [URL]) -> [URL] {
        urls.flatMap { url -> [URL] in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return [url] }
            let inside = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentTypeKey], options: .skipsHiddenFiles)) ?? []
            return inside.filter { (try? $0.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .image) == true }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
    }
}
