// Flexi — shows your Claude usage-limit percentage in the macOS menu bar,
// plus an "island" around the MacBook notch that expands when you hover it.
// The island also shows what's playing in Spotify, with play/pause/skip controls.
// Reads the Claude Code login from the Keychain and asks Anthropic's usage endpoint.
import AppKit
import SwiftUI
import Foundation

struct Limit: Identifiable {
    let name: String
    let percent: Double
    let resetsAt: Date?
    var id: String { name }
}

enum FetchError: Error, CustomStringConvertible {
    case noLogin, expired, unauthorized, http(Int), bad(String)
    var description: String {
        switch self {
        case .noLogin: return "Not logged in to Claude Code"
        case .expired, .unauthorized: return "Signed out — log in to Claude Code again"
        case .http(let c): return "Server error (\(c))"
        case .bad(let s): return s
        }
    }
}

// MARK: - Claude usage data

// Flexi uses the login Claude Code saved in the Keychain. That login's access token lasts
// about 8 hours; when it runs out, Flexi renews it on its own (see validAccessToken),
// so the percentage keeps updating even if you haven't opened Claude in a while.

let keychainService = "Claude Code-credentials"
let oauthClientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"   // Claude Code's login app ID
let oauthTokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!

/// How the login was last renewed (printed by --once).
var authNote: String?

@discardableResult
func runTool(_ path: String, _ args: [String], input: String? = nil,
             timeout: TimeInterval = 30) -> (status: Int32, out: Data) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe(), inp = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    p.standardInput = input == nil ? FileHandle.nullDevice : inp
    do { try p.run() } catch { return (-1, Data()) }
    if let input {
        inp.fileHandleForWriting.write(Data(input.utf8))
        try? inp.fileHandleForWriting.close()
    }
    let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    killer.cancel()
    return (p.terminationStatus, data)
}

