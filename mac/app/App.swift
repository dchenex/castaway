import SwiftUI

@main
struct WiFiScreenShareApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    var body: some Scene {
        Window("Castaway", id: "main") { ContentView() }.windowResizability(.contentSize)
            .commands { CommandGroup(after: .appInfo) { Button("Check for Updates…") { Task { await Updater.shared.check() } } } }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ note: Notification) {
        Task { CommandLine.arguments.contains("--update") ? await Updater.shared.updateWithoutAsking() : await Updater.shared.check(quietly: true) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
}

struct ContentView: View {
    @StateObject private var sharer = Sharer()

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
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
                if sharer.isFollowing { FollowView(photos: sharer.photos) }
                else {
                    Picker("Best for", selection: $sharer.sharpest) {
                        Text("Pictures and text (up to 4K)").tag(true)
                        Text("Video (smooth 1080p)").tag(false)
                    }.pickerStyle(.radioGroup)
                }
                Toggle("Send sound to the TV", isOn: $sharer.sendsSound).toggleStyle(.switch)
                if sharer.isSharing && sharer.sendsSound {
                    Text("Mute your Mac if you hear it twice.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            Text(sharer.status).fixedSize(horizontal: false, vertical: true)
            if sharer.needsPermission {
                Button("Open Screen Recording settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                }
            }
            Divider()
            UpdateView()
        }
        .padding(24).frame(width: 460, alignment: .leading)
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

struct FollowView: View {
    @ObservedObject var photos: PhotoFollower
    @State private var chrome = false
    @State private var trouble: String?

    private func attempt(_ action: () throws -> Void) {
        do { trouble = nil; try action() } catch { trouble = "That did not work: \(error.localizedDescription)" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Use your Mac as normal. Only a photo or video you open in Google Photos goes to the TV.").fixedSize(horizontal: false, vertical: true)
            if photos.isLinked {
                Label("Connected to Google Photos", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                switch photos.outdated {
                case .zen:
                    HStack {
                        Text("The add-on in Zen is out of date.")
                        Button("Update it…") { attempt(BrowserExtension.addToZen) }
                    }
                case .chrome:
                    Text("The extension is out of date. In Chrome, open chrome://extensions, click its reload arrow, then reload Google Photos.").fixedSize(horizontal: false, vertical: true)
                case nil: EmptyView()
                }
                ZStack {
                    Color.black
                    if photos.isFilm { Label("Video playing on the TV", systemImage: "play.fill").font(.caption).foregroundStyle(.white) }
                    else if let photo = photos.photo { Image(decorative: photo.image, scale: 1).resizable().scaledToFit() }
                }
                .aspectRatio(16 / 9, contentMode: .fit).frame(width: 240).clipShape(RoundedRectangle(cornerRadius: 6))
                if let t = photos.timing, let onTV = t.onTV {
                    let seconds = { (n: Double) in String(format: "%.1f s", max(0, n)) }
                    Text("Last photo: on the TV after \(seconds(onTV))\(t.sharp.map { ", sharp after " + seconds($0) } ?? "").\n"
                        + "\(t.ahead ? "Loaded ahead" : "Not loaded ahead"). Google \(seconds(t.arrived)), Mac \(seconds(t.drawn)), TV \(seconds(onTV - t.arrived - t.drawn))"
                        + "\(t.behind.map { ", video behind by " + seconds($0) } ?? "").")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            } else {
                Text("Open photos.google.com in your browser. The first time, add the extension:").fixedSize(horizontal: false, vertical: true)
                if BrowserExtension.zen != nil && !chrome {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("1. In Zen, open about:config and search for:")
                        Text("xpinstall.signatures.required").font(.body.monospaced()).textSelection(.enabled).padding(.leading, 16)
                        Text("2. Double-click it so that it says false.")
                        Text("3. Click the button below, and choose Add in Zen.")
                    }
                    HStack {
                        Button("Add to Zen…") { attempt(BrowserExtension.addToZen) }
                        Button("Use Chrome instead") { chrome = true }.buttonStyle(.link)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("1. In Chrome, open chrome://extensions").textSelection(.enabled)
                        Text("2. Turn on Developer mode, at the top right.")
                        Text("3. Click the button below, and drag the folder it shows onto that page.")
                        Text("4. Reload photos.google.com.")
                    }
                    Button("Show the extension folder…") {
                        attempt { try BrowserExtension.saveForChrome(); NSWorkspace.shared.activateFileViewerSelecting([BrowserExtension.folder]) }
                    }
                }
            }
            if let trouble { Text(trouble).foregroundStyle(.red) }
        }
    }
}
