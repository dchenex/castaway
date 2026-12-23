import CryptoKit
import Foundation
import Network

/// The sign-in file that Google Cloud gives you for a "Desktop app" client.
struct GoogleClient: Codable, Equatable {
    var id: String, secret: String

    init?(json: Data) {
        struct File: Decodable { struct Installed: Decodable { let client_id: String, client_secret: String }; let installed: Installed }
        guard let file = try? JSONDecoder().decode(File.self, from: json) else { return nil }
        id = file.installed.client_id; secret = file.installed.client_secret
    }
}

struct GoogleError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// Signs in, lets the person pick photos on Google's own page, and fetches TV-sized copies.
/// Only the photos they pick can be read. The sign-in is kept in memory and ends with the app.
actor GooglePhotos {
    struct Endpoints: Sendable {
        var signIn = "https://accounts.google.com/o/oauth2/v2/auth"
        var token = "https://oauth2.googleapis.com/token"
        var picker = "https://photospicker.googleapis.com/v1"
    }

    /// Copies wait here while they are on show. Emptied when the show ends and when the app starts or quits.
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WiFiScreenShare-photos", isDirectory: true)
    static func emptyFolder() { try? FileManager.default.removeItem(at: folder) }

    private let client: GoogleClient, endpoints: Endpoints
    private let open: @Sendable (URL) -> Void
    private let web = URLSession(configuration: .ephemeral) // leaves nothing in a web cache
    private var token: (value: String, expires: Date)?
    private var session: String?
    private var links: [String: String] = [:]

    init(client: GoogleClient, endpoints: Endpoints = Endpoints(), open: @escaping @Sendable (URL) -> Void) {
        self.client = client; self.endpoints = endpoints; self.open = open
    }

    // MARK: Picking

    /// Returns the ids of the photos picked, in order.
    func pick() async throws -> [String] {
        struct Session: Decodable {
            struct Polling: Decodable { let pollInterval: String?, timeoutIn: String? }
            let id: String?, pickerUri: String?, pollingConfig: Polling?, mediaItemsSet: Bool?
        }
        await finish()
        try await signIn()
        let made: Session = try await call("POST", "/sessions")
        guard let id = made.id, let page = made.pickerUri.flatMap({ URL(string: $0 + "/autoclose") }) else { throw GoogleError("Google Photos did not open.") }
        session = id
        open(page)

        func seconds(_ text: String?) -> Double? { text.flatMap { Double($0.replacingOccurrences(of: "s", with: "")) } }
        let deadline = Date().addingTimeInterval(min(seconds(made.pollingConfig?.timeoutIn) ?? 600, 1800))
        var pause = max(1, seconds(made.pollingConfig?.pollInterval) ?? 5)
        while true {
            try await Task.sleep(for: .seconds(pause))
            let now: Session = try await call("GET", "/sessions/\(id)")
            if now.mediaItemsSet == true { break }
            pause = max(1, seconds(now.pollingConfig?.pollInterval) ?? pause)
            if Date() > deadline { throw GoogleError("No photos were picked in time.") }
        }
        return try await list()
    }

    /// The links Google gives work for an hour, so this runs again when one stops working.
    private func list() async throws -> [String] {
        struct Page: Decodable {
            struct Item: Decodable { struct File: Decodable { let baseUrl: String }; let id: String, type: String?, mediaFile: File }
            let mediaItems: [Item]?, nextPageToken: String?
        }
        guard let session else { throw GoogleError("The photo selection has ended.") }
        var order: [String] = [], next: String?
        repeat {
            var query = [("sessionId", session), ("pageSize", "100")]
            if let next { query.append(("pageToken", next)) }
            let page: Page = try await call("GET", "/mediaItems", query)
            for item in page.mediaItems ?? [] where item.type != "VIDEO" { links[item.id] = item.mediaFile.baseUrl; order.append(item.id) }
            next = page.nextPageToken.flatMap { $0.isEmpty ? nil : $0 }
        } while next != nil
        return order
    }

    enum Size: String, Sendable { case tv = "=w3840-h2160", thumbnail = "=w400-h400" }

    /// A copy that fits a 4K screen, a few megabytes instead of the whole original, or a small one.
    func photo(_ id: String, size: Size = .tv) async throws -> Data {
        let name = SHA256.hash(data: Data((id + size.rawValue).utf8)).map { String(format: "%02x", $0) }.joined()
        let file = Self.folder.appendingPathComponent(name)
        if let saved = try? Data(contentsOf: file) { return saved }
        for attempt in 0..<2 {
            guard let link = links[id], let url = URL(string: link + size.rawValue) else { break }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
            let (data, response) = try await web.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 200 {
                try Task.checkCancellation()
                if session != nil {
                    try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    try? data.write(to: file)
                }
                return data
            }
            if attempt == 0 { _ = try await list() }
        }
        throw GoogleError("Google Photos did not send this photo.")
    }

    /// Forgets the selection, here and at Google.
    func finish() async {
        let old = session
        session = nil; links = [:]
        Self.emptyFolder()
        if let old { _ = try? await send("DELETE", "/sessions/\(old)", []) }
    }

    // MARK: Requests

    private func call<T: Decodable>(_ method: String, _ path: String, _ query: [(String, String)] = []) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await send(method, path, query))
    }

    private func send(_ method: String, _ path: String, _ query: [(String, String)]) async throws -> Data {
        var url = URLComponents(string: endpoints.picker + path)!
        if !query.isEmpty { url.percentEncodedQuery = Self.encode(query) }
        var request = URLRequest(url: url.url!)
        request.httpMethod = method
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        if method == "POST" { request.httpBody = Data("{}".utf8); request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await web.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            struct Failure: Decodable { struct Detail: Decodable { let message: String? }; let error: Detail? }
            let detail = (try? JSONDecoder().decode(Failure.self, from: data))?.error?.message
            throw GoogleError("Google Photos said: \(detail ?? "error \(status)")")
        }
        return data
    }

    // MARK: Sign-in

    private func accessToken() async throws -> String {
        if let token, token.expires > Date() { return token.value }
        throw GoogleError("The Google sign-in has run out. Pick the photos again.")
    }

    private func signIn() async throws {
        if let token, token.expires > Date().addingTimeInterval(900) { return }
        let verifier = Self.random(), state = Self.random()
        let answer = try LoopbackAnswer()
        let redirect = "http://127.0.0.1:\(try await answer.start())"
        defer { answer.stop() }
        var page = URLComponents(string: endpoints.signIn)!
        page.percentEncodedQuery = Self.encode([
            ("client_id", client.id), ("redirect_uri", redirect), ("response_type", "code"), ("state", state),
            ("scope", "https://www.googleapis.com/auth/photospicker.mediaitems.readonly"),
            ("code_challenge", Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))), ("code_challenge_method", "S256"),
        ])
        open(page.url!)
        let reply = try await answer.wait(seconds: 300)
        guard reply["state"] == state, let code = reply["code"] else {
            throw GoogleError(reply["error"] == "access_denied" ? "Google sign-in was cancelled." : "Google sign-in did not finish.")
        }
        var request = URLRequest(url: URL(string: endpoints.token)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.encode([("client_id", client.id), ("client_secret", client.secret), ("code", code), ("code_verifier", verifier),
                                             ("grant_type", "authorization_code"), ("redirect_uri", redirect)]).utf8)
        struct Token: Decodable { let access_token: String, expires_in: Double? }
        let (data, _) = try await web.data(for: request)
        guard let new = try? JSONDecoder().decode(Token.self, from: data) else { throw GoogleError("Google refused the sign-in. Check the client file.") }
        token = (new.access_token, Date().addingTimeInterval((new.expires_in ?? 3600) - 60))
    }

    /// Unlike URLComponents, this also encodes "+", which servers would read as a space.
    private static func encode(_ fields: [(String, String)]) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: plain)!)" }.joined(separator: "&")
    }

    private static func random() -> String { base64URL(Data((0..<32).map { _ in UInt8.random(in: 0...255) })) }
    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// Listens on this Mac only, for the one request with which the browser returns from sign-in.