struct Credentials {
    var root: [String: Any]            // the whole saved login, so everything else is written back untouched
    var oauth: [String: Any] {
        get { root["claudeAiOauth"] as? [String: Any] ?? [:] }
        set { root["claudeAiOauth"] = newValue }
    }
    var accessToken: String? { oauth["accessToken"] as? String }
    var refreshToken: String? { oauth["refreshToken"] as? String }
    var expiresAt: Date? {
        (oauth["expiresAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
    }
    /// Counted as expired a minute early, so it can't run out mid-request.
    var isExpired: Bool { (expiresAt ?? .distantFuture) < Date().addingTimeInterval(60) }
}

func readCredentials() -> Credentials? {
    let r = runTool("/usr/bin/security", ["find-generic-password", "-s", keychainService, "-w"])
    guard r.status == 0,
          let root = try? JSONSerialization.jsonObject(with: r.out) as? [String: Any],
          root["claudeAiOauth"] is [String: Any] else { return nil }
    return Credentials(root: root)
}

func keychainAccount() -> String {
    let r = runTool("/usr/bin/security", ["find-generic-password", "-s", keychainService])
    let text = String(data: r.out, encoding: .utf8) ?? ""
    if let line = text.split(separator: "\n").first(where: { $0.contains("\"acct\"") }),
       let a = line.range(of: "=\""), let b = line.range(of: "\"", options: .backwards),
       a.upperBound < b.lowerBound {
        return String(line[a.upperBound..<b.lowerBound])
    }
    return NSUserName()
}

/// Saves the login back where Claude Code keeps it, so Claude Code stays signed in.
/// Sent through stdin so the login never shows up in the process list.
func writeCredentials(_ c: Credentials) -> Bool {
    guard let json = try? JSONSerialization.data(withJSONObject: c.root) else { return false }
    let hex = json.map { String(format: "%02x", $0) }.joined()
    let acct = keychainAccount().replacingOccurrences(of: "\"", with: "")
    let cmd = "add-generic-password -U -a \"\(acct)\" -s \"\(keychainService)\" -X \(hex)\n"
    runTool("/usr/bin/security", ["-i"], input: cmd)
    return readCredentials()?.accessToken == c.accessToken
}

/// Claude Code's command-line program: installed on its own, or the copy inside the Claude app.
func claudeCodeCLI() -> String? {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser.path
    for p in ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
              "\(home)/.claude/local/claude"] where fm.isExecutableFile(atPath: p) {
        return p
    }
    let base = "\(home)/Library/Application Support/Claude/claude-code"
    let versions = ((try? fm.contentsOfDirectory(atPath: base)) ?? [])
        .filter { $0.first?.isNumber == true }
        .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
    for v in versions {
        for h in (try? fm.contentsOfDirectory(atPath: "\(base)/\(v)")) ?? [] {
            let p = "\(base)/\(v)/\(h)/claude.app/Contents/MacOS/claude"
            if fm.isExecutableFile(atPath: p) { return p }
        }
    }
    return nil
}

/// Renews the login with Anthropic directly and saves it back for Claude Code.
func renewLoginDirectly() -> String? {
    guard let current = readCredentials(), let refresh = current.refreshToken else { return nil }
    // Make sure the save will work *before* renewing: a renewal that can't be saved
    // would leave Claude Code holding an old, cancelled login.
    guard writeCredentials(current) else { authNote = "Couldn't save the login, so didn't renew it"; return nil }

    var req = URLRequest(url: oauthTokenURL)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try? JSONSerialization.data(withJSONObject: [
        "grant_type": "refresh_token", "refresh_token": refresh, "client_id": oauthClientID])
    req.timeoutInterval = 20
    let sem = DispatchSemaphore(value: 0)
    var code = 0
    var body: [String: Any]?
    URLSession.shared.dataTask(with: req) { d, r, _ in
        code = (r as? HTTPURLResponse)?.statusCode ?? 0
        if let d { body = try? JSONSerialization.jsonObject(with: d) as? [String: Any] }
        sem.signal()
    }.resume()
    sem.wait()
    guard code == 200, let body, let access = body["access_token"] as? String else {
        authNote = "Renewal refused (\(code))"
        return nil
    }
    var updated = current
    var o = updated.oauth
    o["accessToken"] = access
    if let r = body["refresh_token"] as? String { o["refreshToken"] = r }
    if let secs = (body["expires_in"] as? NSNumber)?.doubleValue {
        o["expiresAt"] = Int64((Date().timeIntervalSince1970 + secs) * 1000)
    }
    updated.oauth = o
    authNote = writeCredentials(updated) ? "Login renewed by Flexi" : "Renewed, but saving it failed"
    return access
}

/// A working access token, renewing the login if it has run out:
/// first by asking Claude Code to do it, then by renewing it here.
func validAccessToken(rejected: String? = nil) throws -> String {
    guard let c = readCredentials(), let token = c.accessToken else { throw FetchError.noLogin }
    if !c.isExpired && token != rejected { return token }
    if rejected == nil, let cli = claudeCodeCLI() {
        runTool(cli, ["auth", "status", "--json"], timeout: 25)
        if let c2 = readCredentials(), !c2.isExpired, let t = c2.accessToken {
            authNote = "Login renewed via Claude Code"
            return t
        }
    }
    if let t = renewLoginDirectly() { return t }
    throw FetchError.expired
}

func parseDate(_ s: String?) -> Date? {
    guard let s else { return nil }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: s) { return d }
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: s)
}

