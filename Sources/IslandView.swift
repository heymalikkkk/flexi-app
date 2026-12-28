import SwiftUI
import UniformTypeIdentifiers

// MARK: - Small pieces

let warnRed = Color(red: 1.0, green: 0.36, blue: 0.33)
let warnOrange = Color(red: 1.0, green: 0.66, blue: 0.25)

func levelColor(_ p: Double) -> Color {
    p >= 90 ? warnRed : p >= 75 ? warnOrange : Color(red: 0.42, green: 0.87, blue: 0.58)
}
func cpuColor(_ p: Double) -> Color {
    p >= CPUMonitor.highLoad ? warnRed : p >= 50 ? warnOrange : Color(red: 0.42, green: 0.87, blue: 0.58)
}
func pct(_ p: Double) -> String { "\(Int(p.rounded()))%" }

func mmss(_ s: Double) -> String {
    let t = Int(s.rounded(.down))
    return String(format: "%d:%02d", t / 60, t % 60)
}

/// The island outline: square to the screen edge, flaring into it at the top, rounded at the bottom.
struct NotchShape: Shape {
    var flare: CGFloat
    var radius: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(flare, radius) }
        set { flare = newValue.first; radius = newValue.second }
    }
    func path(in r: CGRect) -> Path {
        var p = Path()
        let left = r.minX + flare, right = r.maxX - flare
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: left, y: r.minY + flare), control: CGPoint(x: left, y: r.minY))
        p.addLine(to: CGPoint(x: left, y: r.maxY - radius))
        p.addQuadCurve(to: CGPoint(x: left + radius, y: r.maxY), control: CGPoint(x: left, y: r.maxY))
        p.addLine(to: CGPoint(x: right - radius, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: right, y: r.maxY - radius), control: CGPoint(x: right, y: r.maxY))
        p.addLine(to: CGPoint(x: right, y: r.minY + flare))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: right, y: r.minY))
        p.closeSubpath()
        return p
    }
}

struct Ring: View {
    var progress: Double
    var color: Color
    var width: CGFloat = 2.5
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.18), lineWidth: width)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, progress)))
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

