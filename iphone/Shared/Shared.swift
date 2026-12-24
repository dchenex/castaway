import Foundation

/// The few things the app remembers.
enum Shared {
    static let defaults = UserDefaults.standard

    /// Four digits that the TV's address must end with, so others on the Wi-Fi cannot watch.
    static var code: String {
        if let set = ProcessInfo.processInfo.environment["CASTAWAY_CODE"] { return set } // tests
        if let saved = defaults.string(forKey: "code") { return saved }
        let new = String(Int.random(in: 1000...9999))
        setCode(new)
        return new
    }
    static func setCode(_ code: String) { defaults.set(code, forKey: "code") }

    /// Tests use another port, because a simulated iPhone shares the Mac's.
    static let usualPort = ProcessInfo.processInfo.environment["CASTAWAY_PORT"].flatMap(UInt16.init) ?? 8080

    static var port: Int {
        get { defaults.object(forKey: "port") as? Int ?? Int(usualPort) }
        set { defaults.set(newValue, forKey: "port") }
    }

    /// Whether photos opened in Safari go to the TV.
    static var followsSafari: Bool {
        get { defaults.object(forKey: "followsSafari") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "followsSafari") }
    }
}
