import PhotosUI
import ReplayKit
import SwiftUI

@main
struct ScreenToTVApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @State private var viewers = Shared.viewers
    @State private var code = Shared.code
    @State private var port = Shared.port
    @State private var ip = wifiAddress()
    @StateObject private var show = PhotoShow()
    @State private var picked: [PhotosPickerItem] = []
    @Environment(\.scenePhase) private var phase
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Text("Screen to TV").font(.largeTitle.bold())
                step(1, "Choose what to show") {
                    photoButton
                    ZStack {
                        BroadcastButton()
                        Text(viewers == nil ? "Share my whole screen" : "Stop sharing")
                            .font(.headline).foregroundStyle(.white).allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity).frame(height: 54)
                    .background(viewers == nil ? Color.accentColor : .red, in: RoundedRectangle(cornerRadius: 14))
                    Text("Photos are sharper. Whole-screen sharing also shows notifications.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                step(2, "Open this address in your TV's web browser") {
                    if let ip {
                        Text(verbatim: "http://\(ip):\(port)/\(code)")
                            .font(.title2.bold().monospaced()).textSelection(.enabled)
                            .minimumScaleFactor(0.5).lineLimit(1)
                    } else {
                        Text("Connect this device to Wi-Fi first.").foregroundStyle(.red)
                    }
                    if viewers == nil {
                        Button("Change code") { code = Shared.newCode() }.font(.footnote)
                    }
                }
                Label(status, systemImage: (viewers ?? 0) > 0 ? "tv.fill" : "tv").font(.headline)
            }
            .padding(24)
        }
        .fullScreenCover(isPresented: Binding(get: { show.isOn }, set: { if !$0 { show.end() } })) { PhotoViewer(show: show) }
        .onChange(of: phase) { now in
            if now == .active { showArrivals(); show.wake() } else if now == .background { show.sleep() }
        }
        .onChange(of: picked) { items in
            guard !items.isEmpty else { return }
            picked = []; endBroadcastFirst { show.start(items.map(PhotoShow.Source.library)) }
        }
        .alert("Stop sharing your screen first", isPresented: $mustStop) {} message: { Text("Then your photos can use the same address on the TV.") }
        .onReceive(tick) { _ in
            if phase == .active { showArrivals() }
            viewers = Shared.viewers; port = Shared.port; ip = wifiAddress()
        }
    }

    @State private var mustStop = false

    private var photoButton: some View {
        VStack(alignment: .leading, spacing: 8) {
            PhotosPicker(selection: $picked, selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current) {
                Text("Show photos from this device").font(.headline).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 54).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14))
            }
            Text("For Google Photos: select photos there, tap Share, and pick Screen to TV.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    /// Photos sent from another app's share sheet open by themselves.
    private func showArrivals() {
        guard Shared.viewers == nil else { return } // wait until the screen broadcast has ended
        let files = SharedPhotos.collect()
        if !files.isEmpty { show.start(files.map(PhotoShow.Source.file)) }
    }

    private func endBroadcastFirst(_ action: () -> Void) { if Shared.viewers == nil { action() } else { mustStop = true } }

    private var status: String {
        switch viewers {
        case nil: return "Not sharing"
        case 0?: return "Sharing. Waiting for a TV…"
        case 1?: return "Showing on 1 TV"
        case let n?: return "Showing on \(n) TVs"
        }
    }

    private func step<Content: View>(_ number: Int, _ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(number). \(title)").font(.headline)
            content()
        }
    }
}

/// Only Apple's own button may start a screen broadcast. This stretches it over ours and hides its icon.
struct BroadcastButton: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let view = RPSystemBroadcastPickerView()
        view.preferredExtension = Bundle.main.bundleIdentifier.map { $0 + ".Broadcast" }
        view.showsMicrophoneButton = false
        for case let button as UIButton in view.subviews {
            button.setImage(nil, for: .normal)
            button.frame = view.bounds
            button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            button.accessibilityLabel = "Start or stop sharing the screen"
        }
        return view
    }
    func updateUIView(_ view: RPSystemBroadcastPickerView, context: Context) {}
}
