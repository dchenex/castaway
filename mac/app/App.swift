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
    func applicationWillTerminate(_ note: Notification) { GooglePhotos.emptyFolder() }
}

struct ContentView: View {
    @StateObject private var sharer = Sharer()
    @State private var pickingPhotos = false
    @State private var settingUpGoogle = false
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
                        Button("From Google Photos…") { if sharer.googleClient == nil { settingUpGoogle = true } else { sharer.pickFromGoogle() } }
                        Button("From files or a folder…") { sharer.showPhotos(PhotoShow.pickFiles()) }
                        Divider()
                        Button("Google Photos setup…") { settingUpGoogle = true }
                    }.fixedSize().disabled(sharer.googleTask != nil)
                    if sharer.googleTask != nil { Button("Cancel") { sharer.cancelGoogle() } }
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
        .sheet(isPresented: $settingUpGoogle) { GoogleSetup(sharer: sharer) }
        .photosPicker(isPresented: $pickingPhotos, selection: $picked, selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current)
        .onChange(of: picked) { _, items in
            if !items.isEmpty { sharer.showPhotos(items.map(PhotoShow.Source.library)); picked = [] }
        }
    }
}

/// Google only lets an app read photos through a sign-in client that belongs to someone. This walks through making one.
struct GoogleSetup: View {
    @ObservedObject var sharer: Sharer
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @State private var wrongFile = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect Google Photos").font(.title2.bold())
            Text("You do this once, with the Google account that has your photos.")
            step(1, "Create a project in Google Cloud.", "Create project", "https://console.cloud.google.com/projectcreate")
            step(2, "Turn on the Google Photos Picker API.", "Open the API", "https://console.cloud.google.com/apis/library/photospicker.googleapis.com")
            step(3, "Fill in the consent screen as External, and add yourself as a test user.", "Consent screen", "https://console.cloud.google.com/auth/audience")
            step(4, "Create a client of type Desktop app and download its JSON file.", "Create client", "https://console.cloud.google.com/auth/clients/create")
            step(5, "Add the file here.", nil, nil)
            if wrongFile { Text("That is not a Desktop app client file.").foregroundStyle(.red) }
            HStack {
                Button("Choose JSON file…") { choosing = true }.keyboardShortcut(.defaultAction)
                if sharer.googleClient != nil { Label("Added", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24).frame(width: 520)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            wrongFile = !sharer.addGoogleClient(url)
            if !wrongFile { dismiss(); sharer.pickFromGoogle() }
        }
    }

    private func step(_ number: Int, _ text: String, _ title: String?, _ link: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("\(number). \(text)").fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let title, let link { Link(title, destination: URL(string: link)!) }
        }
    }
}

struct PhotoControls: View {
    @ObservedObject var photos: PhotoShow

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Color.black
                if let photo = photos.photo { Image(decorative: photo.image, scale: 1).resizable().scaledToFit() }
                else if let message = photos.message { Text(message).foregroundStyle(.white) }
                else { ProgressView().colorScheme(.dark) }
            }
            .aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 8))
            .onTapGesture { photos.browsing.toggle() }
            if photos.browsing && photos.count > 1 { strip }
            HStack {
                Button("Previous", systemImage: "chevron.left") { photos.previous() }.keyboardShortcut(.leftArrow, modifiers: []).labelStyle(.iconOnly)
                Button("Next", systemImage: "chevron.right") { photos.next() }.keyboardShortcut(.rightArrow, modifiers: []).labelStyle(.iconOnly)
                Text("\(photos.index + 1) of \(photos.count)").monospacedDigit()
                Spacer()
                Button(photos.browsing ? "Fill the TV" : "Browse") { photos.browsing.toggle() }.keyboardShortcut(.space, modifiers: [])
                Picker("Slideshow", selection: $photos.secondsPerPhoto) {
                    Text("Off").tag(0)
                    ForEach([5, 10, 30], id: \.self) { Text("\($0) sec").tag($0) }
                }.fixedSize()
            }
        }.padding(.vertical, 6)
    }

    private var strip: some View {
        ScrollViewReader { scroller in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(0..<photos.count, id: \.self) { i in
                        Button { photos.go(to: i) } label: {
                            ZStack {
                                Color.gray.opacity(0.25)
                                if let small = photos.thumbnails[i] { Image(decorative: small.image, scale: 1).resizable().scaledToFill() }
                            }
                            .frame(width: 72, height: 54).clipShape(RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: i == photos.index ? 3 : 0))
                        }
                        .buttonStyle(.plain).id(i).onAppear { photos.wantThumbnail(i) }
                        .accessibilityLabel("Photo \(i + 1)")
                    }
                }.padding(.bottom, 10)
            }
            .frame(height: 68)
            .onChange(of: photos.index) { _, i in withAnimation { scroller.scrollTo(i, anchor: .center) } }
        }
    }
}
