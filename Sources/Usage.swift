// Flexi — shows your Claude usage-limit percentage in the macOS menu bar,
// plus an "island" around the MacBook notch that expands when you hover it.
// The island also shows what's playing in Spotify, with play/pause/skip controls.
// Reads the Claude Code login from the Keychain and asks Anthropic's usage endpoint.
import AppKit
import SwiftUI
import Foundation

struct Limit: Identifiable, Codable {
    let name: String
    let percent: Double
    let resetsAt: Date?
    var id: String { name }
}

enum FetchError: Error, CustomStringConvertible {
    case noLogin, expired, unauthorized, http(Int), bad(String)
    case limited(TimeInterval)       // asked to wait this many seconds
    var description: String {
        switch self {
        case .noLogin: return "Not logged in to Claude Code"
        case .expired, .unauthorized: return "Signed out — log in to Claude Code again"
        case .http(let c): return "Server error (\(c))"
        case .bad(let s): return s
        case .limited: return "Claude is limiting usage checks for now"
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
        if code == 429 {
            let wait = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
            result = .failure(FetchError.limited(wait ?? 0))
            return
        }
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

    /// No check happens before this.
    private(set) var nextCheck = Date.distantPast
    /// True while Claude has asked Flexi to wait; Refresh waits too.
    private(set) var limited = false
    private var failures = 0
    static let interval: TimeInterval = 300
    private static let key = "lastUsage"
    private struct Saved: Codable { var limits: [Limit]; var at: Date }

    /// The numbers from before a restart, unless a limit has been reset since.
    func restore(now: Date = Date()) {
        guard let d = UserDefaults.standard.data(forKey: Self.key),
              let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        limits = s.limits
        lastUpdated = s.at
        dropOutdated(now: now)
    }

    /// Old numbers stay on screen through a passing problem, but not past their reset or a lost login.
    func apply(_ result: Result<[Limit], Error>, now: Date = Date()) {
        switch result {
        case .success(let l):
            limits = l
            error = nil
            lastUpdated = now
            failures = 0
            limited = false
            nextCheck = now.addingTimeInterval(Self.interval)
            if let d = try? JSONEncoder().encode(Saved(limits: l, at: now)) {
                UserDefaults.standard.set(d, forKey: Self.key)
            }
        case .failure(let e):
            failures += 1
            var wait = min(1800, Self.interval * pow(2, Double(min(failures, 5) - 1)))    // 5, 10, 20, 30 minutes
            limited = false
            switch e as? FetchError {
            case .limited(let asked):
                limited = true
                wait = max(wait, min(asked, 6 * 3600))
            case .noLogin, .expired, .unauthorized:
                limits = []
                wait = Self.interval
            case .http, .bad: break
            case nil: wait = 60                    // no internet: try again soon
            }
            nextCheck = now.addingTimeInterval(wait)
            dropOutdated(now: now)
            let text = e is FetchError ? "\(e)" : "Can't reach Claude. Check your internet connection"
            error = limited ? "\(text). Next check at \(nextCheck.formatted(date: .omitted, time: .shortened))" : text
        }
    }

    private func dropOutdated(now: Date) {
        if limits.contains(where: { ($0.resetsAt ?? .distantFuture) <= now }) { limits = [] }
    }
}

