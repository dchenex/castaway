import Foundation
import Network

/// Finds TVs on this network and opens the sharing page on them. LG TVs so far; add other makes as a `Kind`.
@MainActor
final class TVs: ObservableObject {
    enum Kind: String, Codable { case lg }
    struct TV: Identifiable, Codable, Equatable {
        let id: String
        var kind: Kind, name: String, host: String
        var key: String? // the TV hands this out once someone allows the app on it
    }

    @Published private(set) var list: [TV]
    @Published private(set) var notes: [String: String] = [:]
    @Published private(set) var busy: Set<String> = []
    @Published private(set) var isBlocked = false // macOS asks before an app may look around the network
    /// Whether to close the TV's browser before opening the page. An older Castaway page may be in front, with the new one behind it.
    var closesBrowserFirst = false
    /// Called with why a TV would not close its browser before opening the page, or nil if it did.
    var closed: (String?) -> Void = { _ in }
    private let store: UserDefaults
    private var timer: Timer?

    init(store: UserDefaults = .standard) {
        self.store = store
        list = store.data(forKey: "tvs").flatMap { try? JSONDecoder().decode([TV].self, from: $0) } ?? []
    }

    /// Looks for TVs now and every 15 seconds.
    func start() {
        stop()
        search()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in Task { @MainActor in self?.search() } }
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func search() {
        Thread.detachNewThread {
            #if os(iOS) // where asking the whole network at once needs a permission from Apple
            let (tvs, blocked) = LGTV.scan()
            #else
            let (tvs, blocked) = LGTV.find()
            #endif
            Task { @MainActor [weak self] in
                if self?.isBlocked != blocked { self?.isBlocked = blocked }
                for tv in tvs { self?.found(tv) }
            }
        }
    }

    private func found(_ tv: TV) {
        if let i = list.firstIndex(where: { $0.id == tv.id }) {
            guard list[i].host != tv.host || list[i].name != tv.name else { return }
            list[i].host = tv.host; list[i].name = tv.name // keeps the permission when the TV's address changes
        } else if let i = list.firstIndex(where: { $0.host == tv.host && ($0.id == $0.host || tv.id == tv.host) }) {
            guard tv.id != tv.host else { return } // the same TV, which did not say its name this time
            let key = list[i].key
            list[i] = tv; list[i].key = key
        } else { list.append(tv); list.sort { $0.name < $1.name } }
        save()
    }

    /// Only TVs that have allowed this app are remembered.
    private func save() { store.set(try? JSONEncoder().encode(list.filter { $0.key != nil }), forKey: "tvs") }

    /// Opens the page on the TV. `path` is what follows this Mac's own address, such as ":8080/1234".
    func send(_ tv: TV, path: String, opened: String = "Opened. Press OK on the TV remote for full screen, which also keeps its screen saver away.") {
        guard busy.insert(tv.id).inserted else { return }
        notes[tv.id] = "Connecting…"
        Task {
            do {
                try await LGTV(host: tv.host, key: tv.key).open(path: path, closingFirst: closesBrowserFirst) { event in
                    Task { @MainActor in
                        switch event {
                        case .asking: self.notes[tv.id] = "Choose Allow or Accept on the TV. You only do this once."
                        case .closed(let problem): self.closed(problem)
                        case .allowed(let key):
                            if let i = self.list.firstIndex(where: { $0.id == tv.id }) { self.list[i].key = key; self.save() }
                        }
                    }
                }
                notes[tv.id] = opened
            } catch { notes[tv.id] = (error as? LGTV.Trouble)?.text ?? "That did not work: \(error.localizedDescription)" }
            busy.remove(tv.id)
        }
    }
}

/// Talks to LG's webOS TVs, the way LG's own phone apps do.
final class LGTV {
    struct Trouble: Error { let text: String }
    enum Event { case asking, allowed(String), closed(String?) } // `closed`: why the TV's browser was not closed first

    private let host: String, key: String?
    private let queue = DispatchQueue(label: "lg")
    private var link: NWConnection?

    init(host: String, key: String?) { self.host = host; self.key = key }

