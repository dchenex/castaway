import AppKit
import CryptoKit
import SwiftUI

/// Finds the newest tested build in this app's GitHub repository and swaps it in.
@MainActor
final class Updater: ObservableObject {
    enum State: Equatable { case idle, checking, current, needsKey, ready(Release), installing(Release), failed(String) }

    struct Release: Equatable, Sendable {
        let name: String, build: Int, asset: URL, sha256: String
    }

    static let shared = Updater()
    @Published private(set) var state = State.idle
    let version: String, build: Int

    nonisolated static let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "this app"
    /// GitHub's permanent number for dchenex/castaway, which stays the same if the repository is renamed.
    static let repository = 1509269446
    /// Both ways to find it, in case a key is only accepted for one of them.
    private static let homes = ["repositories/\(repository)", "repos/dchenex/castaway"]
    static let keysPage = URL(string: "https://github.com/settings/personal-access-tokens")!
    /// A key GitHub refused, kept until the app closes: once its settings are fixed on GitHub, the same key works.
    private(set) var refused: String?
    static let newKeyPage = URL(string: "https://github.com/settings/personal-access-tokens/new?name=Mac%20app%20updates&description=Lets%20the%20Mac%20app%20download%20its%20own%20updates.&target_name=dchenex&expires_in=366&contents=read")!

    private init() {
        let info = Bundle.main.infoDictionary ?? [:]
        version = info["CFBundleShortVersionString"] as? String ?? "?"
        build = Int(info["CFBundleVersion"] as? String ?? "") ?? 0
    }

    private var isBusy: Bool { if case .installing = state { return true }; return state == .checking }

    /// `quietly` is for the check at launch, which only speaks up when there is an update.
    func check(quietly: Bool = false) async {
        guard !isBusy else { return }
        state = .checking
        do {
            let found = try await Self.newest(key: Self.key)
            state = found.build > build ? .ready(found) : quietly ? .idle : .current
        } catch Problem.noKey { state = quietly ? .idle : .needsKey }
        catch Problem.badKey { state = .failed(Problem.badKey.localizedDescription) } // worth saying even at launch: it ran out
        catch { state = quietly ? .idle : .failed(error.localizedDescription) }
    }

