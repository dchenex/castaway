import Combine
import PhotosUI
import ReplayKit
import SwiftUI

@main
struct ScreenToTVApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @StateObject private var show: PhotoShow
    @StateObject private var safari: SafariShow
    @StateObject private var tvs = TVs(store: Shared.defaults)
    @State private var broadcast = Shared.viewers // TVs watching the whole screen, or nil when it is not shared
    @State private var arrivalsWait = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var mustStop = false
    @Environment(\.scenePhase) private var phase
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init() {
        let show = PhotoShow()
        _show = StateObject(wrappedValue: show); _safari = StateObject(wrappedValue: SafariShow(show))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Castaway").font(.largeTitle.bold())
                banner
                VStack(alignment: .leading, spacing: 12) {
                    Text("Your TV").font(.headline)
                    TVList(tvs: tvs)
                    OtherTVs(canChangeCode: broadcast == nil) { show.restart() }
                }
                SafariSection(safari: safari)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Photos").font(.headline)
                    if Shared.group != nil { Text("In Google Photos, select photos, tap **Share** and pick **Castaway**. They open here and on your TV, up to 4K.") }
                    if arrivalsWait { Text("Your photos are ready. Stop sharing your screen to see them.").foregroundStyle(.orange) }
                    PhotosPicker(selection: $picked, selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current) {
                        Text("Choose from this device").font(.headline).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 50).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14))
                    }
                }
                if Shared.group != nil { wholeScreen }
            }
            .padding(24)
        }
        .fullScreenCover(isPresented: Binding(get: { show.isOn }, set: { if !$0 { show.end() } })) { PhotoViewer(show: show, tvs: tvs) }
        .onAppear { if ProcessInfo.processInfo.environment["CASTAWAY_SAFARI"] != nil { safari.start() } }
        .onAppear { tvs.closesBrowserFirst = true; tvs.closed = { show.notes.add("LG: closing its browser first: \($0 ?? "done")") } }
        .onAppear { Handover.listen { DispatchQueue.main.async { show.sleep(); refresh() } } }
        .onChange(of: phase) { now in
            if now == .active { refresh(); safari.checkExtension(); if Shared.usualPort == 8080 { tvs.start() } } // not in tests
            else if now == .background { if !safari.isOn { show.sleep() }; tvs.stop() }
        }
        .onChange(of: picked) { items in
            guard !items.isEmpty else { return }
            picked = []
            if broadcast == nil { show.start(items.map(PhotoShow.Source.library)) } else { mustStop = true }
        }
        .alert("Stop sharing your screen first", isPresented: $mustStop) {} message: { Text("Then your TV can show your photos.") }
        .onReceive(tick) { _ in if phase == .active { refresh() } }
    }

    /// Gives the TV to the broadcast while there is one, and otherwise serves it from here. Photos sent from another app open by themselves.
    private func refresh() {
        broadcast = Shared.viewers
        arrivalsWait = broadcast != nil && SharedPhotos.areWaiting
        if broadcast != nil { return show.sleep() }
        show.wake()
        let files = SharedPhotos.collect()
        if !files.isEmpty { show.start(files.map(PhotoShow.Source.file)) }
    }

    private var wholeScreen: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Whole screen").font(.headline)
            Text("Use your phone as normal, and your TV shows all of it, notifications too. Photos are less sharp this way.")
            ZStack {
                BroadcastButton()
                Text(broadcast == nil ? "Share my screen" : "Stop sharing")
                    .font(.headline).foregroundStyle(.white).allowsHitTesting(false).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity).frame(height: 50)
            .background(broadcast == nil ? Color.accentColor : .red, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var banner: some View {
        let look: (title: String, detail: String, symbol: String, isLive: Bool) =
            if let problem = show.problem ?? show.trouble { ("Something is wrong", problem, "exclamationmark.triangle.fill", false) }
            else if let broadcast, broadcast > 0 { ("On your TV now", "Your whole screen", "dot.radiowaves.left.and.right", true) }
            else if broadcast != nil { ("No TV connected", "Your screen is shared, but no TV is showing it yet.", "tv.slash", false) }
            else if show.viewers > 0 { ("Nothing on your TV", "It is connected. Choose what to show.", "tv", false) }
            else { ("No TV connected", "Open Castaway on your TV below.", "tv.slash", false) }
        return HStack(spacing: 12) {
            Image(systemName: look.symbol).font(.title).frame(width: 40)
            VStack(alignment: .leading, spacing: 2) { Text(look.title).font(.title3.bold()); Text(look.detail) }
            Spacer(minLength: 0)
        }
        .foregroundStyle(look.isLive ? Color.white : Color.primary)
        .padding(14).background(look.isLive ? Color.red : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

/// The LG TVs on this Wi-Fi. The one picked last opens by itself from then on.
struct TVList: View {
    @ObservedObject var tvs: TVs

    var body: some View {
        if tvs.isBlocked {
            Text("Castaway may not look for your TV yet. Turn on Local Network in its settings.")
            Button("Open settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
        } else if tvs.list.isEmpty { HStack(spacing: 10) { ProgressView(); Text("Looking for LG TVs. Turn yours on.") }.foregroundStyle(.secondary) }
        ForEach(tvs.list) { tv in
            HStack {
                Image(systemName: "tv")
                VStack(alignment: .leading) {
                    Text(verbatim: tv.name)
                    if let note = tvs.notes[tv.id] { Text(note).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Button("Open") { UsualTV.id = tv.id; tvs.send(tv, path: ":\(Shared.port)/\(Shared.code)") }
                    .buttonStyle(.bordered).disabled(tvs.busy.contains(tv.id))
            }
        }
    }
}

/// For the projector, and for TVs that this app cannot open the page on.
struct OtherTVs: View {
    let canChangeCode: Bool, changed: () -> Void
    @State private var code = Shared.code
    @FocusState private var isTyping: Bool

    var body: some View {
        DisclosureGroup("Projector or another TV") {
            VStack(alignment: .leading, spacing: 10) {
                Text("**Projector:** quit Castaway on your Mac, then open Castaway on the projector. It finds this phone and asks for the code below.")
                Text("**Any other TV:** open this in its web browser.")
                if let ip = wifiAddress() {
                    Text(verbatim: "http://\(ip):\(Shared.port)/\(code)").font(.headline.monospaced()).textSelection(.enabled).minimumScaleFactor(0.5).lineLimit(1)
                } else { Text("Connect to Wi-Fi first.").foregroundStyle(.red) }
                HStack {
                    Text("Code")
                    TextField("4 digits", text: $code).keyboardType(.numberPad).focused($isTyping)
                        .textFieldStyle(.roundedBorder).frame(width: 90).disabled(!canChangeCode)
                    if isTyping { Button("Save") { isTyping = false }.disabled(!isValid) }
                }
                Text("Use the same code as on your Mac, and the projector won't ask again.").font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        }
        .onChange(of: isTyping) { typing in
            guard !typing else { return }
            if !isValid { code = Shared.code } else if code != Shared.code { Shared.setCode(code); changed() }
        }
    }

    private var isValid: Bool { code.count == 4 && code.allSatisfy { ("0"..."9").contains($0) } }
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