    func open(path: String, closingFirst: Bool = false, event: @escaping (Event) -> Void) async throws {
        defer { link?.cancel() }
        do { try await connect(secure: true) } catch { try await connect(secure: false) } // older TVs have only the second
        guard let mine = myAddress else { throw Trouble(text: "Could not tell this device's address on that network.") }
        var hello = Self.hello
        if let key { hello["client-key"] = key }
        try await send(["type": "register", "id": "hello", "payload": hello])
        var asked = false
        while true { // the TV first says that it is asking, then what the person chose
            let answer = try await receive(within: 60, else: "Nobody allowed it on the TV. Try again.")
            let payload = answer["payload"] as? [String: Any]
            if answer["type"] as? String == "registered" {
                if let key = payload?["client-key"] as? String { event(.allowed(key)) }
                break
            }
            if answer["type"] as? String == "error" {
                let reason = answer["error"] as? String ?? "no reason given"
                throw Trouble(text: asked ? "Not allowed on the TV (\(reason)). Try again, and choose Allow or Accept on the TV."
                    : "The TV refused without asking you. It said: \(reason)")
            }
            if payload?["pairingType"] != nil { asked = true; event(.asking) }
        }
        if closingFirst { // some TVs do not allow this; then the browser stays open
            try await send(["type": "request", "id": "close", "uri": "ssap://system.launcher/close", "payload": ["id": "com.webos.app.browser"]])
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
        let page = "http://\(mine)\(path)"
        // Two ways to say the same thing, in case a TV does not take the first.
        let ways: [(String, [String: Any])] = [("system.launcher/open", ["target": page]),
                                               ("com.webos.applicationManager/launch", ["id": "com.webos.app.browser", "params": ["target": page]])]
        var reasons: [String] = []
        for (uri, payload) in ways {
            try await send(["type": "request", "id": uri, "uri": "ssap://\(uri)", "payload": payload])
            var answer: [String: Any]
            repeat {
                answer = try await receive(within: 10, else: "The TV did not answer.")
                if answer["id"] as? String == "close" { event(.closed(answer["error"] as? String)) }
            } while answer["id"] as? String != uri
            let result = answer["payload"] as? [String: Any]
            if answer["type"] as? String != "error", result?["returnValue"] as? Bool != false { return }
            reasons.append(answer["error"] as? String ?? result?["errorText"] as? String ?? "no reason given")
        }
        throw Trouble(text: "The TV would not open its browser. It said: \(reasons.joined(separator: "; "))")
    }

    /// This Mac's address as the TV sees it, so the right one is sent when there are several.
    private var myAddress: String? {
        guard case .hostPort(let host, _)? = link?.currentPath?.localEndpoint else { return nil }
        return "\(host)".split(separator: "%").first.map(String.init)
    }

    private func connect(secure: Bool) async throws {
        let web = NWProtocolWebSocket.Options()
        web.autoReplyPing = true
        var tls: NWProtocolTLS.Options?
        if secure {
            let options = NWProtocolTLS.Options()
            // LG TVs sign their own certificates, so there is nothing to check it against.
            sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, _, done in done(true) }, queue)
            tls = options
        }
        let settings = NWParameters(tls: tls)
        settings.defaultProtocolStack.applicationProtocols.insert(web, at: 0)
        guard let url = URL(string: secure ? "wss://\(host):3001/" : "ws://\(host):3000/") else { throw Trouble(text: "Bad TV address.") }
        let new = NWConnection(to: .url(url), using: settings)
        link?.cancel(); link = new
        let off = Trouble(text: "The TV did not answer. Is it on, and on the same network?")
        try await once(within: 5, else: off) { finish in
            new.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(.success(()))
                case .failed, .waiting, .cancelled: finish(.failure(off))
                default: break
                }
            }
            new.start(queue: self.queue)
        }
    }

    private func send(_ message: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        link?.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
    }

    private func receive(within seconds: Double, else late: String) async throws -> [String: Any] {
        let data: Data = try await once(within: seconds, else: Trouble(text: late)) { finish in
            self.link?.receiveMessage { data, _, _, error in
                if let data, !data.isEmpty { finish(.success(data)) }
                else { finish(.failure(error ?? Trouble(text: "The TV closed the connection. Try again."))) }
            }
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// Waits for one answer, or gives up after a while.
    private func once<T>(within seconds: Double, else late: Error, _ body: @escaping (@escaping (Result<T, Error>) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { (answer: CheckedContinuation<T, Error>) in
            queue.async {
                var done = false // only touched on `queue`
                let finish: (Result<T, Error>) -> Void = { result in
                    guard !done else { return }
                    done = true; answer.resume(with: result)
                }
                self.queue.asyncAfter(deadline: .now() + seconds) { finish(.failure(late)) }
                body(finish)
            }
        }
    }

    // MARK: Finding

    /// Asks the network for LG TVs and collects answers for three seconds. Waits for them.
    static func find() -> (found: [TVs.TV], blocked: Bool) {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return ([], false) }
        defer { close(fd) }
        var wait = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var group = sockaddr_in()
        group.sin_family = sa_family_t(AF_INET); group.sin_port = UInt16(1900).bigEndian; group.sin_addr.s_addr = inet_addr("239.255.255.250")
        let question = [UInt8]("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: \(service)\r\n\r\n".utf8)
        var found: [String: TVs.TV] = [:]
        let end = Date().addingTimeInterval(3)
        var asked = 0, sent = false, refused = false
        while Date() < end {
            if asked < 2 { // twice, because Wi-Fi loses some
                asked += 1
                for own in localAddresses() {
                    var interface = in_addr(s_addr: inet_addr(own))
                    setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &interface, socklen_t(MemoryLayout<in_addr>.size))
                    withUnsafePointer(to: &group) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            if sendto(fd, question, question.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) > 0 { sent = true }
                            else if errno == EHOSTUNREACH { refused = true } // what macOS answers without permission
                        }
                    }
                }
            }
            var buffer = [UInt8](repeating: 0, count: 4096), from = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &size) }
            }
            guard n > 0, let tv = read(String(decoding: buffer[0..<n], as: UTF8.self), from: String(cString: inet_ntoa(from.sin_addr))) else { continue }
            found[tv.id] = tv
        }
        return (Array(found.values), refused && !sent)
    }

    static let service = "urn:lge-com:service:webos-second-screen:1"

    static func read(_ reply: String, from host: String) -> TVs.TV? {
        var fields: [String: String] = [:]
        for line in reply.split(whereSeparator: \.isNewline).dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            fields[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard fields["st"] == service else { return nil }
        let id = fields["usn"]?.components(separatedBy: "::").first ?? host
        let name = fields["dlnadevicename.lge.com"]?.removingPercentEncoding?.replacingOccurrences(of: "[LG]", with: "LG")
        return TVs.TV(id: id, kind: .lg, name: name.flatMap { $0.isEmpty ? nil : String($0.prefix(60)) } ?? "LG TV", host: host, key: nil)
    }

    // MARK: Introduction

    /// Only asks to open things. Many projects sign this with LG's old test certificate, but newer TVs refuse
    /// that without asking anyone ("403 Pairing rejected: blacklisted certificate detected").
    private static let hello: [String: Any] = [
        "forcePairing": false, "pairingType": "PROMPT",
        "manifest": ["manifestVersion": 1, "appVersion": "1.0", "permissions": ["LAUNCH", "LAUNCH_WEBAPP"]] as [String: Any],
    ]
}

/// This Mac's addresses on Wi-Fi and Ethernet.
func localAddresses() -> [String] {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return [] }
    defer { freeifaddrs(list) }
    var found: [String] = [], next = list
    while let entry = next?.pointee {
        next = entry.ifa_next
        guard String(cString: entry.ifa_name).hasPrefix("en"), entry.ifa_flags & UInt32(IFF_UP) != 0,
              let address = entry.ifa_addr, Int32(address.pointee.sa_family) == AF_INET else { continue }
        var host = [CChar](repeating: 0, count: 64)
        if getnameinfo(address, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
            let text = String(cString: host)
            if !text.hasPrefix("169.254.") { found.append(text) }
        }
    }
    return found
}