func requestUsage(_ token: String) -> Result<[Limit], Error> {
    var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    req.timeoutInterval = 20

    let sem = DispatchSemaphore(value: 0)
    var result: Result<[Limit], Error> = .failure(FetchError.bad("No answer"))
    URLSession.shared.dataTask(with: req) { data, resp, err in
        defer { sem.signal() }
        if let err { result = .failure(err); return }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { result = .failure(FetchError.unauthorized); return }
        guard code == 200, let data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { result = .failure(FetchError.http(code)); return }

        let names: [(String, String)] = [
            ("five_hour", "Session (5 hr)"),
            ("seven_day", "Weekly (all models)"),
            ("seven_day_opus", "Weekly (Opus)"),
            ("seven_day_sonnet", "Weekly (Sonnet)"),
        ]
        var limits: [Limit] = []
        for (key, label) in names {
            guard let obj = json[key] as? [String: Any],
                  let pct = (obj["utilization"] as? NSNumber)?.doubleValue else { continue }
            limits.append(Limit(name: label, percent: pct, resetsAt: parseDate(obj["resets_at"] as? String)))
        }
        result = limits.isEmpty ? .failure(FetchError.bad("No usage data in response")) : .success(limits)
    }.resume()
    sem.wait()
    return result
}

private let authQueue = DispatchQueue(label: "flexi.auth")

func isUnauthorized(_ r: Result<[Limit], Error>) -> Bool {
    if case .failure(let e) = r, case .unauthorized? = e as? FetchError { return true }
    return false
}

func fetchLimits(_ done: @escaping (Result<[Limit], Error>) -> Void) {
    authQueue.async {
        do {
            let token = try validAccessToken()
            var result = requestUsage(token)
            if isUnauthorized(result) {          // token refused early: renew and try once more
                result = requestUsage(try validAccessToken(rejected: token))
            }
            done(isUnauthorized(result) ? .failure(FetchError.expired) : result)
        } catch {
            done(.failure(error))
        }
    }
}

func resetText(_ d: Date?) -> String {
    guard let d else { return "" }
    let secs = Int(d.timeIntervalSinceNow)
    if secs <= 0 { return "resets now" }
    let h = secs / 3600, m = (secs % 3600) / 60
    if h >= 24 {
        let f = DateFormatter()
        f.dateFormat = "EEE h:mm a"
        return "resets \(f.string(from: d))"
    }
    return h > 0 ? "resets in \(h)h \(m)m" : "resets in \(m)m"
}

/// Shared usage state that both the menu bar item and the island read.
final class UsageStore: ObservableObject {
    @Published var limits: [Limit] = []
    @Published var error: String?
    @Published var lastUpdated: Date?
    var session: Limit? { limits.first }
}

// MARK: - Spotify

struct Track: Equatable {
    var title: String
    var artist: String
    var id: String
    var duration: Double      // seconds
    var position: Double      // seconds, as of `stamp`
    var stamp: Date
    var playing: Bool
    func elapsed(at now: Date) -> Double {
        min(duration, max(0, position + (playing ? now.timeIntervalSince(stamp) : 0)))
    }
}

final class NowPlaying: ObservableObject {
    @Published var track: Track?
    @Published var artwork: NSImage?
    var isPlaying: Bool { track?.playing == true }
}

let spotifyBundleID = "com.spotify.client"
func spotifyRunning() -> Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: spotifyBundleID).isEmpty
}

private let scriptQueue = DispatchQueue(label: "flexi.osascript")

