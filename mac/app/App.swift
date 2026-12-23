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
            VStack(alignment: .leading, spacing: 8) {
                Text("2. Choose what to show").font(.headline)
                HStack {
                    Button(sharer.isSharing ? "Change…" : "Choose screen or window…") { sharer.choose() }
                        .keyboardShortcut(.defaultAction)
                    if sharer.isSharing { Button("Stop sharing", role: .destructive) { sharer.stop() } }
                }.controlSize(.large)
                Picker("Best for", selection: $sharer.sharpest) {
                    Text("Pictures and text (up to 4K)").tag(true)
                    Text("Video (smooth 1080p)").tag(false)
                }.pickerStyle(.radioGroup).padding(.vertical, 6)
                Text("Sound is included. Mute your Mac if you hear it twice.").font(.caption).foregroundStyle(.secondary)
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
