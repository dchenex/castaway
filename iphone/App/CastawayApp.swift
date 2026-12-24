import Combine
import PhotosUI
import SwiftUI

@main
struct CastawayApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @StateObject private var show: PhotoShow
    @StateObject private var safari: SafariShow
    @StateObject private var tvs = TVs(store: Shared.defaults)
    @State private var picked: [PhotosPickerItem] = []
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
                if show.viewers > 0, show.hasLeft || safari.showing != nil {
                    Button("Clear the TV") { show.clear() }.frame(maxWidth: .infinity)
                }
                if safari.isInstalled == false { SafariSection(safari: safari) } // nothing works before that
                VStack(alignment: .leading, spacing: 12) {
                    Text("Your TV").font(.headline)
                    TVList(tvs: tvs)
                    OtherTVs { show.restart() }
                }
                if safari.isInstalled != false { SafariSection(safari: safari) }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Photos on this iPhone").font(.headline)
                    PhotosPicker(selection: $picked, selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current) {
                        Text("Choose photos").font(.headline).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 50).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14))
                    }
                }
                NotesView(notes: show.notes)
            }
            .padding(24)
        }
        .fullScreenCover(isPresented: Binding(get: { show.isOn }, set: { if !$0 { show.end() } })) { PhotoViewer(show: show, tvs: tvs) }
        .onAppear { if Shared.followsSafari { safari.start() } }
        #if targetEnvironment(simulator)
        .onAppear { SwipeTest.run(show) }
        #endif
        .onAppear { tvs.closesBrowserFirst = true; tvs.closed = { show.notes.add("LG: closing its browser first: \($0 ?? "done")") } }
        .onChange(of: phase) { now in
            if now == .active { show.resume(); safari.checkExtension(); if Shared.usualPort == 8080 { tvs.start() } } // not in tests
            else if now == .background { if !safari.isOn { show.sleep() }; tvs.stop() }
        }
        .onChange(of: picked) { items in
            guard !items.isEmpty else { return }
            picked = []
            show.start(items.map(PhotoShow.Source.chosen))
        }
        .onReceive(tick) { _ in if phase == .active { show.wake() } }
    }

    private var banner: some View {
        let look: (title: String, detail: String, symbol: String, isLive: Bool) =
            if let problem = show.problem ?? show.trouble { ("Something is wrong", problem, "exclamationmark.triangle.fill", false) }
            else if show.viewers > 0, show.hasLeft { ("On your TV now", "The last photo you opened from this iPhone", "dot.radiowaves.left.and.right", true) }
            else if show.viewers > 0, let showing = safari.showing { ("On your TV now", "\(showing) from Safari", "dot.radiowaves.left.and.right", true) }
            else if show.viewers > 0 { ("Nothing on your TV", "It is connected. Choose what to show.", "tv", false) }
            else if show.hasOldApp { ("Update your projector's app", "It cannot show photos from this version. On the projector, install Castaway again from your Mac.", "exclamationmark.triangle.fill", false) }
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
    let changed: () -> Void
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
                        .textFieldStyle(.roundedBorder).frame(width: 90)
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
