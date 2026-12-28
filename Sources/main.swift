import AppKit
import SwiftUI

Pref.registerDefaults()

// MARK: - Entry point

func fetchOnce() -> Result<[Limit], Error> {
    let sem = DispatchSemaphore(value: 0)
    var out: Result<[Limit], Error> = .failure(FetchError.bad("no result"))
    fetchLimits { out = $0; sem.signal() }
    sem.wait()
    return out
}

let args = CommandLine.arguments

if args.contains("--force-renew") {
    // Test the self-renewal path now (normally it only runs once the login has expired).
    let ok = renewLoginDirectly() != nil
    print(ok ? "Renewed OK" : "Renewal failed", "-", authNote ?? "")
    if let c = readCredentials(), let e = c.expiresAt { print("Login now valid until", e) }
    exit(ok ? 0 : 1)
}

if args.contains("--once") {
    // Terminal test mode: print the numbers and exit.
    switch fetchOnce() {
    case .success(let limits):
        for l in limits { print("\(l.name): \(Int(l.percent.rounded()))%  \(resetText(l.resetsAt))") }
        print("Login: \(authNote ?? "still valid, no renewal needed")")
    case .failure(let e):
        print("Error: \(e)")
    }
    exit(0)
}

if let i = args.firstIndex(of: "--brand"), i + 1 < args.count {
    // Export the logo: 1024px app icon and an icon + wordmark lockup.
    _ = NSApplication.shared
    let dir = URL(fileURLWithPath: args[i + 1])
    writePNG(FlexiIcon(), scale: 1, to: dir.appendingPathComponent("flexi-icon-1024.png"))
    writePNG(FlexiLockup(), scale: 2, to: dir.appendingPathComponent("flexi-logo.png"))
    exit(0)
}

if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    // Render every island state to PNGs with sample data, to check the design without the screen.
    _ = NSApplication.shared
    MainActor.assumeIsolated { renderSnapshots(to: URL(fileURLWithPath: args[i + 1])) }
    exit(0)
}

if let i = args.firstIndex(of: "--cpu") {
    // Terminal test mode: print CPU readings for a few seconds and exit.
    let cpu = CPUMonitor()
    var left = i + 1 < args.count ? Int(args[i + 1]) ?? 3 : 3
    cpu.onUpdate = {
        guard let t = cpu.total else { return }
        print(String(format: "Total %.1f%%  Flexi %.2f%%", t, cpu.own))
        for p in cpu.top { print(String(format: "   %5.1f%%  %@%@", p.percent, p.name, p.isHeavy ? "  HEAVY" : "")) }
        left -= 1
        if left <= 0 { exit(0) }
    }
    cpu.start()
    cpu.listing = true
    RunLoop.main.run()
}

// Only one Flexi at a time.
if let id = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0 != .current }) {
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