/// Runs AppleScript off the main thread. The first run asks for permission to control Spotify.
func runAppleScript(_ source: String, _ done: ((String?) -> Void)? = nil) {
    scriptQueue.async {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", source]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        var result: String?
        if (try? p.run()) != nil {
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            if p.terminationStatus == 0 {
                result = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        DispatchQueue.main.async { done?(result) }
    }
}

/// Follows Spotify through the notifications it broadcasts on every play / pause / track change.
final class SpotifyWatcher: NSObject {
    let model: NowPlaying
    private var artworkFor: String?

    init(model: NowPlaying) {
        self.model = model
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(stateChanged(_:)),
            name: NSNotification.Name("com.spotify.client.PlaybackStateChanged"), object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appQuit(_:)),
            name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        readCurrent()   // pick up a song that was already playing when Flexi started
    }

    @objc private func stateChanged(_ n: Notification) {
        let u = n.userInfo ?? [:]
        let state = u["Player State"] as? String ?? ""
        if state == "Stopped" { clear(); return }
        let id = u["Track ID"] as? String ?? ""
        model.track = Track(
            title: u["Name"] as? String ?? "",
            artist: u["Artist"] as? String ?? "",
            id: id,
            duration: ((u["Duration"] as? NSNumber)?.doubleValue ?? 0) / 1000,
            position: (u["Playback Position"] as? NSNumber)?.doubleValue ?? 0,
            stamp: Date(),
            playing: state == "Playing")
        if id != artworkFor { fetchArtwork(for: id) }
    }

    @objc private func appQuit(_ n: Notification) {
        let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if app?.bundleIdentifier == spotifyBundleID { clear() }
    }

    private func clear() {
        model.track = nil
        model.artwork = nil
        artworkFor = nil
    }

    private func readCurrent() {
        guard spotifyRunning() else { return }
        let script = """
        tell application "Spotify"
            if player state is stopped then return ""
            set t to current track
            set s to character id 31
            return (player state as text) & s & (name of t) & s & (artist of t) & s & (id of t) & s & ((duration of t) as text) & s & ((player position) as text)
        end tell
        """
        runAppleScript(script) { [weak self] out in
            guard let self, let out, !out.isEmpty else { return }
            let f = out.components(separatedBy: "\u{1F}")
            guard f.count >= 6 else { return }
            let num = { (s: String) in Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
            self.model.track = Track(title: f[1], artist: f[2], id: f[3], duration: num(f[4]) / 1000,
                                     position: num(f[5]), stamp: Date(), playing: f[0] == "playing")
            self.fetchArtwork(for: f[3])
        }
    }

    private func fetchArtwork(for id: String) {
        artworkFor = id
        model.artwork = nil
        guard spotifyRunning() else { return }
        runAppleScript("tell application \"Spotify\" to return artwork url of current track") { [weak self] url in
            guard let self, self.artworkFor == id, let url, let u = URL(string: url) else { return }
            URLSession.shared.dataTask(with: u) { data, _, _ in
                guard let data, let img = NSImage(data: data) else { return }
                DispatchQueue.main.async { if self.artworkFor == id { self.model.artwork = img } }
            }.resume()
        }
    }

    /// "playpause", "next track" or "previous track".
    func control(_ command: String) {
        guard spotifyRunning() else { return }
        if command == "playpause", var t = model.track {   // update the UI right away
            t.position = t.elapsed(at: Date())
            t.stamp = Date()
            t.playing.toggle()
            model.track = t
        }
        runAppleScript("tell application \"Spotify\" to \(command)")
    }
}

// MARK: - Logo

let flexiGreenLight = Color(red: 0.24, green: 0.88, blue: 0.54)   // #3DE08A
let flexiGreen = Color(red: 0.13, green: 0.72, blue: 0.40)        // #21B866
let flexiGreenDark = Color(red: 0.04, green: 0.42, blue: 0.24)    // #0A6B3D

/// The Flexi mark: an "F" whose arms are two usage bars (one full, one part-filled).
struct FlexiMark: View {
    var height: CGFloat
    var color: Color = .white
    var trackOpacity: Double = 0.32

    var body: some View {
        let s = height / 430          // designed on a 370 × 430 grid
        let r = 48 * s
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: r, style: .continuous).fill(color)
                .frame(width: 96 * s, height: 430 * s)
            RoundedRectangle(cornerRadius: r, style: .continuous).fill(color)
                .frame(width: 370 * s, height: 96 * s)
            RoundedRectangle(cornerRadius: r, style: .continuous).fill(color.opacity(trackOpacity))
                .frame(width: 370 * s, height: 96 * s).offset(y: 170 * s)
            RoundedRectangle(cornerRadius: r, style: .continuous).fill(color)
                .frame(width: 250 * s, height: 96 * s).offset(y: 170 * s)
        }
        .frame(width: 370 * s, height: 430 * s, alignment: .topLeading)
    }
}

