import Foundation

/// This device's address on the Wi-Fi network (iPhones and iPads always call it "en0").
func wifiAddress(interface: String = "en0") -> String? {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return nil }
    defer { freeifaddrs(list) }
    var next = list
    while let entry = next?.pointee {
        next = entry.ifa_next
        guard String(cString: entry.ifa_name) == interface,
              let address = entry.ifa_addr, Int32(address.pointee.sa_family) == AF_INET else { continue }
        var host = [CChar](repeating: 0, count: 64)
        if getnameinfo(address, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
            return String(cString: host)
        }
    }
    return nil
}