    /// Keeps the key only if GitHub accepts it.
    func use(key typed: String) async {
        // Copying can bring along spaces, line breaks or invisible characters, which no key contains.
        let key = String(typed.unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_") })
        guard !key.isEmpty, !isBusy else { return }
        state = .checking
        do {
            _ = try await Self.newest(key: key)
            try Self.save(key)
            refused = nil
            state = .idle
            await check()
        } catch {
            if case Problem.badKey = error { refused = nil } else { refused = key }
            state = .failed(error.localizedDescription)
        }
    }

    func askForKey() { state = .needsKey }
    func skipKey() { if state == .needsKey { state = .idle } }

    func install(_ release: Release) async {
        guard !isBusy else { return }
        state = .installing(release)
        do {
            let app = try await Self.fetch(release, key: Self.key)
            let home = try Self.swapIn(app)
            try Self.reopen(home)
            NSApp.terminate(nil)
        } catch { state = .failed(error.localizedDescription) }
    }

    /// `--update` in Terminal does everything without a click. The build uses it to test updating.
    func updateWithoutAsking() async {
        await check()
        if case .ready(let release) = state { await install(release) }
        print("update:", state)
        fflush(stdout)
    }

    // MARK: GitHub

    enum Problem: LocalizedError {
        case noKey, badKey, repositoryHidden, contentsHidden, tooMany, github(Int), badDownload(String), blocked(String)
        var errorDescription: String? {
            switch self {
            case .noKey: "The app needs a key to read your repository."
            case .badKey: "GitHub does not know that key. It may be incomplete, expired or deleted. A key starts with github_pat_ and is about 90 characters long."
            case .repositoryHidden: "The key is real, but it cannot see castaway. On GitHub, open the key and click Edit. Under Repository access, choose Only select repositories, then castaway. Save it there and try again."
            case .contentsHidden: "The key can see castaway, but may not download from it. On GitHub, open the key and click Edit. Under Permissions, add Contents with Read-only access. Save it there and try again."
            case .tooMany: "GitHub is limiting requests right now. Try again in an hour."
            case .github(let code): "GitHub answered with error \(code). Try again later."
            case .badDownload(let why): "The download was not usable (\(why)). Nothing was changed."
            case .blocked(let why): "macOS did not let the app replace itself (\(why)). In System Settings > Privacy & Security > App Management, turn on \(Updater.appName), then try again."
            }
        }
    }

    private static func request(_ url: URL, key: String?, accept: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let key { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return request
    }

    /// The answer, or nil if GitHub says this does not exist or is not allowed. It gives either answer for what a key may not see.
    private static func ask(_ path: String, key: String?) async throws -> Data? {
        let (data, response) = try await URLSession.shared.data(for: request(URL(string: "https://api.github.com/\(path)")!, key: key, accept: "application/vnd.github+json"))
        let http = response as? HTTPURLResponse
        switch http?.statusCode ?? 0 {
        case 200: return data
        case 401: throw Problem.badKey
        case 429: throw Problem.tooMany
        case 403 where http?.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0" || http?.value(forHTTPHeaderField: "retry-after") != nil: throw Problem.tooMany
        case 403, 404: return nil
        case let code: throw Problem.github(code)
        }
    }

    private static func newestAnswer(key: String?) async throws -> Data {
        guard let key else { // works only if the repository is ever made public; a private one looks missing
            guard let data = try? await ask("\(homes[0])/releases/latest", key: nil) else { throw Problem.noKey }
            return data
        }
        for home in homes { if let data = try await ask("\(home)/releases/latest", key: key) { return data } }
        for home in homes where try await ask(home, key: key) != nil { throw Problem.contentsHidden }
        throw Problem.repositoryHidden
    }

    private static func newest(key: String?) async throws -> Release {
        struct Answer: Decodable {
            struct Asset: Decodable { let name: String, url: URL, digest: String? }
            let tag_name: String, name: String?, assets: [Asset]
        }
        let answer = try JSONDecoder().decode(Answer.self, from: try await newestAnswer(key: key))
        guard let build = answer.tag_name.split(separator: "-").last.flatMap({ Int($0) }),
              let asset = answer.assets.first(where: { $0.name == "WiFiScreenShare.zip" }), asset.url.host == "api.github.com",
              let digest = asset.digest, digest.hasPrefix("sha256:") else { throw Problem.badDownload("the release is incomplete") }
        return Release(name: answer.name ?? answer.tag_name, build: build, asset: asset.url, sha256: String(digest.dropFirst(7)))
    }

    /// GitHub passes downloads on to a storage server, which must not get the key.
    private final class DropKey: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            var next = newRequest
            if next.url?.host != "api.github.com" { next.setValue(nil, forHTTPHeaderField: "Authorization") }
            completionHandler(next.url?.scheme == "https" ? next : nil)
        }
    }

    // MARK: Files

