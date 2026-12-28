import AppKit
import SwiftUI

enum Player: String, CaseIterable {
    case spotify = "Spotify", music = "Music"
    var bundleID: String { self == .spotify ? "com.spotify.client" : "com.apple.Music" }
    var notification: String {
        self == .spotify ? "com.spotify.client.PlaybackStateChanged" : "com.apple.Music.playerInfo"
    }
    var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }
}

struct Track: Equatable {
    var player: Player
    var title: String
    var artist: String
    var duration: Double      // seconds
    var position: Double      // seconds, as of `stamp`
    var stamp: Date
    var playing: Bool
    var id: String { "\(player.rawValue)|\(title)|\(artist)" }
    func elapsed(at now: Date) -> Double {
        min(duration, max(0, position + (playing ? now.timeIntervalSince(stamp) : 0)))
    }
}

final class NowPlaying: ObservableObject {
    @Published var track: Track?
    @Published var artwork: NSImage? { didSet { tint = artwork.flatMap(vividColor) ?? flexiGreenLight } }
    @Published private(set) var tint: Color = flexiGreenLight
    var isPlaying: Bool { track?.playing == true }
}

/// The artwork's average colour, brightened so it reads on black.
func vividColor(_ image: NSImage) -> Color? {
    guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    var px = [UInt8](repeating: 0, count: 4)
    guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.interpolationQuality = .medium
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let c = NSColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
    return Color(hue: c.hueComponent, saturation: min(0.75, c.saturationComponent * 1.3),
                 brightness: max(0.8, c.brightnessComponent))
}

private let scriptQueue = DispatchQueue(label: "flexi.osascript")

/// Runs AppleScript off the main thread. macOS asks for permission the first time each player is controlled.
func runAppleScript(_ source: String, _ done: ((String?) -> Void)? = nil) {
    scriptQueue.async {
        let r = runTool("/usr/bin/osascript", ["-e", source], timeout: 60)
        let text = r.status == 0
            ? String(data: r.out, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        DispatchQueue.main.async { done?(text) }
    }
}

/// Follows Spotify and Apple Music through the notifications they broadcast on every change.
final class MediaWatcher: NSObject {
    let model: NowPlaying
    private var artworkFor: String?

    init(model: NowPlaying) {
        self.model = model
        super.init()
        for p in Player.allCases {
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(stateChanged(_:)), name: NSNotification.Name(p.notification), object: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appQuit(_:)),
            name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        Player.allCases.forEach(readCurrent)   // pick up a song that was already playing
    }

    @objc private func stateChanged(_ n: Notification) {
        guard let player = Player.allCases.first(where: { $0.notification == n.name.rawValue }) else { return }
        let u = n.userInfo ?? [:]
        let state = u["Player State"] as? String ?? ""
        let playing = state == "Playing"
        // A paused player doesn't take over from one that is playing.
        if !playing, let t = model.track, t.playing, t.player != player { return }
        if state == "Stopped" { clear(); return }

        let length = (u[player == .spotify ? "Duration" : "Total Time"] as? NSNumber)?.doubleValue ?? 0
        var t = Track(player: player, title: u["Name"] as? String ?? "", artist: u["Artist"] as? String ?? "",
                      duration: length / 1000, position: 0, stamp: Date(), playing: playing)
        if let p = (u["Playback Position"] as? NSNumber)?.doubleValue {
            t.position = p
        } else if let old = model.track, old.id == t.id {
            t.position = old.elapsed(at: Date())
        }
        model.track = t
        if player == .music { readCurrent(player) }   // Music doesn't say where in the song it is
        fetchArtwork(for: t)
    }

    @objc private func appQuit(_ n: Notification) {
        let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if let t = model.track, app?.bundleIdentifier == t.player.bundleID { clear() }
    }

    private func clear() {
        model.track = nil
        model.artwork = nil
        artworkFor = nil
    }

    private func readCurrent(_ player: Player) {
        guard player.isRunning else { return }
        let script = """
        tell application "\(player.rawValue)"
            if player state is stopped then return ""
            set t to current track
            set s to character id 31
            return (player state as text) & s & (name of t) & s & (artist of t) & s & ((duration of t) as text) & s & ((player position) as text)
        end tell
        """
        runAppleScript(script) { [weak self] out in
            guard let self, let out, !out.isEmpty else { return }
            let f = out.components(separatedBy: "\u{1F}")
            guard f.count >= 5 else { return }
            let num = { (s: String) in Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
            let t = Track(player: player, title: f[1], artist: f[2],
                          duration: num(f[3]) / (player == .spotify ? 1000 : 1),
                          position: num(f[4]), stamp: Date(), playing: f[0] == "playing")
            if !t.playing, let now = self.model.track, now.playing, now.player != player { return }
            self.model.track = t
            self.fetchArtwork(for: t)
        }
    }

    private func fetchArtwork(for t: Track) {
        guard t.id != artworkFor else { return }
        artworkFor = t.id
        model.artwork = nil
        guard t.player.isRunning else { return }
        let show: (Data?) -> Void = { [weak self] data in
            guard let data, let img = NSImage(data: data) else { return }
            DispatchQueue.main.async { if self?.artworkFor == t.id { self?.model.artwork = img } }
        }
        if t.player == .spotify {
            runAppleScript("tell application \"Spotify\" to return artwork url of current track") { url in
                guard let url, let u = URL(string: url) else { return }
                URLSession.shared.dataTask(with: u) { data, _, _ in show(data) }.resume()
            }
        } else {
            // Comes back as «data tdtaFFD8…»: hex between the four-letter type and the closing mark.
            runAppleScript("tell application \"Music\" to return raw data of artwork 1 of current track") { out in
                guard let out, let a = out.range(of: "«data ") else { return }
                DispatchQueue.global(qos: .utility).async {
                    show(hexData(out[a.upperBound...].dropFirst(4).prefix { $0 != "»" }))
                }
            }
        }
    }

    /// "playpause", "next track" or "previous track".
    func control(_ command: String) {
        guard var t = model.track, t.player.isRunning else { return }
        if command == "playpause" {   // update the UI right away
            t.position = t.elapsed(at: Date())
            t.stamp = Date()
            t.playing.toggle()
            model.track = t
        }
        runAppleScript("tell application \"\(t.player.rawValue)\" to \(command)")
    }

    func seek(to seconds: Double) {
        guard var t = model.track, t.player.isRunning else { return }
        t.position = min(t.duration, max(0, seconds))
        t.stamp = Date()
        model.track = t
        runAppleScript("tell application \"\(t.player.rawValue)\" to set player position to \(Int(t.position))")
    }

    func openPlayer() {
        guard let t = model.track else { return }
        NSRunningApplication.runningApplications(withBundleIdentifier: t.player.bundleID).first?.activate()
    }
}

func hexData<S: StringProtocol>(_ s: S) -> Data? {
    let b = Array(s.utf8)
    guard b.count % 2 == 0 else { return nil }
    func v(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 65...70: return c - 55
        case 97...102: return c - 87
        default: return nil
        }
    }
    var out = Data(capacity: b.count / 2)
    for i in stride(from: 0, to: b.count, by: 2) {
        guard let h = v(b[i]), let l = v(b[i + 1]) else { return nil }
        out.append(h << 4 | l)
    }
    return out
}