struct Bar: View {
    var fraction: Double
    var color: Color
    var height: CGFloat = 5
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

struct Visualizer: View {
    var color: Color
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { i in
                    let h = 0.25 + 0.75 * abs(sin(t * (2.1 + Double(i) * 0.9) + Double(i)))
                    Capsule().fill(color).frame(width: 2.5, height: 15 * h)
                }
            }
            .frame(height: 15)
        }
        .accessibilityHidden(true)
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
                    Color.white.opacity(0.1)
                    Image(systemName: "music.note").font(.system(size: size * 0.38)).opacity(0.6)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct IconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 13
    var box: CGFloat = 28
    var selected = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold))
                .frame(width: box, height: min(box, 26))
                .background(Capsule().fill(Color.white.opacity(selected ? 0.18 : hovering ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A grey hint with an optional button, for empty and not-set-up states.
struct Hint: View {
    let symbol: String
    let text: String
    var button: String?
    var action: () -> Void = {}
    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 18)).opacity(0.5)
            Text(text).font(.system(size: 11)).opacity(0.6).multilineTextAlignment(.center)
            if let button {
                Button(action: action) {
                    Text(button).font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.16)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

func openPrivacySettings(_ pane: String) {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")!)
}

// MARK: - Island

struct IslandView: View {
    let model: Model
    @ObservedObject var state: IslandState
    @ObservedObject var music: NowPlaying

    init(model: Model) {
        self.model = model
        state = model.state
        music = model.music
    }

    var body: some View {
        let big = state.expanded
        let flare: CGFloat = big ? 14 : 6
        let shape = NotchShape(flare: flare, radius: big ? 26 : 12)
        ZStack(alignment: .top) {
            shape.fill(Color.black)
            if big {
                ExpandedView(model: model, state: state)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
            } else {
                ClosedView(model: model, state: state, music: music)
                    .transition(.opacity)
            }
        }
        .frame(width: state.size.width + flare * 2, height: state.size.height, alignment: .top)
        .clipShape(shape)
        .shadow(color: .black.opacity(big ? 0.4 : 0), radius: 10, y: 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .animation(.spring(response: 0.38, dampingFraction: 0.8), value: state.expanded)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: state.wing)
        .animation(.easeInOut(duration: 0.25), value: music.isPlaying)
    }
}

// MARK: - Closed

struct ClosedView: View {
    let model: Model
    @ObservedObject var state: IslandState
    @ObservedObject var music: NowPlaying

    var body: some View {
        if let a = state.activity {
            activity(a)
        } else if music.isPlaying {
            wings { Artwork(image: music.artwork, size: 21, radius: 5) } _: { Visualizer(color: music.tint) }
        } else {
            wings { ClosedCPU(cpu: model.cpu) } _: { ClosedUsage(store: model.usage) }
        }
    }

    func wings<L: View, R: View>(@ViewBuilder _ left: () -> L, @ViewBuilder _ right: () -> R) -> some View {
        HStack(spacing: 0) {
            left().frame(width: state.wing)
            Spacer().frame(width: state.notchWidth)
            right().frame(width: state.wing)
        }
        .frame(height: state.notchHeight)
    }

    @ViewBuilder func activity(_ a: Activity) -> some View {
        let label = Font.system(size: 12, weight: .semibold)
        switch a {
        case .volume(let v): level(v == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", "Volume", v)
        case .brightness(let v): level("sun.max.fill", "Brightness", v)
        case .power(let p, let plugged):
            wings {
                Text(plugged ? "Charging" : p <= 20 ? "Low battery" : "On battery").font(label).lineLimit(1)
            } _: {
                BatteryLabel(percent: p, pluggedIn: plugged)
            }
        case .cpu(let p, let name):
            wings {
                HStack(spacing: 5) {
                    Image(systemName: "cpu")
                    Text("CPU \(pct(p))").monospacedDigit()
                }
                .font(label).foregroundStyle(warnRed)
            } _: {
                Text(name ?? "Mac is busy").font(label).lineLimit(1).truncationMode(.tail).padding(.horizontal, 10)
            }
        }
    }

    func level(_ symbol: String, _ name: String, _ v: Double) -> some View {
        wings {
            HStack(spacing: 6) {
                Image(systemName: symbol).frame(width: 18)
                Text(name)
            }
            .font(.system(size: 12, weight: .semibold))
        } _: {
            HStack(spacing: 7) {
                Bar(fraction: v, color: .white)
                Text(pct(v * 100)).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    .frame(width: 34, alignment: .trailing)
            }
            .padding(.horizontal, 10)
        }
    }
}

struct ClosedCPU: View {
    @ObservedObject var cpu: CPUMonitor
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "cpu").font(.system(size: 11, weight: .semibold)).opacity(0.7)
            Text(cpu.total.map(pct) ?? "–").font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(cpu.total.map(cpuColor) ?? .white)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CPU \(cpu.total.map(pct) ?? "unknown")")
    }
}

struct ClosedUsage: View {
    @ObservedObject var store: UsageStore
    var body: some View {
        let p = store.session?.percent
        HStack(spacing: 5) {
            if let p { Ring(progress: p / 100, color: levelColor(p)).frame(width: 12, height: 12) }
            else { FlexiMark(height: 11) }
            Text(p.map(pct) ?? "—").font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(p.map(levelColor) ?? .white)
        }
    }
}

struct BatteryLabel: View {
    let percent: Int
    let pluggedIn: Bool
    var body: some View {
        HStack(spacing: 4) {
            Text("\(percent)%").font(.system(size: 11, weight: .semibold)).monospacedDigit()
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(0.5), lineWidth: 1)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(pluggedIn ? flexiGreenLight : percent <= 20 ? warnRed : .white)
                    .frame(width: max(2, 18 * CGFloat(percent) / 100), height: 7).padding(.leading, 2)
            }
            .frame(width: 22, height: 11)
            if pluggedIn { Image(systemName: "bolt.fill").font(.system(size: 9)).foregroundStyle(flexiGreenLight) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery \(percent)%\(pluggedIn ? ", plugged in" : "")")
    }
}

// MARK: - Open

struct ExpandedView: View {
    let model: Model
    @ObservedObject var state: IslandState

    var body: some View {
        VStack(spacing: 0) {
            // The top row sits either side of the notch.
            HStack(spacing: 0) {
                HStack(spacing: 2) {
                    ForEach(Tab.allCases, id: \.self) { t in
                        IconButton(symbol: t.symbol, label: t.title, size: 12, box: 34, selected: state.tab == t) {
                            withAnimation(.easeInOut(duration: 0.18)) { state.tab = t }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
                Spacer().frame(width: state.notchWidth)
                HStack(spacing: 4) {
                    Spacer(minLength: 0)
                    HeaderStatus(battery: model.battery, state: state)
                    MirrorButton(mirror: model.mirror) {
                        state.tab = .home
                        model.mirror.toggle()
                    }
                    IconButton(symbol: "gearshape.fill", label: "Settings", size: 12) { model.openSettings() }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(height: state.notchHeight)

            Group {
                switch state.tab {
                case .home: HomeTab(model: model)
                case .shelf: ShelfTab(shelf: model.shelf)
                case .cpu: CPUTab(cpu: model.cpu)
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 16)
            .frame(height: IslandState.contentHeight)
        }
        .padding(.horizontal, 20)
        .frame(width: IslandState.expandedWidth)
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            state.tab = .shelf
            return model.shelf.accept(providers)
        }
    }
}

struct MirrorButton: View {
    @ObservedObject var mirror: Mirror
    let action: () -> Void
    var body: some View {
        IconButton(symbol: "web.camera.fill", label: mirror.on ? "Close mirror" : "Mirror", size: 12,
                   selected: mirror.on, action: action)
    }
}

/// Battery, or the volume/brightness level while it is being changed.
struct HeaderStatus: View {
    @ObservedObject var battery: Battery
    @ObservedObject var state: IslandState
    var body: some View {
        switch state.activity {
        case .volume(let v): level(v == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", v)
        case .brightness(let v): level("sun.max.fill", v)
        default:
            if let p = battery.percent { BatteryLabel(percent: p, pluggedIn: battery.pluggedIn).padding(.trailing, 4) }
        }
    }
    func level(_ symbol: String, _ v: Double) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            Bar(fraction: v, color: .white).frame(width: 70)
        }
        .padding(.trailing, 6)
    }
}

// MARK: - Home

struct HomeTab: View {
    let model: Model
    @ObservedObject var mirror: Mirror
    init(model: Model) { self.model = model; mirror = model.mirror }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 18) {
                MusicTile(music: model.music, media: model.media)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Group {
                    if mirror.on {
                        CameraPreview(session: mirror.session)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    } else if mirror.denied {
                        Hint(symbol: "web.camera", text: "Flexi isn't allowed to use the camera",
                             button: "Open System Settings") { openPrivacySettings("Camera") }
                    } else {
                        SidePanel(model: model)
                    }
                }
                .frame(width: 270)
                .frame(maxHeight: .infinity)
            }
            .frame(height: 104)
            UsageStrip(store: model.usage, cpu: model.cpu) { model.state.tab = .cpu }
                .frame(height: 40)
        }
    }
}

struct MusicTile: View {
    @ObservedObject var music: NowPlaying
    let media: MediaWatcher?

    var body: some View {
        if let t = music.track {
            HStack(spacing: 16) {
                Button { media?.openPlayer() } label: {
                    Artwork(image: music.artwork, size: 100, radius: 14)
                        .background(
                            RoundedRectangle(cornerRadius: 14).fill(music.tint)
                                .blur(radius: 16).opacity(t.playing ? 0.45 : 0))
                        .scaleEffect(t.playing ? 1 : 0.92)
                        .opacity(t.playing ? 1 : 0.7)
                        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: t.playing)
                }
                .buttonStyle(.plain)
                .help("Open \(t.player.rawValue)")
                .accessibilityLabel("Open \(t.player.rawValue)")
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(t.artist).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        .foregroundStyle(music.tint)
                    Spacer(minLength: 0)
                    SeekBar(track: t, color: music.tint) { media?.seek(to: $0) }
                    HStack(spacing: 10) {
                        IconButton(symbol: "backward.fill", label: "Previous", size: 14, box: 32) {
                            media?.control("previous track")
                        }
                        IconButton(symbol: t.playing ? "pause.fill" : "play.fill", label: t.playing ? "Pause" : "Play",
                                   size: 20, box: 36) { media?.control("playpause") }
                        IconButton(symbol: "forward.fill", label: "Next", size: 14, box: 32) {
                            media?.control("next track")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        } else {
            Hint(symbol: "music.note", text: "Play something in Spotify or Apple Music")
        }
    }
}

struct SeekBar: View {
    let track: Track
    let color: Color
    let seek: (Double) -> Void
    @State private var dragging: Double?      // 0–1

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let now = dragging.map { $0 * track.duration } ?? track.elapsed(at: ctx.date)
            VStack(spacing: 2) {
                GeometryReader { g in
                    Bar(fraction: track.duration > 0 ? now / track.duration : 0, color: color,
                        height: dragging == nil ? 5 : 7)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { dragging = min(1, max(0, $0.location.x / g.size.width)) }
                            .onEnded { _ in
                                if let d = dragging { seek(d * track.duration) }
                                dragging = nil
                            })
                }
                .frame(height: 10)
                HStack {
                    Text(mmss(now))
                    Spacer()
                    Text(mmss(track.duration))
                }
                .font(.system(size: 10).monospacedDigit()).opacity(0.55)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Song position")
    }
}

struct AgendaTile: View {
    @ObservedObject var agenda: Agenda
    @AppStorage(Pref.calendar) private var calendarOn = false
    @AppStorage(Pref.reminders) private var remindersOn = false

    var body: some View {
        if !calendarOn && !remindersOn {
            Hint(symbol: "calendar", text: "See today's events here", button: "Turn On Calendar") { calendarOn = true }
        } else if (calendarOn && Agenda.allowed(.event)) || (remindersOn && Agenda.allowed(.reminder)) {
            AgendaList(agenda: agenda)
        } else if (calendarOn && Agenda.undecided(.event)) || (remindersOn && Agenda.undecided(.reminder)) {
            Hint(symbol: "calendar", text: "Waiting for permission", button: "Ask Again") { agenda.requestIfNeeded() }
        } else {
            Hint(symbol: "calendar", text: "Flexi isn't allowed to read your \(calendarOn ? "calendar" : "reminders")",
                 button: "Open System Settings") { openPrivacySettings(calendarOn ? "Calendars" : "Reminders") }
        }
    }
}

struct AgendaList: View {
    @ObservedObject var agenda: Agenda

    var body: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 0) {
                Text(agenda.day.formatted(.dateTime.month(.abbreviated)))
                    .font(.system(size: 14, weight: .bold)).frame(width: 38, alignment: .leading)
                ForEach(-1..<5, id: \.self) { i in
                    let d = cal.date(byAdding: .day, value: i, to: today)!
                    let selected = cal.isDate(d, inSameDayAs: agenda.day)
                    Button { agenda.day = d } label: {
                        VStack(spacing: 1) {
                            Text(d.formatted(.dateTime.weekday(.narrow))).font(.system(size: 9, weight: .medium))
                                .opacity(0.55)
                            Text(d.formatted(.dateTime.day())).font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(i == 0 && !selected ? flexiGreenLight : .white)
                                .frame(width: 24, height: 20)
                                .background(Capsule().fill(selected ? flexiGreen : .clear))
                        }
                        .frame(maxWidth: .infinity).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(d.formatted(date: .complete, time: .omitted))
                }
            }
            if agenda.items.isEmpty {
                Text(cal.isDate(agenda.day, inSameDayAs: today) ? "Nothing else today" : "Nothing planned")
                    .font(.system(size: 12)).opacity(0.5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let shown = agenda.items.count > 3 ? 2 : 3
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(agenda.items.prefix(shown)) { row($0) }
                    if agenda.items.count > shown {
                        Text("\(agenda.items.count - shown) more").font(.system(size: 10)).opacity(0.5)
                            .padding(.leading, 19)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    func row(_ i: AgendaItem) -> some View {
        HStack(spacing: 7) {
            if i.isReminder {
                Button { agenda.complete(i) } label: {
                    Image(systemName: "circle").font(.system(size: 11)).foregroundStyle(Color(nsColor: i.color))
                        .frame(width: 12, height: 15).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Mark as done").accessibilityLabel("Mark \(i.title) as done")
            } else {
                Capsule().fill(Color(nsColor: i.color)).frame(width: 3, height: 13).frame(width: 12)
            }
            Text(i.title).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 4)
            if let t = i.time {
                Text(t.formatted(date: .omitted, time: .shortened)).font(.system(size: 10)).monospacedDigit()
                    .opacity(0.55).fixedSize()
            } else if !i.isReminder {
                Text("All day").font(.system(size: 10)).opacity(0.55)
            }
        }
        .frame(height: 15)
    }
}

/// Claude limits and CPU, side by side along the bottom.
struct UsageStrip: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var cpu: CPUMonitor
    let openCPU: () -> Void

    var body: some View {
        HStack(spacing: 18) {
            if let e = store.error, store.limits.isEmpty {
                Text(e).font(.system(size: 12)).foregroundStyle(warnOrange).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if store.limits.isEmpty {
                Text("Checking Claude usage…").font(.system(size: 12)).opacity(0.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(store.limits.prefix(2)) { l in
                cell("Claude \(l.name)", l.percent, levelColor(l.percent), note(l))
            }
            Button(action: openCPU) {
                cell("CPU", cpu.total ?? 0, cpuColor(cpu.total ?? 0),
                     (cpu.total ?? 0) >= CPUMonitor.highLoad ? "Mac is busy" : "Flexi uses \(String(format: "%.1f%%", cpu.own))")
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("See what is using the CPU")
        }
    }

    /// When the last check failed, says how old the number is.
    func note(_ l: Limit) -> String {
        if store.error != nil, let t = store.lastUpdated {
            return "as of \(t.formatted(date: .omitted, time: .shortened))"
        }
        return resetText(l.resetsAt)
    }

    func cell(_ name: String, _ p: Double, _ color: Color, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                Spacer(minLength: 4)
                Text(pct(p)).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(color)
            }
            Bar(fraction: p / 100, color: color)
            Text(note).font(.system(size: 10)).opacity(0.5).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Shelf

struct ShelfTab: View {
    @ObservedObject var shelf: Shelf

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.2), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                if shelf.files.isEmpty {
                    Hint(symbol: "tray.and.arrow.down", text: "Drag files here to keep them handy")
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) { ForEach(shelf.files, id: \.self) { ShelfItem(url: $0, shelf: shelf) } }
                            .padding(.horizontal, 12)
                    }
                }
            }
            VStack(spacing: 10) {
                action("AirDrop", "dot.radiowaves.left.and.right") { shelf.airDrop() }
                action("Clear", "xmark") { shelf.clear() }
            }
            .frame(width: 92)
            .disabled(shelf.files.isEmpty)
            .opacity(shelf.files.isEmpty ? 0.4 : 1)
        }
    }

    func action(_ title: String, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 16, weight: .medium))
                Text(title).font(.system(size: 11, weight: .medium))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.1)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ShelfItem: View {
    let url: URL
    let shelf: Shelf
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 5) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 54, height: 54)
            Text(url.lastPathComponent).font(.system(size: 10)).lineLimit(2).truncationMode(.middle)
                .multilineTextAlignment(.center).frame(height: 26, alignment: .top)
        }
        .frame(width: 84, height: 100)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(hovering ? 0.1 : 0)))
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button { shelf.remove(url) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14)).padding(4).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Remove from shelf").accessibilityLabel("Remove from shelf")
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Remove from Shelf") { shelf.remove(url) }
        }
        .help(url.lastPathComponent)
    }
}