    private static func fetch(_ release: Release, key: String?) async throws -> URL {
        let (data, response) = try await URLSession.shared.data(for: request(release.asset, key: key, accept: "application/octet-stream"), delegate: DropKey())
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Problem.github(code) }
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == release.sha256 else { throw Problem.badDownload("it arrived damaged") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let zip = folder.appendingPathComponent("update.zip")
        try data.write(to: zip)
        try await Task.detached { try run("/usr/bin/ditto", "-x", "-k", zip.path, folder.path) }.value
        guard let app = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }),
              let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              info["CFBundleVersion"] as? String == String(release.build) else { throw Problem.badDownload("it is a different app") }
        do { try await Task.detached { try run("/usr/bin/codesign", "--verify", "--deep", "--strict", app.path) }.value }
        catch { throw Problem.badDownload("it is not intact") }
        return app
    }

    private nonisolated static func run(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Problem.badDownload("\(process.executableURL!.lastPathComponent) failed") }
    }

    /// Where the app belongs. macOS runs a fresh download from a hidden read-only copy, so that one moves to Applications.
    private static func home(for app: URL) -> URL {
        let here = Bundle.main.bundleURL, files = FileManager.default
        if !here.path.contains("/AppTranslocation/"), files.isWritableFile(atPath: here.deletingLastPathComponent().path) { return here }
        let everyone = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let folder = files.isWritableFile(atPath: everyone.path) ? everyone : files.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        return folder.appendingPathComponent(app.lastPathComponent, isDirectory: true)
    }

    private static func swapIn(_ app: URL) throws -> URL {
        let home = home(for: app), files = FileManager.default
        do {
            try files.createDirectory(at: home.deletingLastPathComponent(), withIntermediateDirectories: true)
            if files.fileExists(atPath: home.path) { _ = try files.replaceItemAt(home, withItemAt: app) } // puts the old one back if it fails
            else { try files.moveItem(at: app, to: home) }
        } catch { throw Problem.blocked(error.localizedDescription) }
        try? files.removeItem(at: app.deletingLastPathComponent())
        return home
    }

    /// Opens the new version once this one has quit and let go of its network ports.
    private static func reopen(_ app: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\"", "sh", String(getpid()), app.path]
        try process.run()
    }

    // MARK: The key

    // A file only this user can read. The keychain would ask for the Mac's password again after every
    // update, because the app is not signed with a paid Apple account.
    private static var keyFile: URL {
        URL.applicationSupportDirectory.appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.example.wifiscreenshare", isDirectory: true).appendingPathComponent("github-key")
    }
    private static var key: String? {
        (try? String(contentsOf: keyFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func save(_ key: String) throws {
        let files = FileManager.default
        try files.createDirectory(at: keyFile.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? files.removeItem(at: keyFile)
        guard files.createFile(atPath: keyFile.path, contents: Data(key.utf8), attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
    }
}

struct UpdateView: View {
    @ObservedObject var updater = Updater.shared
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Version \(updater.version) (\(String(updater.build)))").foregroundStyle(.secondary)
                Spacer()
                switch updater.state {
                case .checking: Text("Checking…").foregroundStyle(.secondary)
                case .installing: ProgressView().controlSize(.small); Text("Updating…").foregroundStyle(.secondary)
                case .ready(let release): Button("Update to \(release.name)") { Task { await updater.install(release) } }.buttonStyle(.borderedProminent)
                case .current: Text("Up to date").foregroundStyle(.secondary); checkButton
                default: checkButton
                }
            }
            if case .ready = updater.state {
                Text("The app closes and opens again by itself.").foregroundStyle(.secondary)
            }
            if case .failed(let why) = updater.state {
                Text(why).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 16) {
                    if let key = updater.refused {
                        Button("Fix it on GitHub") { NSWorkspace.shared.open(Updater.keysPage) }
                        Button("Try the key again") { Task { await updater.use(key: key) } }
                    }
                    Button("Use another key…") { updater.askForKey() }
                }.buttonStyle(.link)
            }
        }
        .font(.callout)
        .sheet(isPresented: Binding { updater.state == .needsKey } set: { if !$0 { updater.skipKey() } }) { keySheet }
    }

    private var keySheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Let the app get its updates").font(.headline)
            Text("Your GitHub repository is private, so the app needs a key to read it. You do this once a year.").fixedSize(horizontal: false, vertical: true)
            Text("1. Click Get a key. Under Repository access, choose Only select repositories, then castaway. Leave Contents on Read-only.").fixedSize(horizontal: false, vertical: true)
            Text("2. Click Generate token at the bottom, copy the key, and paste it here.").fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Get a key") { NSWorkspace.shared.open(Updater.newKeyPage) }
                SecureField("Paste the key", text: $key).textFieldStyle(.roundedBorder).onSubmit(save)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { updater.skipKey() }
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(key.isEmpty)
            }
        }.padding(20).frame(width: 400)
    }
    private var checkButton: some View { Button("Check for updates") { Task { await updater.check() } } }
    private func save() { let typed = key; key = ""; Task { await updater.use(key: typed) } }
}
