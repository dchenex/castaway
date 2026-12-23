import Foundation

/// The few values the app and its broadcast extension pass to each other.
enum Shared {
    private static let defaults = UserDefaults(suiteName: Bundle.main.object(forInfoDictionaryKey: "AppGroup") as? String) ?? .standard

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

    static var port: Int {
        get { defaults.object(forKey: "port") as? Int ?? 8080 }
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
