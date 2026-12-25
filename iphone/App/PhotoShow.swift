import ImageIO
import PhotosUI
import SwiftUI

/// Serves the TV from the app itself while photos are open, and sends whichever one is on the phone. As a picture, never as
/// video, which TVs make brighter and sharper than it is.
@MainActor
final class PhotoShow: ObservableObject {
    enum Source: Sendable { case file(URL), library(PhotosPickerItem) }
    struct Loaded: Sendable { let picture: Picture, width: Int, height: Int }

    @Published private(set) var isOn = false
    @Published private(set) var count = 0
    @Published var index = 0 { didSet { if index != oldValue { showCurrent() } } }
    @Published private(set) var loaded: [Int: Loaded] = [:]
    @Published private(set) var failed: Set<Int> = []
    @Published private(set) var problem: String?
    @Published private(set) var viewers = 0

    private var sources: [Source] = []
    private var loading: [Int: Task<Void, Never>] = [:]
    private var server: StreamServer?
    private var drawing = 0, showID = 0, sentLarge = true // whether the photo on the TV went out in 4K too
    private var timer: Timer?

    init() { SharedPhotos.empty() }

    var address: String { wifiAddress().map { "http://\($0):\(Shared.port)/\(Shared.code)" } ?? "Connect to Wi-Fi first" }

    func start(_ new: [Source]) {
        reset()
        sources = new; count = new.count; isOn = true
        UIApplication.shared.isIdleTimerDisabled = true
        wake()
    }

    func end() {
        sleep(); reset()
        isOn = false
        SharedPhotos.empty()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func reset() {
        showID += 1; drawing += 1
        loading.values.forEach { $0.cancel() }
        loading = [:]; loaded = [:]; failed = []; sources = []; count = 0; index = 0
    }

    /// iOS pauses the app in the background, so the server stops there and comes back here.
    func wake() {
        guard isOn else { return }
        if server == nil {
            do {
                guard let page = Bundle.main.url(forResource: "tv", withExtension: "html") else { throw CocoaError(.fileNoSuchFile) }
                let server = StreamServer(page: try Data(contentsOf: page), code: Shared.code, maxBacklog: 16_000_000)
                Shared.port = Int(try server.start())
                self.server = server; problem = nil
            } catch { problem = "Could not reach the network: \(error)" }
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.check() } }
        }
        showCurrent()
    }

    private func check() {
        viewers = server?.viewerCount ?? 0
        if !sentLarge, server?.drawsLarge == true, let photo = loaded[index] { send(photo.picture) } // a TV that gains from 4K has joined since
    }

    func sleep() {
        timer?.invalidate(); timer = nil
        drawing += 1; sentLarge = true
        server?.stop(); server = nil; viewers = 0
    }

    private func showCurrent() {
        guard isOn, count > 0 else { return }
        // Keep the photos on either side ready, and let go of the rest.
        let near = [index, index + 1, index - 1].filter { $0 >= 0 && $0 < count }
        for (i, task) in loading where !near.contains(i) { task.cancel(); loading[i] = nil }
        for i in loaded.keys where !near.contains(i) { loaded[i] = nil }
        near.forEach(load)
        if let photo = loaded[index] { send(photo.picture) }
    }

    private func load(_ i: Int) {
        guard loaded[i] == nil, loading[i] == nil, !failed.contains(i) else { return }
        let source = sources[i], show = showID
        loading[i] = Task {
            let photo = await Task.detached(priority: .userInitiated) { () -> Loaded? in
                let image: CGImageSource?
                switch source {
                case .file(let url): image = CGImageSourceCreateWithURL(url as CFURL, nil)
                case .library(let item): image = (try? await item.loadTransferable(type: Data.self)).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
                }
                guard let image, let picture = PhotoRenderer.load(image) else { return nil }
                let facts = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
                return Loaded(picture: picture, width: facts?[kCGImagePropertyPixelWidth] as? Int ?? 0, height: facts?[kCGImagePropertyPixelHeight] as? Int ?? 0)
            }.value
            guard show == showID, !Task.isCancelled else { return }
            loading[i] = nil
            if let photo { loaded[i] = photo } else { failed.insert(i) }
            if i == index, let photo { send(photo.picture) }
        }
    }

    private func send(_ picture: Picture) {
        drawing += 1; sentLarge = true
        let id = drawing
        Task {
            let copy = await Task.detached(priority: .userInitiated) { PhotoRenderer.still(picture) }.value
            guard id == drawing, let server, let copy else { return } // another photo is open by now
            server.sendStill(copy, id: UInt32(truncatingIfNeeded: id))
            guard server.drawsLarge else { sentLarge = false; return }
            let large = await Task.detached(priority: .userInitiated) { PhotoRenderer.still(picture, large: true) }.value
            guard id == drawing, let large else { return }
            self.server?.sendStill(large, id: UInt32(truncatingIfNeeded: id))
        }
    }
}

/// Full-screen photos. Swiping here changes the TV.
struct PhotoViewer: View {
    @ObservedObject var show: PhotoShow
    @State private var details = true

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            TabView(selection: $show.index) {
                ForEach(0..<show.count, id: \.self) { i in
                    ZStack {
                        Color.black
                        if let photo = show.loaded[i] { Image(decorative: photo.picture.image, scale: 1).resizable().scaledToFit() }
                        else if show.failed.contains(i) { Text("This photo could not be opened.").foregroundStyle(.white) }
                        else { ProgressView().tint(.white) }
                    }.tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never)).ignoresSafeArea()
            .onTapGesture { details.toggle() }
            if details || show.viewers == 0 { bar }
        }
        .statusBarHidden(!details)
    }

    private var bar: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                if let problem = show.problem { Text(problem).foregroundStyle(.red) }
                else if show.viewers == 0 {
                    Text("Open this address in your TV's web browser").font(.subheadline)
                    Text(verbatim: show.address).font(.headline.monospaced()).minimumScaleFactor(0.6).lineLimit(1)
                } else { Text("On \(show.viewers) TV\(show.viewers == 1 ? "" : "s")").font(.headline) }
                if let photo = show.loaded[show.index] {
                    Text("\(show.index + 1) of \(show.count) · \(String(photo.width)) × \(String(photo.height))").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Done") { show.end() }.font(.headline)
        }
        .padding(16).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16)).padding(.horizontal, 12)
        .environment(\.colorScheme, .dark)
    }
}
