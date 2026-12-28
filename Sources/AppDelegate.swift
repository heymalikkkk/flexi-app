import AppKit
import SwiftUI

// MARK: - Menu bar UI

final class AppDelegate: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let model = Model()
    var store: UsageStore { model.usage }
    var island: IslandController!
    let hud = HUDKeys()
    let settings = SettingsWindow()
    var usageText = "…"
    var usageColor: NSColor?
    var timer: Timer?
    var menuIcon: NSImage?

    func applicationDidFinishLaunching(_ n: Notification) {
        updateTitle()
        item.menu = menu
        model.media = MediaWatcher(model: model.music)
        model.openSettings = { [weak self] in self?.openSettings() }
        model.shelf.load()
        island = IslandController(model: model)

        model.cpu.onUpdate = { [weak self] in
            self?.updateTitle()
            self?.hud.sync()            // picks up the Accessibility permission once it is given
        }
        model.cpu.onHigh = { [weak self] total, process in
            guard Pref.on(Pref.cpuAlerts) else { return }
            self?.model.state.show(.cpu(percent: total, process: process?.name), for: 6)
        }
        model.cpu.start()
        model.battery.onEvent = { [weak self] in
            guard let self, Pref.on(Pref.power), let p = self.model.battery.percent else { return }
            self.model.state.show(.power(percent: p, pluggedIn: self.model.battery.pluggedIn), for: 3)
        }
        model.battery.start()
        hud.onChange = { [weak self] in self?.model.state.show($0, for: 1.5) }

        applySettings()
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsChanged), name: UserDefaults.didChangeNotification, object: nil)
        rebuildMenu()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { [weak self] _ in self?.refresh() }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refresh), name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc func settingsChanged() { DispatchQueue.main.async { self.applySettings() } }

    func applySettings() {
        island.show(Pref.on(Pref.island))
        hud.sync()
        let wanted = [Pref.on(Pref.calendar), Pref.on(Pref.reminders)]
        if wanted != agendaSettings {
            agendaSettings = wanted
            model.agenda.requestIfNeeded()
            model.agenda.reload()
        }
        updateTitle()
        rebuildMenu()
    }
    private var agendaSettings: [Bool] = []

    @objc func openSettings() { settings.open() }

    func setTitle(_ text: String, color: NSColor?) {
        usageText = text
        usageColor = color
        updateTitle()
    }

    func updateTitle() {
        guard let button = item.button else { return }
        if menuIcon == nil { menuIcon = menuBarMark() }
        let title = NSMutableAttributedString()
        func add(_ s: String, _ color: NSColor?) {
            var attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)]
            if let color { attrs[.foregroundColor] = color }
            title.append(NSAttributedString(string: s, attributes: attrs))
        }
        add(" " + usageText, usageColor)
        if Pref.on(Pref.cpuMenuBar), let p = model.cpu.total {
            add("  CPU \(pct(p))", p >= CPUMonitor.highLoad ? .systemRed : nil)
        }
        guard button.attributedTitle != title || button.image == nil else { return }
        button.image = menuIcon
        button.imagePosition = .imageLeading
        button.attributedTitle = title
    }

    @objc func refresh() {
        fetchLimits { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let limits):
                    self.store.limits = limits
                    self.store.error = nil
                    self.store.lastUpdated = Date()
                    let s = limits.first!
                    let color: NSColor? = s.percent >= 90 ? .systemRed : (s.percent >= 75 ? .systemOrange : nil)
                    self.setTitle("\(Int(s.percent.rounded()))%", color: color)
                case .failure(let e):
                    self.store.limits = []
                    self.store.error = "\(e)"
                    self.setTitle("—", color: nil)
                }
                self.rebuildMenu()
            }
        }
    }

    func rebuildMenu() {
        menu.removeAllItems()
        if let error = store.error {
            menu.addItem(disabled(error))
        }
        for l in store.limits {
            let line = "\(l.name): \(Int(l.percent.rounded()))%"
            let r = resetText(l.resetsAt)
            menu.addItem(disabled(r.isEmpty ? line : "\(line)  ·  \(r)"))
        }
        if let t = store.lastUpdated {
            let f = DateFormatter()
            f.timeStyle = .short
            menu.addItem(.separator())
            menu.addItem(disabled("Updated \(f.string(from: t))"))
        }
        menu.addItem(.separator())
        let isl = NSMenuItem(title: "Show Notch Island", action: #selector(toggleIsland), keyEquivalent: "")
        isl.target = self
        isl.state = Pref.on(Pref.island) ? .on : .off
        menu.addItem(isl)
        let r = NSMenuItem(title: "Refresh", action: #selector(refresh), keyEquivalent: "r")
        r.target = self
        menu.addItem(r)
        let u = NSMenuItem(title: "Open Usage Page…", action: #selector(openUsage), keyEquivalent: "")
        u.target = self
        menu.addItem(u)
        let set = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        set.target = self
        menu.addItem(set)
        menu.addItem(NSMenuItem(title: "Quit Flexi", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    @objc func toggleIsland() {
        UserDefaults.standard.set(!Pref.on(Pref.island), forKey: Pref.island)
    }

    @objc func openUsage() {
        NSWorkspace.shared.open(URL(string: "https://claude.ai/settings/usage")!)
    }
}
