import Foundation
#if canImport(Darwin)
import Darwin
private let streamSocket = SOCK_STREAM, datagramSocket = SOCK_DGRAM
#else
import Glibc
private let streamSocket = Int32(SOCK_STREAM.rawValue), datagramSocket = Int32(SOCK_DGRAM.rawValue)
#endif

/// Looks for devices by knocking on each address of the network. iOS reserves the usual way, asking all
/// of them at once, for apps with a special permission from Apple.
enum PortScan {
    /// Which of these hosts answer on which of these ports. `refused` means iOS stopped every single try,
    /// as it does until someone allows the app to use the local network.
    static func open(_ hosts: [String], ports: [UInt16], wait: Double = 0.8) -> (found: [String: Set<UInt16>], refused: Bool) {
        var found: [String: Set<UInt16>] = [:], tries = 0, refusals = 0
        let doors = hosts.flatMap { host in ports.map { (host, $0) } }
        for from in stride(from: 0, to: doors.count, by: 100) { // an app may not have many more open at once
            var waiting: [pollfd] = [], owners: [(String, UInt16)] = []
            for (host, port) in doors[from..<min(from + 100, doors.count)] {
                let fd = socket(AF_INET, streamSocket, 0)
                guard fd >= 0 else { continue }
                _ = fcntl(fd, F_SETFL, O_NONBLOCK)
                tries += 1
                if withAddress(host, port, { connect(fd, $0, $1) }) == 0 { found[host, default: []].insert(port); close(fd) }
                else if errno == EINPROGRESS { waiting.append(pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)); owners.append((host, port)) }
                else { if errno == EHOSTUNREACH || errno == EPERM { refusals += 1 }; close(fd) }
            }
            let end = Date().addingTimeInterval(wait)
            var left = waiting.count
            while left > 0, end.timeIntervalSinceNow > 0 {
                guard poll(&waiting, nfds_t(waiting.count), Int32(max(1, end.timeIntervalSinceNow * 1000))) > 0 else { continue }
                for i in waiting.indices where waiting[i].fd >= 0 && waiting[i].revents != 0 {
                    var problem: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
                    getsockopt(waiting[i].fd, SOL_SOCKET, SO_ERROR, &problem, &size)
                    if problem == 0 { found[owners[i].0, default: []].insert(owners[i].1) }
                    close(waiting[i].fd); waiting[i].fd = -1; left -= 1
                }
            }
            for one in waiting where one.fd >= 0 { close(one.fd) }
        }
        return (found, tries > 0 && refusals == tries)
    }

    /// Sends one message to one device and returns its answer.
    static func ask(_ host: String, port: UInt16, _ question: String, tries: Int = 3) -> String? {
        let fd = socket(AF_INET, datagramSocket, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var wait = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        let bytes = [UInt8](question.utf8)
        for _ in 0..<tries { // Wi-Fi loses some
            _ = withAddress(host, port) { sendto(fd, bytes, bytes.count, 0, $0, $1) }
            var buffer = [UInt8](repeating: 0, count: 4096)
            let n = recv(fd, &buffer, buffer.count, 0)
            if n > 0 { return String(decoding: buffer[0..<n], as: UTF8.self) }
        }
        return nil
    }

    private static func withAddress<T>(_ host: String, _ port: UInt16, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        var to = sockaddr_in()
        to.sin_family = sa_family_t(AF_INET); to.sin_port = port.bigEndian; to.sin_addr.s_addr = inet_addr(host)
        return withUnsafePointer(to: &to) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }
}
