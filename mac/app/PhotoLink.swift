import Foundation
import Network

/// Takes photos from the browser extension. Listens on this Mac only. Websites cannot send anything: browsers
/// always say who is calling, and ask first before a website may use the X-Seq header, which is never granted.
final class PhotoLink: @unchecked Sendable {
    #if os(iOS)
    static let port: UInt16 = 47813 // not the Mac's, which an iPhone simulator would run into
    #else
    static let port: UInt16 = 47811
    #endif
    private static let caller = "chrome-extension://pleihpoamagchncdigngfdnaefdnbmml"
    private static let largest = 80_000_000

    enum Message: Sendable { 
        case photo(Data, step: Int, ahead: Bool, row: Bool), clear, beat(version: String?, isChromium: Bool)
        case hold(Bool?) // on, off, or only asking
        case view(CGRect?), film(Film), filmEnd, want, bytes(Data, from: Int64)
        #if os(iOS)
        case note(String) // what the extension in Safari says about itself
        #endif
    }

    private let listener: NWListener, queue = DispatchQueue(label: "photo-link")
    private let handle: @Sendable (Message, Int) async -> String

    /// `handle` gets each message with its number, and returns the answer for the extension.
    init(handle: @escaping @Sendable (Message, Int) async -> String, failed: @escaping @Sendable (String) -> Void) throws {
        self.handle = handle
        let options = NWParameters.tcp
        options.allowLocalEndpointReuse = true
        options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        listener = try NWListener(using: options)
        listener.newConnectionHandler = { [weak self, queue] connection in
            connection.start(queue: queue)
            self?.read(connection, Data())
        }
        listener.stateUpdateHandler = { if case .failed(let error) = $0 { failed("\(error)") } }
        listener.start(queue: queue)
    }

    private func read(_ connection: NWConnection, _ so_far: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
            guard let self else { return connection.cancel() }
            let all = so_far + (data ?? Data())
            switch Self.parse(all) {
            case .more where !done && error == nil: self.read(connection, all)
            case .more, .refuse: Self.answer(connection, "403 Forbidden", "")
            case .message(let message, let number):
                Task { Self.answer(connection, "200 OK", await self.handle(message, number)) }
            }
        }
    }

    private enum Parsed { case more, refuse, message(Message, Int) }

    private static func parse(_ data: Data) -> Parsed {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return data.count > 32_768 ? .refuse : .more }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let request = lines[0].split(separator: " ")
        guard request.count == 3, request[0] == "POST", isExtension(headers["origin"]), headers["host"] == "127.0.0.1:\(port)",
              let length = Int(headers["content-length"] ?? "0"), (0...largest).contains(length),
              let number = Int(headers["x-seq"] ?? "") else { return .refuse }
        guard data.count - end.upperBound >= length else { return .more }
        let body = data.subdata(in: end.upperBound..<end.upperBound + length)
        switch request[1] {
        case let path where path.hasPrefix("/photo?step="):
            guard let step = path.dropFirst(12).first?.wholeNumberValue, (1...3).contains(step) else { return .refuse }
            return .message(.photo(body, step: step, ahead: path.hasSuffix("&ahead"), row: path.hasSuffix("&row")), number)
        case "/view":
            let part = String(decoding: body, as: UTF8.self).split(separator: ",").compactMap { Double($0) }
            guard part.count == 4, part.allSatisfy({ (0...1).contains($0) }), part[2] > 0, part[3] > 0 else { return .message(.view(nil), number) }
            return .message(.view(CGRect(x: part[0], y: part[1], width: part[2], height: part[3])), number)
        case "/film":
            guard let film = try? JSONDecoder().decode(Film.self, from: body), film.size > 0, film.time >= 0, film.rate > 0 else { return .refuse }
            return .message(.film(film), number)
        case "/hold": return .message(.hold(body.isEmpty ? nil : body == Data("on".utf8)), number)
        case "/film-end": return .message(.filmEnd, number)
        case "/want": return .message(.want, number)
        case let path where path.hasPrefix("/bytes?from="):
            guard let from = Int64(path.dropFirst(12)) else { return .refuse }
            return .message(.bytes(body, from: from), number)
        #if os(iOS)
        case "/note": return .message(.note(String(decoding: body.prefix(6000), as: UTF8.self)), number)
        #endif
        case "/clear": return .message(.clear, number)
        case "/beat": return .message(.beat(version: headers["x-version"], isChromium: headers["origin"] == caller), number)
        default: return .refuse
        }
    }

    /// Chrome gives our extension a fixed name. Firefox and Zen make one up for each person, or say "null".
    private static func isExtension(_ origin: String?) -> Bool {
        #if os(iOS)
        if origin?.hasPrefix("safari-web-extension://") == true { return true }
        #endif
        return origin == caller || origin == "null" || origin?.hasPrefix("moz-extension://") == true
    }

    private static func answer(_ connection: NWConnection, _ status: String, _ text: String) {
        let reply = "HTTP/1.1 \(status)\r\nContent-Type: text/plain\r\nContent-Length: \(text.utf8.count)\r\nConnection: close\r\n\r\n\(text)"
        connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
