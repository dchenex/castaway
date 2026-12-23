import PhotosUI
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
    @State private var pickingPhotos = false
    @State private var picked: [PhotosPickerItem] = []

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
                    Button("Screen or window…") { sharer.choose() }
                    Menu("Photos") {
                        Button("From the Photos app…") { pickingPhotos = true }
                        Button("From files or a folder…") { sharer.showPhotos(PhotoShow.pickFiles()) }
                    }.fixedSize()
                    if sharer.isSharing { Button("Stop sharing", role: .destructive) { sharer.stop() } }
                }.controlSize(.large)
                if sharer.showingPhotos { PhotoControls(photos: sharer.photos) }
                else { Picker("Best for", selection: $sharer.sharpest) {
                    Text("Pictures and text (up to 4K)").tag(true)
                    Text("Video (smooth 1080p)").tag(false)
                }.pickerStyle(.radioGroup).padding(.vertical, 6)
                Text("Sound is included. Mute your Mac if you hear it twice.").font(.caption).foregroundStyle(.secondary) }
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
        .photosPicker(isPresented: $pickingPhotos, selection: $picked, selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current)
        .onChange(of: picked) { _, items in
            if !items.isEmpty { sharer.showPhotos(items.map(PhotoShow.Source.library)); picked = [] }
        }
    }
}

struct PhotoControls: View {
    @ObservedObject var photos: PhotoShow

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Color.black
                if let preview = photos.preview { Image(decorative: preview, scale: 1).resizable().scaledToFit() }
                else if let message = photos.message { Text(message).foregroundStyle(.white) }
                else { ProgressView().colorScheme(.dark) }
            }
            .aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("Previous", systemImage: "chevron.left") { photos.previous() }.keyboardShortcut(.leftArrow, modifiers: [])
                Button("Next", systemImage: "chevron.right") { photos.next() }.keyboardShortcut(.rightArrow, modifiers: [])
                Text("\(photos.index + 1) of \(photos.count)").monospacedDigit()
                Spacer()
                Picker("Slideshow", selection: $photos.secondsPerPhoto) {
                    Text("Off").tag(0)
                    ForEach([5, 10, 30], id: \.self) { Text("\($0) sec").tag($0) }
                }.fixedSize()
            }.labelStyle(.iconOnly)
        }.padding(.vertical, 6)
    }
}
