import Foundation
import Network

/// Takes photos from the browser extension. Listens on this Mac only. Websites cannot send anything: browsers
/// always say who is calling, and ask first before a website may use the X-Seq header, which is never granted.
final class PhotoLink: @unchecked Sendable {
    static let port: UInt16 = 47811
    private static let caller = "chrome-extension://pleihpoamagchncdigngfdnaefdnbmml"
    private static let largest = 80_000_000

    enum Message: Sendable { case photo(Data, step: Int), clear, beat(version: String?, inChrome: Bool) }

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
        switch request[1] {
        case "/photo?step=1", "/photo?step=2":
            return .message(.photo(data.subdata(in: end.upperBound..<end.upperBound + length), step: request[1].hasSuffix("1") ? 1 : 2), number)
        case "/clear": return .message(.clear, number)
        case "/beat": return .message(.beat(version: headers["x-version"], inChrome: headers["origin"] == caller), number)
        default: return .refuse
        }
    }

    /// Chrome gives our extension a fixed name. Firefox and Zen make one up for each person, or say "null".
    private static func isExtension(_ origin: String?) -> Bool {
        origin == caller || origin == "null" || origin?.hasPrefix("moz-extension://") == true
    }

    private static func answer(_ connection: NWConnection, _ status: String, _ text: String) {
        let reply = "HTTP/1.1 \(status)\r\nContent-Type: text/plain\r\nContent-Length: \(text.utf8.count)\r\nConnection: close\r\n\r\n\(text)"
        connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
