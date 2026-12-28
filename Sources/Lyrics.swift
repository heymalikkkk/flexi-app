import SwiftUI

struct LyricLine: Identifiable, Equatable {
    let id: Int
    let time: Double        // seconds
    let text: String
}

/// Song lyrics from LRCLIB (lrclib.net), a free public database.
/// Looked up only while the lyrics panel is on screen.
final class Lyrics: ObservableObject {
    enum State: Equatable {
        case loading, missing, failed, instrumental
        case synced([LyricLine])
        case plain(String)
    }
    @Published var state = State.loading
    private var current: String?
    private var cache: [String: State] = [:]

    /// True while the panel shows text that scrolls by hand.
    var scrolls: Bool { if case .plain = state { return true }; return false }

    func load(_ t: Track) {
        guard current != t.id || state == .failed else { return }
        current = t.id
        if let known = cache[t.id] { state = known; return }
        state = .loading
        var q = ["track_name": t.title, "artist_name": t.artist]
        if t.duration > 0 { q["duration"] = String(Int(t.duration.rounded())) }
        request("get", q) { [weak self] r in
            switch r {
            case .success(let data?):
                self?.finish(t, Self.parse(data))
            case .success(nil):              // no exact match: search by the plain title and main artist
                self?.request("search", ["track_name": Self.plainTitle(t.title),
                                         "artist_name": Self.mainArtist(t.artist)]) { r in
                    switch r {
                    case .success(let data): self?.finish(t, data.flatMap { Self.best($0, duration: t.duration) } ?? .missing)
                    case .failure: self?.finish(t, .failed)
                    }
                }
            case .failure: self?.finish(t, .failed)
            }
        }
    }

    /// For the sample screens.
    func preview(_ t: Track, _ s: State) { current = t.id; cache[t.id] = s; state = s }

    private func finish(_ t: Track, _ s: State) {
        DispatchQueue.main.async {
            if s != .failed { self.cache[t.id] = s }
            if self.current == t.id { self.state = s }
        }
    }