/// The macOS app icon, drawn on the standard 1024 canvas.
struct FlexiIcon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [flexiGreenLight, flexiGreen, flexiGreenDark],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(
                    RoundedRectangle(cornerRadius: 185, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 4))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.28), radius: 22, y: 12)
            // the "island" at the top, a nod to the notch
            Capsule().fill(Color.black.opacity(0.88))
                .frame(width: 250, height: 58)
                .overlay(Circle().fill(flexiGreenLight).frame(width: 18, height: 18).offset(x: 82))
                .position(x: 512, y: 238)
            FlexiMark(height: 430)
                .position(x: 512 + 8, y: 572)
        }
        .frame(width: 1024, height: 1024)
    }
}

/// Icon + wordmark, for sharing the logo.
struct FlexiLockup: View {
    var body: some View {
        HStack(spacing: 36) {
            FlexiIcon().scaleEffect(0.3).frame(width: 308, height: 308)
            Text("Flexi")
                .font(.system(size: 150, weight: .heavy, design: .rounded))
                .foregroundStyle(flexiGreenDark)
        }
        .padding(.horizontal, 60)
        .frame(width: 900, height: 380)
        .background(Color.white)
    }
}

@discardableResult
func writePNG<V: View>(_ view: V, scale: CGFloat, to url: URL) -> Bool {
    MainActor.assumeIsolated {
        let r = ImageRenderer(content: view)
        r.scale = scale
        guard let img = r.nsImage, let tiff = img.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }
}

/// Menu bar version of the mark (black, used as a template so it follows light/dark mode).
func menuBarMark() -> NSImage? {
    MainActor.assumeIsolated {
        let r = ImageRenderer(content: FlexiMark(height: 14, color: .black, trackOpacity: 0.35).padding(.horizontal, 1))
        r.scale = 2
        guard let cg = r.cgImage else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
        img.isTemplate = true
        return img
    }
}

// MARK: - Island (SwiftUI)

final class IslandState: ObservableObject {
    @Published var expanded = false
    var notchWidth: CGFloat = 180
    var notchHeight: CGFloat = 32
}

enum IslandMetrics {
    static let wing: CGFloat = 58            // how far the collapsed island sticks out each side of the notch
    static let expandedWidth: CGFloat = 400
    static let windowSize = CGSize(width: 460, height: 360)
    static let rowHeight: CGFloat = 40
    static let musicHeight: CGFloat = 70     // 58pt block + spacing
    static let sectionTitleHeight: CGFloat = 29   // "Claude Session" title + spacing

    static func usageRows(_ store: UsageStore) -> Int {
        max(1, min(3, store.limits.count) + (store.error == nil ? 0 : 1))
    }
    static func expandedHeight(notch: CGFloat, store: UsageStore, music: NowPlaying) -> CGFloat {
        notch + 36 + sectionTitleHeight + CGFloat(usageRows(store)) * rowHeight
            + (music.track == nil ? 0 : musicHeight)
    }
}

let spotifyGreen = Color(red: 0.30, green: 0.85, blue: 0.45)

func levelColor(_ p: Double) -> Color {
    p >= 90 ? Color(red: 1.0, green: 0.36, blue: 0.33)
        : p >= 75 ? Color(red: 1.0, green: 0.66, blue: 0.25)
        : Color(red: 0.42, green: 0.87, blue: 0.58)
}

func mmss(_ s: Double) -> String {
    let t = Int(s.rounded(.down))
    return String(format: "%d:%02d", t / 60, t % 60)
}

struct Ring: View {
    var progress: Double
    var color: Color
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.18), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, progress)))
                .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

struct Bar: View {
    var fraction: Double
    var color: Color
    var height: CGFloat = 6
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                Capsule().fill(color).frame(width: max(height, g.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
    }
}

struct Equalizer: View {
    var playing: Bool
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.18)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    let h = playing ? 0.3 + 0.7 * abs(sin(t * (2.1 + Double(i) * 0.9) + Double(i))) : 0.25
                    Capsule().fill(spotifyGreen)
                        .frame(width: 2.5, height: 14 * h)
                        .animation(.easeInOut(duration: 0.18), value: h)
                }
            }
            .frame(height: 14)
        }
    }
}