// MARK: - CPU

struct Sparkline: View {
    let values: [Double]
    let color: Color
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let pts = values.enumerated().map { i, v in
                CGPoint(x: w - CGFloat(values.count - 1 - i) * w / 59, y: h - h * min(1, max(0.02, v / 100)))
            }
            if let first = pts.first, let last = pts.last, pts.count > 1 {
                Path { p in
                    p.move(to: CGPoint(x: first.x, y: h))
                    pts.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: last.x, y: h))
                }
                .fill(LinearGradient(colors: [color.opacity(0.35), color.opacity(0.03)], startPoint: .top, endPoint: .bottom))
                Path { $0.addLines(pts) }.stroke(color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
        .background(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.15)).frame(height: 1) }
        .accessibilityHidden(true)
    }
}

struct CPUTab: View {
    @ObservedObject var cpu: CPUMonitor

    var body: some View {
        let p = cpu.total ?? 0
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(pct(p)).font(.system(size: 32, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(cpuColor(p))
                    Text(p >= CPUMonitor.highLoad ? "Mac is busy" : p >= 50 ? "Working hard" : "Running normally")
                        .font(.system(size: 12, weight: .medium)).opacity(0.75)
                }
                Sparkline(values: cpu.history, color: cpuColor(p))
                HStack {
                    Text("Last 3 minutes")
                    Spacer()
                    Text("Flexi \(String(format: "%.1f%%", cpu.own))").monospacedDigit()
                }
                .font(.system(size: 10)).opacity(0.55)
            }
            .frame(width: 220)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Using the most CPU").font(.system(size: 11, weight: .semibold)).opacity(0.6)
                    Spacer()
                    Button {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                    } label: {
                        Text("Activity Monitor").font(.system(size: 11, weight: .medium)).foregroundStyle(flexiGreenLight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if cpu.top.isEmpty {
                    Text("Measuring…").font(.system(size: 12)).opacity(0.5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ForEach(cpu.top) { row($0) }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .onAppear { cpu.listing = true }
        .onDisappear { cpu.listing = false }
    }

    func row(_ p: ProcessLoad) -> some View {
        let c = p.isHeavy ? warnRed : p.cores >= 0.5 ? warnOrange : Color.white.opacity(0.7)
        return HStack(spacing: 8) {
            Text(p.name).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
            if p.isHeavy {
                Text("Heavy").font(.system(size: 9, weight: .bold)).foregroundStyle(warnRed)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(warnRed.opacity(0.2)))
                    .help("Using more than one full processor core")
            }
            Spacer(minLength: 4)
            Bar(fraction: p.cores, color: c, height: 4).frame(width: 70)
            Text(String(format: "%.1f%%", p.percent)).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                .frame(width: 42, alignment: .trailing)
        }
        .frame(height: 17)
    }
}
