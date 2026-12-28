import Foundation

/// Settings, stored in UserDefaults. Anything that needs a macOS permission starts off.
enum Pref {
    static let island = "showIsland"
    static let hover = "openOnHover"
    static let gestures = "gestures"
    static let cpuMenuBar = "cpuInMenuBar"
    static let cpuAlerts = "cpuAlerts"
    static let power = "chargingActivity"
    static let calendar = "calendar"
    static let reminders = "reminders"
    static let sidePanel = "sidePanel"      // "calendar" or "lyrics"
    static let hud = "hudReplacement"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            island: true, hover: true, gestures: true, cpuMenuBar: true, cpuAlerts: true, power: true,
            calendar: false, reminders: false, hud: false, sidePanel: "calendar"])
    }
    static func on(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
}
