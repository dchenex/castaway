import AppKit
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The photos picked for the TV, and which one is showing.
@MainActor
final class PhotoShow: ObservableObject {
    enum Source: Sendable { case file(URL), library(PhotosPickerItem), google(GooglePhotos, String) }

    @Published private(set) var preview: CGImage?
    @Published private(set) var message: String?
    @Published private(set) var index = 0
    @Published private(set) var count = 0
    @Published var secondsPerPhoto = 0 { didSet { restartTimer() } }

    var show: (CVPixelBuffer) -> Void = { _ in }
    private var sources: [Source] = []
    private var ready: [Int: Task<RenderedPhoto?, Never>] = [:]
    private var timer: Timer?

    func start(_ new: [Source]) {
        clear()
        sources = new; count = new.count
        go(to: 0)
        restartTimer()
    }

    func clear() {
        timer?.invalidate(); timer = nil
        ready.values.forEach { $0.cancel() }
        ready = [:]; sources = []; count = 0; index = 0; preview = nil; message = nil
    }

    func next() { go(to: index + 1); restartTimer() }
    func previous() { go(to: index - 1); restartTimer() }

    private func go(to wanted: Int) {
        guard count > 0 else { return }
        index = (wanted + count) % count
        let now = index
        // Photos on either side are prepared early, so moving on is instant. Others are let go.
        let near = Set([0, 1, -1, 2].map { ((now + $0) % count + count) % count })
        for (key, task) in ready where !near.contains(key) { task.cancel(); ready[key] = nil }
        let current = prepare(now)
        Task {
            let photo = await current.value
            for other in near { _ = prepare(other) }
            guard now == index, count > 0, ready[now] == current else { return }
            if let photo { message = nil; preview = photo.preview; show(photo.picture) }
            else { preview = nil; message = "This photo could not be opened." }
        }
    }

    private func prepare(_ i: Int) -> Task<RenderedPhoto?, Never> {
        if let task = ready[i] { return task }
        let source = sources[i]
        let task = Task.detached(priority: .userInitiated) { () -> RenderedPhoto? in
            let image: CGImageSource?
            switch source {
            case .file(let url): image = CGImageSourceCreateWithURL(url as CFURL, nil)
            case .library(let item):
                let data = try? await item.loadTransferable(type: Data.self)
                image = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
            case .google(let google, let id):
                let data = try? await google.photo(id)
                image = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
            }
            guard let image, !Task.isCancelled else { return nil }
            return PhotoRenderer.render(image)
        }
        ready[i] = task
        return task
    }

    private func restartTimer() {
        timer?.invalidate(); timer = nil
        guard secondsPerPhoto > 0, count > 1 else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Double(secondsPerPhoto), repeats: true) { [weak self] _ in
            Task { @MainActor in if let self { self.go(to: self.index + 1) } }
        }
    }

    /// Asks for image files or folders. A folder adds the images directly inside it.
    static func pickFiles() -> [Source] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .folder]
        panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        panel.message = "Choose photos, or a folder of photos"
        guard panel.runModal() == .OK else { return [] }
        return images(in: panel.urls).map(Source.file)
    }

    nonisolated static func images(in urls: [URL]) -> [URL] {
        urls.flatMap { url -> [URL] in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return [url] }
            let inside = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentTypeKey], options: .skipsHiddenFiles)) ?? []
            return inside.filter { (try? $0.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .image) == true }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
    }
}