private final class LoopbackAnswer: @unchecked Sendable {
    private let listener: NWListener, queue = DispatchQueue(label: "sign-in")
    private let replies: AsyncStream<[String: String]>, sink: AsyncStream<[String: String]>.Continuation

    init() throws {
        let options = NWParameters.tcp
        options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: options)
        (replies, sink) = AsyncStream.makeStream()
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [queue, sink] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                let line = String(decoding: data ?? Data(), as: UTF8.self).prefix { $0 != "\r" && $0 != "\r\n" }.split(separator: " ")
                var fields: [String: String] = [:]
                if line.count > 1 { for item in URLComponents(string: String(line[1]))?.queryItems ?? [] { fields[item.name] = item.value } }
                let done = fields["code"] != nil || fields["error"] != nil
                let text = done ? "<h2>You can close this tab.</h2>Go back to Wi-Fi Screen Share." : ""
                let reply = "HTTP/1.1 \(done ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(text.utf8.count)\r\nConnection: close\r\n\r\n\(text)"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                if done { sink.yield(fields) }
            }
        }
        return try await withCheckedThrowingContinuation { done in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: listener.stateUpdateHandler = nil; done.resume(returning: listener.port!.rawValue)
                case .failed(let error): listener.stateUpdateHandler = nil; done.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func wait(seconds: Double) async throws -> [String: String] {
        queue.asyncAfter(deadline: .now() + seconds) { [sink] in sink.finish() }
        for await reply in replies { return reply }
        try Task.checkCancellation()
        throw GoogleError("Google sign-in took too long.")
    }

    func stop() { listener.cancel(); sink.finish() }
}
