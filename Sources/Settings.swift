import AppKit
import SwiftUI

struct SettingsView: View {
    @AppStorage(Pref.island) private var island = true
    @AppStorage(Pref.hover) private var hover = true
    @AppStorage(Pref.gestures) private var gestures = true
    @AppStorage(Pref.cpuMenuBar) private var cpuMenuBar = true
    @AppStorage(Pref.cpuAlerts) private var cpuAlerts = true
    @AppStorage(Pref.power) private var power = true
    @AppStorage(Pref.calendar) private var calendar = false
    @AppStorage(Pref.reminders) private var reminders = false
    @AppStorage(Pref.sidePanel) private var sidePanel = "calendar"
    @AppStorage(Pref.hud) private var hud = false
    @State private var hudAllowed = HUDKeys.allowed

    var body: some View {
        Form {
            Section("Notch") {
                Toggle("Show the notch island", isOn: $island)
                Toggle("Open when the pointer is over it", isOn: $hover)
                Toggle(isOn: $gestures) {
                    Text("Trackpad gestures")
                    Text("With two fingers: down opens, up closes, sideways changes the song.")
                }
                Toggle("Show when the charger is connected or the battery is low", isOn: $power)
            }
            Section("CPU") {
                Toggle("Show CPU in the menu bar", isOn: $cpuMenuBar)
                Toggle(isOn: $cpuAlerts) {
                    Text("Warn me when the Mac is busy")
                    Text("Appears in the notch when CPU stays above \(Int(CPUMonitor.highLoad))%, with the busiest process.")
                }
            }
            Section("Right side of Home") {
                Picker("Show", selection: $sidePanel) {
                    Text("Calendar").tag("calendar")
                    Text("Song lyrics").tag("lyrics")
                }
                .pickerStyle(.segmented)
                Text("Lyrics come from lrclib.net. Flexi sends it the song's title, artist and length.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Calendar") {
                Toggle("Show calendar events", isOn: $calendar)
                Toggle("Show reminders", isOn: $reminders)
            }
            Section("Volume and brightness") {
                Toggle(isOn: $hud) {
                    Text("Show volume and brightness in the notch")
                    Text("Replaces the macOS pop-up. Needs the Accessibility permission, to see those keys.")
                }
                if hud && !hudAllowed {
                    HStack {
                        Text("Flexi isn't allowed yet.").foregroundStyle(.secondary)
                        Spacer()
                        Button("Open System Settings") { openPrivacySettings("Accessibility") }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 560)
        .onChange(of: hud) { _, on in if on && !HUDKeys.allowed { HUDKeys.askForPermission() } }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in hudAllowed = HUDKeys.allowed }
    }
}

final class SettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    func open() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "Flexi Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ n: Notification) { window = nil }
}