struct Artwork: View {
    var image: NSImage?
    var size: CGFloat
    var radius: CGFloat
    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Color.white.opacity(0.12)
                    Image(systemName: "music.note").font(.system(size: size * 0.42)).opacity(0.7)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct LimitRow: View {
    let limit: Limit
    var body: some View {
        let c = levelColor(limit.percent)
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(limit.name).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(resetText(limit.resetsAt)).font(.system(size: 11)).opacity(0.5)
                Text("\(Int(limit.percent.rounded()))%")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(c)
                    .frame(minWidth: 38, alignment: .trailing)
            }
            Bar(fraction: limit.percent / 100, color: c)
        }
    }
}

struct MusicBlock: View {
    @ObservedObject var music: NowPlaying
    var control: (String) -> Void

    var body: some View {
        if let t = music.track {
            HStack(spacing: 12) {
                Artwork(image: music.artwork, size: 58, radius: 10)
                VStack(alignment: .leading, spacing: 3) {
                    Text(t.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(t.artist).font(.system(size: 12)).opacity(0.6).lineLimit(1)
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let e = t.elapsed(at: ctx.date)
                        HStack(spacing: 6) {
                            Text(mmss(e))
                            Bar(fraction: t.duration > 0 ? e / t.duration : 0, color: .white.opacity(0.85), height: 4)
                            Text(mmss(t.duration))
                        }
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                    }
                    .padding(.top, 3)
                }
                HStack(spacing: 14) {
                    controlButton("backward.fill", 13) { control("previous track") }
                    controlButton(t.playing ? "pause.fill" : "play.fill", 19) { control("playpause") }
                    controlButton("forward.fill", 13) { control("next track") }
                }
                .padding(.leading, 4)
            }
            .frame(height: 58)
        }
    }

    func controlButton(_ symbol: String, _ size: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct IslandView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var music: NowPlaying
    @ObservedObject var state: IslandState
    var control: (String) -> Void

    var size: CGSize {
        state.expanded
            ? CGSize(width: IslandMetrics.expandedWidth,
                     height: IslandMetrics.expandedHeight(notch: state.notchHeight, store: store, music: music))
            : CGSize(width: state.notchWidth + IslandMetrics.wing * 2, height: state.notchHeight)
    }

    var body: some View {
        ZStack(alignment: .top) {
            let big = state.expanded
            UnevenRoundedRectangle(bottomLeadingRadius: big ? 26 : 12,
                                   bottomTrailingRadius: big ? 26 : 12,
                                   style: .continuous)
                .fill(Color.black)
                .frame(width: size.width, height: size.height)
                .shadow(color: .black.opacity(big ? 0.35 : 0), radius: 12, y: 4)

            if state.expanded {
                expanded.transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            } else if music.isPlaying {
                collapsedMusic.transition(.opacity)
            } else {
                collapsedUsage.transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .clipped()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
        .animation(.spring(response: 0.38, dampingFraction: 0.78), value: state.expanded)
        .animation(.easeInOut(duration: 0.25), value: music.isPlaying)
        .animation(.spring(response: 0.38, dampingFraction: 0.8), value: music.track == nil)
    }

    func wings<L: View, R: View>(@ViewBuilder _ left: () -> L, @ViewBuilder _ right: () -> R) -> some View {
        HStack(spacing: 0) {
            left().frame(width: IslandMetrics.wing)
            Spacer().frame(width: state.notchWidth)
            right().frame(width: IslandMetrics.wing)
        }
        .frame(height: state.notchHeight)
    }

    var collapsedUsage: some View {
        let p = store.session?.percent
        return wings {
            if let p { Ring(progress: p / 100, color: levelColor(p)).frame(width: 14, height: 14) }
            else { Image(systemName: "sparkle").font(.system(size: 12, weight: .semibold)) }
        } _: {
            Text(p.map { "\(Int($0.rounded()))%" } ?? "—")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(p.map(levelColor) ?? .white)
        }
    }

    var collapsedMusic: some View {
        wings {
            Artwork(image: music.artwork, size: 20, radius: 5)
        } _: {
            Equalizer(playing: music.isPlaying)
        }
    }

    var expanded: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                FlexiMark(height: 12, color: flexiGreenLight)
                Text("Flexi").font(.system(size: 13, weight: .bold, design: .rounded))
                Spacer()
                if let t = store.lastUpdated {
                    Text("Updated \(t.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 11)).opacity(0.45)
                }
            }
            if music.track != nil {
                MusicBlock(music: music, control: control)
                    .padding(.bottom, 2)
            }
            HStack(spacing: 8) {
                Text("Claude Session").font(.system(size: 12, weight: .semibold)).opacity(0.6)
                Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1)
            }
            .padding(.top, 4)
            if let e = store.error {
                Text(e).font(.system(size: 12)).foregroundStyle(Color.orange)
                    .frame(height: IslandMetrics.rowHeight - 10, alignment: .leading)
            }
            ForEach(Array(store.limits.prefix(3))) { LimitRow(limit: $0) }
        }
        .padding(.horizontal, 22)
        .padding(.top, state.notchHeight + 4)
        .frame(width: IslandMetrics.expandedWidth, alignment: .leading)
    }
}

