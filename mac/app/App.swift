import SwiftUI

@main
struct WiFiScreenShareApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var sharer = Sharer()

    var body: some Scene {
        Window("Castaway", id: "main") { ContentView(sharer: sharer) }.windowResizability(.contentSize)
            .commands {
                CommandGroup(after: .appInfo) { Button("Check for Updates…") { Task { await Updater.shared.check() } } }
                CommandGroup(replacing: .help) { ColourCheckMenu(tvs: sharer.tvs, check: sharer.checkColours) }
            }
        MenuBarExtra {
            MenuBarMenu(sharer: sharer)
        } label: { // the menu bar is in sight while the browser is in front
            HStack {
                Image(systemName: sharer.stage == .live ? "tv.fill" : sharer.stage == .held ? "pause.fill" : "tv")
                if sharer.stage == .live { Text("On TV") } else if sharer.stage == .held { Text("Held on TV") }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ note: Notification) {
        Task { CommandLine.arguments.contains("--update") ? await Updater.shared.updateWithoutAsking() : await Updater.shared.check(quietly: true) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
}

struct ContentView: View {
    @ObservedObject var sharer: Sharer

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            StageBanner(stage: sharer.stage, detail: sharer.status)
            if sharer.needsPermission {
                Button("Open Screen Recording settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("1. Open the page on your TV").font(.headline)
                TVList(tvs: sharer.tvs, send: sharer.send)
                if let address = sharer.addresses.first { ProjectorHelp(address: address) }
                Text("On any other TV, open this in its web browser. It stays the same, so you can bookmark it.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if sharer.addresses.isEmpty {
                    Text("Connect this Mac to your network first.").foregroundStyle(.red)
                }
                ForEach(sharer.addresses, id: \.self) {
                    Text(verbatim: $0).font(.title2.bold().monospaced()).textSelection(.enabled)
                }
                if sharer.addresses.count > 1 { Text("Try the second address if the first does not open.").font(.caption).foregroundStyle(.secondary) }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("2. Choose what to show").font(.headline)
                HStack {
                    Button("Photos I open") { sharer.follow() }.disabled(sharer.isFollowing)
                    Button("Screen or window…") { sharer.choose() }
                    if sharer.isSharing || sharer.isFollowing { Button("Stop", role: .destructive) { sharer.stop() } }
                }.controlSize(.large)
                if sharer.isFollowing { HoldButton(photos: sharer.photos, hold: sharer.hold); FollowView(photos: sharer.photos) }
                Toggle("Send sound to the TV", isOn: $sharer.sendsSound).toggleStyle(.switch)
                if sharer.isSharing && sharer.sendsSound {
                    Text("Mute your Mac if you hear it twice.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            UpdateView()
        }
        .padding(24).frame(width: 460, alignment: .leading)
    }
}

/// Says at a glance whether a TV is showing something from this Mac.
struct StageBanner: View {
    let stage: Sharer.Stage, detail: String

    private var look: (title: String, symbol: String, colour: Color) {
        switch stage {
        case .live: ("On your TV now", "dot.radiowaves.left.and.right", .red)
        case .held: ("Held on your TV", "pause.circle.fill", .indigo)
        case .ready: ("Nothing on your TV", "tv", Color.secondary.opacity(0.15))
        case .noTV: ("No TV connected", "tv.slash", Color.secondary.opacity(0.15))
        case .off: ("Not streaming", "stop.circle", Color.secondary.opacity(0.15))
        case .problem: ("Something is wrong", "exclamationmark.triangle.fill", Color.orange.opacity(0.3))
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: look.symbol).font(.title).symbolEffect(.pulse, isActive: stage == .live).frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(look.title).font(.title3.bold())
                Text(detail).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(stage == .live || stage == .held ? Color.white : Color.primary)
        .padding(12).background(look.colour, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

struct MenuBarMenu: View {
    @ObservedObject var sharer: Sharer
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(sharer.status)
        if sharer.isFollowing { HoldButton(photos: sharer.photos, hold: sharer.hold) }
        if sharer.isSharing || sharer.isFollowing { Button("Stop") { sharer.stop() } }
        else { Button("Show photos I open") { sharer.follow() } }
        Divider()
        Button("Open Castaway") { openWindow(id: "main"); NSApp.activate() }
        Button("Quit Castaway") { NSApp.terminate(nil) }
    }
}

/// Projectors and sticks with Google TV have no web browser, so they get their own app from this one.
struct ProjectorHelp: View {
    let address: String // http://192.168.1.20:8080/4821
    private var code: String { String(address.suffix(4)) }

    var body: some View {
        DisclosureGroup("Projector, Chromecast or Google TV") {
            VStack(alignment: .leading, spacing: 6) {
                Text("The first time, on the projector:").foregroundStyle(.secondary)
                Text("1. Install Downloader from the Play Store and open it.")
                Text("2. Type this address and install what it finds:")
                Text(verbatim: address.dropLast(4) + "app").font(.body.bold().monospaced()).textSelection(.enabled).padding(.leading, 16)
                Text("After that, open Castaway on the projector. It finds this Mac by itself and asks once for the code \(code).")
            }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
        }
    }
}

struct TVList: View {
    @ObservedObject var tvs: TVs
    let send: (TVs.TV) -> Void

    var body: some View {
        if tvs.isBlocked {
            Text("macOS is keeping this app from finding TVs. Turn on Castaway under Local Network.").fixedSize(horizontal: false, vertical: true)
            Button("Open Local Network settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!)
            }
        } else if tvs.list.isEmpty { Text("Looking for LG TVs on your network…").foregroundStyle(.secondary) }
        ForEach(tvs.list) { tv in
            HStack {
                Image(systemName: "tv")
                VStack(alignment: .leading) {
                    Text(verbatim: tv.name)
                    if let note = tvs.notes[tv.id] { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer()
                Button("Send to TV") { send(tv) }.disabled(tvs.busy.contains(tv.id))
            }
        }
    }
}

/// Compares video with a plain picture on the TV, for when photos change their look there.
struct ColourCheckMenu: View {
    @ObservedObject var tvs: TVs
    let check: (TVs.TV) -> Void

    var body: some View {
        if tvs.list.isEmpty { Button("Check Colours on Your TV") {}.disabled(true) }
        ForEach(tvs.list) { tv in Button("Check Colours on \(tv.name)") { check(tv) }.disabled(tvs.busy.contains(tv.id)) }
    }
}

/// Keeps the open photo on the TV while you look for the next one.
struct HoldButton: View {
    @ObservedObject var photos: PhotoFollower
    let hold: (Bool) -> Void

    var body: some View {
        if photos.isHeld { Button("Let Go of the Photo") { hold(false) } }
        else { Button("Hold This Photo on the TV") { hold(true) }.disabled(!photos.canHold) }
    }
}

struct FollowView: View {
    @ObservedObject var photos: PhotoFollower
    @State private var trouble: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Use your Mac as normal. Only a photo or video you open in Google Photos goes to the TV.").fixedSize(horizontal: false, vertical: true)
            if photos.isLinked {
                Label("Connected to Google Photos", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                switch photos.outdated {
                case .firefox:
                    HStack {
                        Text("The extension in your browser is out of date.")
                        FirefoxButton(title: "Update it", trouble: $trouble)
                    }
                case .chromium:
                    Text("The extension in your browser is out of date. Click its reload arrow on the browser's extensions page, then reload Google Photos.").fixedSize(horizontal: false, vertical: true)
                case nil: EmptyView()
                }
                ZStack {
                    Color.black
                    if photos.isFilm { Label("Video playing on the TV", systemImage: "play.fill").font(.caption).foregroundStyle(.white) }
                    else if let photo = photos.shown.photo { Image(decorative: photo.image, scale: 1).resizable().scaledToFit() }
                }
                .aspectRatio(16 / 9, contentMode: .fit).frame(width: 240).clipShape(RoundedRectangle(cornerRadius: 6))
                if let t = photos.timing, let onTV = t.onTV {
                    let seconds = { (n: Double) in String(format: "%.1f s", max(0, n)) }
                    Text("Last photo: on the TV after \(seconds(onTV))\(t.sharp.map { ", sharp after " + seconds($0) } ?? "").\n"
                        + "\(t.ahead ? "Loaded ahead" : "Not loaded ahead"). Google \(seconds(t.arrived)), Mac \(seconds(t.drawn)), TV \(seconds(onTV - t.arrived - t.drawn)).")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            } else {
                HStack {
                    Text("Waiting for Google Photos in your browser.")
                    Button("Open it") { NSWorkspace.shared.open(URL(string: "https://photos.google.com")!) }
                }
            }
            DisclosureGroup("Set up the browser extension") { BrowserHelp(trouble: $trouble) }
            if let trouble { Text(trouble).foregroundStyle(.red) }
        }
    }
}

/// Adds the extension to a browser built on Firefox, or lets people pick one if there are several.
struct FirefoxButton: View {
    let title: String
    @Binding var trouble: String?
    private let browsers = BrowserExtension.firefoxes
    init(title: String, trouble: Binding<String?>) { self.title = title; _trouble = trouble }

    private func add(_ browser: URL) {
        do { trouble = nil; try BrowserExtension.add(to: browser) } catch { trouble = "That did not work: \(error.localizedDescription)" }
    }
    private func name(_ browser: URL) -> String { browser.deletingPathExtension().lastPathComponent }

    var body: some View {
        if browsers.count == 1 { Button("\(title) in \(name(browsers[0]))…") { add(browsers[0]) } }
        else if browsers.isEmpty { Text("No such browser found on this Mac.").foregroundStyle(.secondary) }
        else {
            Menu(title) { ForEach(browsers, id: \.self) { browser in Button(name(browser)) { add(browser) } } }.fixedSize()
        }
    }
}

/// Needed once for each browser.
struct BrowserHelp: View {
    @Binding var trouble: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Chromium browsers").bold()
            Text("1. Open the extensions page, chrome://extensions, and turn on Developer mode.").textSelection(.enabled)
            Text("2. Drag the extension folder onto that page.")
            Button("Show the extension folder…") {
                do { trouble = nil; try BrowserExtension.saveForChromium(); NSWorkspace.shared.activateFileViewerSelecting([BrowserExtension.folder]) }
                catch { trouble = "That did not work: \(error.localizedDescription)" }
            }
            Text("Firefox browsers").bold().padding(.top, 6)
            Text("1. Open about:config, search for this setting and double-click it so that it says false:")
            Text("xpinstall.signatures.required").font(.body.monospaced()).textSelection(.enabled).padding(.leading, 16)
            Text("2. Add the extension, and confirm in the browser.")
            FirefoxButton(title: "Add it", trouble: $trouble)
            Text("Standard Firefox ignores that setting. Zen, Firefox Developer Edition and Firefox ESR follow it.").font(.caption).foregroundStyle(.secondary)
            Text("Then reload Google Photos.").padding(.top, 6)
        }
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
    }
}
