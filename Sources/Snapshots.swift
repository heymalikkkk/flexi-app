import AppKit
import SwiftUI

/// Draws the island in each state using made-up data only.
@MainActor func renderSnapshots(to dir: URL) {
    func sample() -> Model {
        let m = Model()
        m.usage.limits = [Limit(name: "Session (5 hr)", percent: 42, resetsAt: Date().addingTimeInterval(8000)),
                          Limit(name: "Weekly (all models)", percent: 78, resetsAt: Date().addingTimeInterval(20000))]
        m.battery.percent = 84
        m.cpu.total = 23
        m.cpu.own = 0.2
        m.cpu.history = (0..<60).map { (i: Int) -> Double in
            let x = Double(i)
            return 24.0 + 14.0 * sin(x / 4.0) + 7.0 * sin(x * 1.7)
        }
        let cores = Double(CPUMonitor.coreCount)
        m.cpu.top = [("Video Export", 11.5), ("Browser", 5.5), ("WindowServer", 3.1), ("Mail", 0.8), ("Finder", 0.2)]
            .enumerated().map { ProcessLoad(id: Int32($0), name: $1.0, cores: $1.1 * cores / 100) }
        return m
    }
    func play(_ m: Model) {
        m.music.track = Track(player: .spotify, title: "Sample Song Title", artist: "Sample Artist",
                              duration: 214, position: 83, stamp: Date(), playing: true)
        let art = LinearGradient(colors: [.orange, .pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
            .frame(width: 200, height: 200)
        m.music.artwork = ImageRenderer(content: art).nsImage
    }
    func shot<V: View>(_ name: String, _ v: V) {
        // Drawn through a real (off-screen) view: ImageRenderer can't draw drop targets.
        let host = NSHostingView(rootView: v.background(Color(white: 0.75)))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless,
                         backing: .buffered, defer: false)
        w.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
    }
    func island(_ name: String, _ set: (Model) -> Void) {
        let m = sample()
        m.state.notchWidth = 180
        m.state.notchHeight = 32
        set(m)
        let s = IslandState.windowSize
        shot(name, IslandView(model: m).frame(width: s.width, height: m.state.expanded ? s.height : 60))
    }
    island("closed-idle") { _ in }
    island("closed-music") { play($0) }
    island("closed-volume") { $0.state.activity = .volume(0.6) }
    island("closed-charging") { $0.state.activity = .power(percent: 84, pluggedIn: true) }
    island("closed-cpu") { $0.state.activity = .cpu(percent: 92, process: "Video Export") }
    island("open-home") { play($0); $0.state.expanded = true }
    let words = ["First sample line", "Second sample line", "This is the line being sung right now",
                 "The next line follows", "", "And another one after that"]
    UserDefaults.standard.setVolatileDomain([Pref.sidePanel: "lyrics"], forName: UserDefaults.argumentDomain)
    island("open-lyrics") {
        play($0)
        $0.state.expanded = true
        $0.lyrics.preview($0.music.track!, .synced(words.enumerated().map {
            LyricLine(id: $0, time: 75 + Double($0) * 4, text: $1) }))
    }
    island("open-lyrics-none") { play($0); $0.state.expanded = true; $0.lyrics.preview($0.music.track!, .missing) }
    UserDefaults.standard.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
    island("open-empty") { $0.state.expanded = true }
    island("open-cpu") { $0.state.expanded = true; $0.state.tab = .cpu }
    island("open-shelf") { $0.state.expanded = true; $0.state.tab = .shelf }

    island("open-shelf-files") {
        $0.state.expanded = true
        $0.state.tab = .shelf
        $0.shelf.files = ["/System/Applications/Calendar.app", "/System/Applications/Notes.app"].map(URL.init(fileURLWithPath:))
    }
    shot("settings", SettingsView())

    let a = Agenda()
    let at = { (h: Int) in Calendar.current.date(bySettingHour: h, minute: 30, second: 0, of: Date()) }
    a.items = [AgendaItem(id: "1", title: "Team stand-up", time: at(9), color: .systemBlue, isReminder: false),
               AgendaItem(id: "2", title: "Send the invoice", time: nil, color: .systemOrange, isReminder: true),
               AgendaItem(id: "3", title: "Lunch with a very long title", time: at(12), color: .systemGreen, isReminder: false)]
    shot("tile-agenda", AgendaList(agenda: a).frame(width: 232, height: 104).padding(12)
        .background(Color.black).foregroundStyle(.white))
}
