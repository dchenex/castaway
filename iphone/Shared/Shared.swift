import Foundation

/// The few values the app and its broadcast extension pass to each other.
enum Shared {
    /// What lets the app and its extensions share things. The version for a free Apple account has none, and only the Safari extension.
    static let group = (Bundle.main.object(forInfoDictionaryKey: "AppGroup") as? String).flatMap { $0.isEmpty ? nil : $0 }
    static let defaults = group.flatMap { UserDefaults(suiteName: $0) } ?? .standard

    /// Four digits that the TV's address must end with, so others on the Wi-Fi cannot watch.
    static var code: String {
        if let saved = defaults.string(forKey: "code") { return saved }
        return newCode()
    }
    @discardableResult static func newCode() -> String {
        let code = String(Int.random(in: 1000...9999))
        defaults.set(code, forKey: "code")
        return code
    }

    static func setCode(_ code: String) { defaults.set(code, forKey: "code") }

    /// Tests use another port, because a simulated iPhone shares the Mac's.
    static let usualPort = ProcessInfo.processInfo.environment["CASTAWAY_PORT"].flatMap(UInt16.init) ?? 8080

    static var port: Int {
        get { defaults.object(forKey: "port") as? Int ?? Int(usualPort) }
        set { defaults.set(newValue, forKey: "port") }
    }

    static func beat(viewers: Int) {
        defaults.set(viewers, forKey: "viewers")
        defaults.set(Date().timeIntervalSince1970, forKey: "beat")
    }
    static func clearBeat() { defaults.removeObject(forKey: "beat") }

    /// Number of TVs watching, or nil when nothing is being broadcast.
    static var viewers: Int? {
        Date().timeIntervalSince1970 - defaults.double(forKey: "beat") < 4 ? defaults.integer(forKey: "viewers") : nil
    }
}

/// The app and the broadcast use the same port, so that a TV's page works with both. The broadcast asks the app to let go of it.
enum Handover {
    private static let name = CFNotificationName("\(Shared.group ?? "castaway").handover" as CFString)
    nonisolated(unsafe) private static var action: () -> Void = {}

    static func ask() { CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), name, nil, nil, true) }

    static func listen(_ new: @escaping () -> Void) {
        action = new
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in Handover.action() },
                                        name.rawValue, nil, .deliverImmediately)
    }
}