    /// Gives nil when the song isn't in the database.
    private func request(_ path: String, _ query: [String: String], _ done: @escaping (Result<Data?, Error>) -> Void) {
        var c = URLComponents(string: "https://lrclib.net/api/\(path)")!
        // URLComponents leaves "+" alone, but servers read it as a space.
        c.percentEncodedQuery = query.map { k, v in
            k + "=" + (v.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        }.joined(separator: "&")
        URLSession.shared.dataTask(with: URLRequest(url: c.url!, timeoutInterval: 15)) { data, resp, err in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200, let data { done(.success(data)) }
            else if code == 404 { done(.success(nil)) }
            else { done(.failure(err ?? FetchError.http(code))) }
        }.resume()
    }

    struct Entry: Decodable {
        var duration: Double?
        var instrumental: Bool?
        var plainLyrics: String?
        var syncedLyrics: String?

        var state: State {
            let lines = Lyrics.lines(syncedLyrics ?? "")
            if !lines.isEmpty { return .synced(lines) }
            if let p = plainLyrics, !p.isEmpty { return .plain(p) }
            return instrumental == true ? .instrumental : .missing
        }
    }
    static func parse(_ d: Data) -> State { (try? JSONDecoder().decode(Entry.self, from: d))?.state ?? .missing }

    /// The closest recording by length; timed lyrics win, and a different version (over 10 s off) loses its timing.
    static func best(_ d: Data, duration: Double) -> State {
        let all = ((try? JSONDecoder().decode([Entry].self, from: d)) ?? []).filter { $0.state != .missing }
        func off(_ e: Entry) -> Double { duration > 0 ? abs((e.duration ?? 0) - duration) : 0 }
        let near = all.filter { off($0) <= 10 }.sorted { off($0) < off($1) }
        if let e = near.first(where: { if case .synced = $0.state { return true }; return false }) ?? near.first {
            return e.state
        }
        return all.lazy.compactMap(\.plainLyrics).first { !$0.isEmpty }.map(State.plain) ?? .missing
    }

    /// "Song - Remastered 2011" and "Song (feat. X)" to "Song".
    static func plainTitle(_ s: String) -> String {
        var t = s
        for mark in [" - ", " (", " ["] {
            if let r = t.range(of: mark), r.lowerBound > t.startIndex { t = String(t[..<r.lowerBound]) }
        }
        return t
    }
    static func mainArtist(_ s: String) -> String { s.components(separatedBy: ", ")[0] }

    /// Reads "[01:23.45] words" lines. A line may carry several times.
    static func lines(_ lrc: String) -> [LyricLine] {
        var out: [(Double, String)] = []
        for raw in lrc.split(whereSeparator: \.isNewline) {
            var rest = raw[...], times: [Double] = []
            while rest.first == "[", let end = rest.firstIndex(of: "]") {
                let p = rest[rest.index(after: rest.startIndex)..<end].split(separator: ":")
                if p.count == 2, let m = Double(p[0]), let s = Double(p[1]) { times.append(m * 60 + s) }
                rest = rest[rest.index(after: end)...]
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            times.forEach { out.append(($0, text)) }
        }
        return out.sorted { $0.0 < $1.0 }.enumerated().map { LyricLine(id: $0, time: $1.0, text: $1.1) }
    }

    /// The line being sung, a touch early so it can be read in time. nil before the first one.
    static func index(in lines: [LyricLine], at time: Double) -> Int? {
        lines.lastIndex { $0.time <= time + 0.25 }
    }
}

struct LyricsTile: View {
    @ObservedObject var lyrics: Lyrics
    @ObservedObject var music: NowPlaying
    let seek: (Double) -> Void

    var body: some View {
        Group {
            if let t = music.track {
                switch lyrics.state {
                case .loading: Hint(symbol: "quote.bubble", text: "Finding lyrics…")
                case .missing: Hint(symbol: "quote.bubble", text: "No lyrics found for this song")
                case .instrumental: Hint(symbol: "music.note", text: "Instrumental")
                case .failed:
                    Hint(symbol: "wifi.exclamationmark", text: "Couldn't load the lyrics", button: "Try Again") { lyrics.load(t) }
                case .synced(let lines): SyncedLyrics(lines: lines, track: t, color: music.tint, seek: seek)
                case .plain(let text):
                    ScrollView(showsIndicators: false) {
                        Text(text).font(.system(size: 12, weight: .medium)).lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                Hint(symbol: "quote.bubble", text: "Lyrics appear here when a song plays")
            }
        }
        .onAppear { if let t = music.track { lyrics.load(t) } }
        .onChange(of: music.track?.id) { if let t = music.track { lyrics.load(t) } }
    }
}

/// Follows the song. Click a line to jump to it.
struct SyncedLyrics: View {
    let lines: [LyricLine]
    let track: Track
    let color: Color
    let seek: (Double) -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: track.playing ? 0.25 : 60)) { ctx in
            let now = Lyrics.index(in: lines, at: track.elapsed(at: ctx.date))
            // One line before the current one, and what comes next.
            let first = max(0, (now ?? 0) - 1)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(lines[first..<min(lines.count, first + 4)]) { l in
                    Button { seek(l.time) } label: {
                        Text(l.text.isEmpty ? "♪" : l.text)
                            .font(.system(size: l.id == now ? 14 : 12, weight: l.id == now ? .bold : .medium))
                            .foregroundStyle(l.id == now ? color : .white.opacity(0.45))
                            .lineLimit(l.id == now ? 2 : 1)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(.easeInOut(duration: 0.3), value: now)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .clipped()
        .mask(LinearGradient(stops: [.init(color: .white, location: 0.75), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
    }
}

/// The right side of Home: calendar or lyrics, with a switch between them.
struct SidePanel: View {
    let model: Model
    @AppStorage(Pref.sidePanel) private var panel = "calendar"

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if panel == "lyrics" {
                    LyricsTile(lyrics: model.lyrics, music: model.music) { model.media?.seek(to: $0) }
                } else {
                    AgendaTile(agenda: model.agenda)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 4) {
                IconButton(symbol: "calendar", label: "Show calendar", size: 12, selected: panel != "lyrics") { panel = "calendar" }
                IconButton(symbol: "quote.bubble.fill", label: "Show lyrics", size: 12, selected: panel == "lyrics") { panel = "lyrics" }
            }
        }
    }
}