// MARK: - Island window + hover handling

/// Lets the play/pause buttons work on the first click, without Flexi becoming the active app.
final class FirstClickHostingView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class IslandController: NSObject {
    let panel: NSPanel
    let state = IslandState()
    let store: UsageStore
    let music: NowPlaying
    private var monitors: [Any] = []
    private var pendingExpand: DispatchWorkItem?
    private var screenFrame: NSRect = .zero

    init(store: UsageStore, music: NowPlaying, control: @escaping (String) -> Void) {
        self.store = store
        self.music = music
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: IslandMetrics.windowSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        panel.acceptsMouseMovedEvents = true

        let host = FirstClickHostingView(rootView: IslandView(store: store, music: music, state: state, control: control))
        host.sizingOptions = []
        panel.contentView = host

        position()
        NotificationCenter.default.addObserver(self, selector: #selector(position),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)

        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged],
                                                     handler: { [weak self] _ in self?.mouseMoved() }) {
            monitors.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged],
                                                    handler: { [weak self] e in self?.mouseMoved(); return e }) {
            monitors.append(l)
        }
    }

    /// Put the window at the top centre of the screen that has the notch (or the main screen).
    @objc func position() {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main
        else { return }
        let f = screen.frame
        screenFrame = f
        if screen.safeAreaInsets.top > 0,
           let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            state.notchWidth = f.width - l.width - r.width
            state.notchHeight = screen.safeAreaInsets.top
        } else {
            state.notchWidth = 0                      // no notch: just a small pill
            state.notchHeight = NSStatusBar.system.thickness
        }
        let s = IslandMetrics.windowSize
        panel.setFrame(NSRect(x: f.midX - s.width / 2, y: f.maxY - s.height, width: s.width, height: s.height),
                       display: true)
    }

    func show(_ on: Bool) {
        if on { panel.orderFrontRegardless() } else { panel.orderOut(nil); setExpanded(false) }
    }

    private func topRect(width: CGFloat, height: CGFloat) -> NSRect {
        // Extend a few points above the screen edge so the very top pixel row counts.
        NSRect(x: screenFrame.midX - width / 2, y: screenFrame.maxY - height, width: width, height: height + 4)
    }

    private func mouseMoved() {
        guard panel.isVisible else { return }
        let p = NSEvent.mouseLocation
        if state.expanded {
            let h = IslandMetrics.expandedHeight(notch: state.notchHeight, store: store, music: music)
            if !topRect(width: IslandMetrics.expandedWidth + 16, height: h + 12).contains(p) {
                setExpanded(false)
            }
        } else {
            let hot = topRect(width: state.notchWidth + IslandMetrics.wing * 2, height: state.notchHeight)
            if hot.contains(p) {
                guard pendingExpand == nil else { return }
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingExpand = nil
                    let hot = self.topRect(width: self.state.notchWidth + IslandMetrics.wing * 2,
                                           height: self.state.notchHeight)
                    if hot.contains(NSEvent.mouseLocation) { self.setExpanded(true) }
                }
                pendingExpand = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
            } else {
                pendingExpand?.cancel()
                pendingExpand = nil
            }
        }
    }

    private func setExpanded(_ on: Bool) {
        guard state.expanded != on else { return }
        state.expanded = on
        panel.ignoresMouseEvents = !on
    }
}

