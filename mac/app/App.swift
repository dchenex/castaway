import SwiftUI

@main
struct WiFiScreenShareApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    var body: some Scene {
        Window("Wi-Fi Screen Share", id: "main") { ContentView() }.windowResizability(.contentSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
}

struct ContentView: View {
    @StateObject private var sharer = Sharer()

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Text("1. Open this address in your TV's web browser").font(.headline)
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
                    Text("Sound is included. Mute your Mac if you hear it twice.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            Text(sharer.status).fixedSize(horizontal: false, vertical: true)
            if sharer.needsPermission {
                Button("Open Screen Recording settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                }
            }
        }
        .padding(24).frame(width: 460, alignment: .leading)
    }
}

struct FollowView: View {
    @ObservedObject var photos: PhotoFollower
    @State private var saved = false
    @State private var trouble: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Use your Mac as normal. Only a photo you open in Google Photos goes to the TV.").fixedSize(horizontal: false, vertical: true)
            if photos.isLinked {
                Label("Connected to Google Photos", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                ZStack {
                    Color.black
                    if let photo = photos.photo { Image(decorative: photo.image, scale: 1).resizable().scaledToFit() }
                }
                .aspectRatio(16 / 9, contentMode: .fit).frame(width: 240).clipShape(RoundedRectangle(cornerRadius: 6))
            } else if saved {
                VStack(alignment: .leading, spacing: 4) {
                    Text("1. In Chrome, open chrome://extensions").textSelection(.enabled)
                    Text("2. Turn on Developer mode, at the top right.")
                    Text("3. Drag the folder that just opened in Finder onto that page.")
                    Text("4. Open or reload photos.google.com.")
                }
            } else {
                Text("Open photos.google.com in Chrome. The first time, add the extension:").fixedSize(horizontal: false, vertical: true)
                Button("Add the Chrome extension…") {
                    do {
                        try ChromeExtension.save()
                        NSWorkspace.shared.activateFileViewerSelecting([ChromeExtension.folder])
                        saved = true
                    } catch { trouble = "Could not save the extension: \(error.localizedDescription)" }
                }
                if let trouble { Text(trouble).foregroundStyle(.red) }
            }
        }
    }
}
