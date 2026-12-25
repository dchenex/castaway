import Foundation

extension LGTV {
    /// What `find` does on the Mac: every LG TV on this Wi-Fi. Takes about four seconds.
    static func scan() -> (found: [TVs.TV], blocked: Bool) {
        guard let own = wifiAddress(), let dot = own.lastIndex(of: ".") else { return ([], false) }
        let hosts = (1...254).map { "\(own[...dot])\($0)" }.filter { $0 != own }
        let (open, refused) = PortScan.open(hosts, ports: [3001, 3000]) // where LG TVs take orders
        let tvs = open.compactMap { host, ports -> TVs.TV? in
            // Asked alone, the way the standard says for one device, and then the way everybody is asked.
            for to in ["\(host):1900\r\n", "239.255.255.250:1900\r\nMX: 1\r\n"] {
                let question = "M-SEARCH * HTTP/1.1\r\nHOST: \(to)MAN: \"ssdp:discover\"\r\nST: \(service)\r\n\r\n"
                if let tv = PortScan.ask(host, port: 1900, question).flatMap({ read($0, from: host) }) { return tv }
            }
            // It did not say what it is. Newer LG TVs have the first port; anything might have only the second.
            guard ports.contains(3001) else { return nil }
            return TVs.TV(id: host, kind: .lg, name: open.count > 1 ? "LG TV (\(host))" : "LG TV", host: host, key: nil)
        }
        return (tvs, refused)
    }
}

/// The TV that was picked last, so that sharing can open the page on it without being asked.
enum UsualTV {
    static var id: String? {
        get { Shared.defaults.string(forKey: "usualTV") }
        set { Shared.defaults.set(newValue, forKey: "usualTV") }
    }

    /// Opens the page there, unless a TV is watching by then: one that already has the page comes back by itself in two seconds.
    static func open(port: UInt16, server: StreamServer) {
        guard let id, let data = Shared.defaults.data(forKey: "tvs"), let all = try? JSONDecoder().decode([TVs.TV].self, from: data),
              let tv = all.first(where: { $0.id == id }), tv.key != nil else { return }
        let path = ":\(port)/\(Shared.code)"
        Task { [weak server] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard let server, server.viewerCount == 0 else { return }
            try? await LGTV(host: tv.host, key: tv.key).open(path: path) { _ in }
        }
    }
}