// MARK: - Menu bar UI

final class AppDelegate: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let store = UsageStore()
    let music = NowPlaying()
    var spotify: SpotifyWatcher!
    var island: IslandController!
    var timer: Timer?
    var menuIcon: NSImage?

    var showIsland: Bool {
        get { UserDefaults.standard.object(forKey: "showIsland") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "showIsland") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        setTitle("…", color: nil)
        item.menu = menu
        spotify = SpotifyWatcher(model: music)
        island = IslandController(store: store, music: music) { [weak self] in self?.spotify.control($0) }
        island.show(showIsland)
        rebuildMenu()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { [weak self] _ in self?.refresh() }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refresh), name: NSWorkspace.didWakeNotification, object: nil)

        UserDefaults.standard.removeObject(forKey: "unlockAnimation")
    }

    func setTitle(_ text: String, color: NSColor?) {
        guard let button = item.button else { return }
        if menuIcon == nil { menuIcon = menuBarMark() }
        button.image = menuIcon
        button.imagePosition = .imageLeading
        var attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        ]
        if let color { attrs[.foregroundColor] = color }
        button.attributedTitle = NSAttributedString(string: " " + text, attributes: attrs)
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
        isl.state = showIsland ? .on : .off
        menu.addItem(isl)
        let r = NSMenuItem(title: "Refresh", action: #selector(refresh), keyEquivalent: "r")
        r.target = self
        menu.addItem(r)
        let u = NSMenuItem(title: "Open Usage Page…", action: #selector(openUsage), keyEquivalent: "")
        u.target = self
        menu.addItem(u)
        menu.addItem(NSMenuItem(title: "Quit Flexi", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    @objc func toggleIsland() {
        showIsland.toggle()
        island.show(showIsland)
        rebuildMenu()
    }

    @objc func openUsage() {
        NSWorkspace.shared.open(URL(string: "https://claude.ai/settings/usage")!)
    }
}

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
    // Render the island states to PNGs (with a sample song), for checking the design without the screen.
    _ = NSApplication.shared
    let dir = URL(fileURLWithPath: args[i + 1])
    let store = UsageStore()
    switch fetchOnce() {
    case .success(let l): store.limits = l; store.lastUpdated = Date()
    case .failure(let e): store.error = "\(e)"
    }
    let sample = Track(title: "Sample Song Title", artist: "Sample Artist", id: "x",
                       duration: 214, position: 83, stamp: Date(), playing: true)
    let shots: [(String, Bool, Bool)] = [
        ("usage-collapsed", false, false), ("usage-expanded", false, true),
        ("music-collapsed", true, false), ("music-expanded", true, true)]
    for (name, withMusic, expanded) in shots {
        let st = IslandState()
        if let s = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }),
           let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            st.notchWidth = s.frame.width - l.width - r.width
            st.notchHeight = s.safeAreaInsets.top
        }
        st.expanded = expanded
        let music = NowPlaying()
        if withMusic { music.track = sample }
        MainActor.assumeIsolated {
            let view = IslandView(store: store, music: music, state: st, control: { _ in })
                .frame(width: IslandMetrics.windowSize.width, height: IslandMetrics.windowSize.height)
                .background(Color(white: 0.82))
            let r = ImageRenderer(content: view)
            r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("island-\(name).png"))
            }
        }
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
