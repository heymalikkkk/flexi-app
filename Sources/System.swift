import AppKit
import IOKit.ps

// MARK: - CPU

struct ProcessLoad: Identifiable, Equatable {
    let id: Int32            // pid
    let name: String
    let cores: Double        // 1.0 = one full core
    /// Share of the whole Mac, so it adds up to the total.
    var percent: Double { cores * 100 / Double(CPUMonitor.coreCount) }
    var isHeavy: Bool { cores >= 1 }
}

final class CPUMonitor: ObservableObject {
    static let coreCount = max(1, ProcessInfo.processInfo.activeProcessorCount)
    static let highLoad = 80.0

    @Published var total: Double?           // 0–100, all cores together
    @Published var history: [Double] = []
    @Published var own: Double = 0          // Flexi's own share of the whole Mac
    @Published var top: [ProcessLoad] = []

    /// Called once when the Mac has been busy for a while: total %, and the busiest process.
    var onHigh: ((Double, ProcessLoad?) -> Void)?
    var onUpdate: (() -> Void)?
    /// True while the CPU tab is on screen; the process list is only read then.
    var listing = false { didSet { if listing && !oldValue { baseline = nil; sampleProcesses() } } }

    private var lastTicks: (busy: UInt64, total: UInt64)?
    private var lastOwn: (cpu: Double, at: Double)?
    private var highSince: Date?
    private var lastAlert = Date.distantPast
    private var baseline: (at: Double, times: [Int32: Double])?
    private var sampling = false
    private var timer: Timer?
    private let queue = DispatchQueue(label: "flexi.cpu", qos: .utility)

    func start() {
        tick()
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        if let now = Self.ticks() {
            if let last = lastTicks, now.total > last.total {
                let p = Double(now.busy - last.busy) / Double(now.total - last.total) * 100
                total = p
                history = Array((history + [p]).suffix(60))
                checkHigh(p)
            }
            lastTicks = now
        }
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        let cpu = Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec)
            + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
        let at = ProcessInfo.processInfo.systemUptime
        if let l = lastOwn, at > l.at { own = (cpu - l.cpu) / (at - l.at) * 100 / Double(Self.coreCount) }
        lastOwn = (cpu, at)
        if listing { sampleProcesses() }
        onUpdate?()
    }

    private func checkHigh(_ p: Double) {
        guard p >= Self.highLoad else { highSince = nil; return }
        let since = highSince ?? Date()
        highSince = since
        // Busy for 10 seconds or more, and not more than one alert every 5 minutes.
        guard Date().timeIntervalSince(since) >= 9, Date().timeIntervalSince(lastAlert) > 300 else { return }
        lastAlert = Date()
        queue.async {
            let a = Self.processTimes(), t0 = ProcessInfo.processInfo.systemUptime
            Thread.sleep(forTimeInterval: 1.5)
            let list = Self.loads(from: a.mapValues(\.seconds), to: Self.processTimes(),
                                  over: ProcessInfo.processInfo.systemUptime - t0)
            DispatchQueue.main.async { self.onHigh?(self.total ?? p, list.first) }
        }
    }

    private func sampleProcesses() {
        guard !sampling else { return }
        sampling = true
        let old = baseline
        queue.async {
            var from = old
            if from == nil {                       // first look: take two readings a second apart
                from = (ProcessInfo.processInfo.systemUptime, Self.processTimes().mapValues(\.seconds))
                Thread.sleep(forTimeInterval: 1)
            }
            let now = Self.processTimes(), at = ProcessInfo.processInfo.systemUptime
            let list = Array(Self.loads(from: from!.times, to: now, over: at - from!.at).prefix(5))
            DispatchQueue.main.async {
                self.sampling = false
                self.baseline = self.listing ? (at, now.mapValues(\.seconds)) : nil
                self.top = list
            }
        }
    }

    private static func ticks() -> (busy: UInt64, total: UInt64)? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks                     // user, system, idle, nice
        let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3)
        return (busy, busy + UInt64(t.2))
    }

    /// CPU seconds used so far by every process (ps can also see system processes, which apps can't).
    static func processTimes() -> [Int32: (name: String, seconds: Double)] {
        let r = runTool("/bin/ps", ["-Aceo", "pid=,time=,comm="], timeout: 5)
        var out: [Int32: (name: String, seconds: Double)] = [:]
        for line in String(decoding: r.out, as: UTF8.self).split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard f.count == 3, let pid = Int32(f[0]) else { continue }
            out[pid] = (f[2].trimmingCharacters(in: .whitespaces), seconds(f[1]))
        }
        return out
    }

    /// "123:45.67" (minutes:seconds) or "1:02:03.45" to seconds.
    static func seconds<S: StringProtocol>(_ s: S) -> Double {
        s.split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
    }

    static func loads(from a: [Int32: Double], to b: [Int32: (name: String, seconds: Double)],
                      over dt: Double) -> [ProcessLoad] {
        guard dt > 0 else { return [] }
        return b.compactMap { pid, p in
            guard let before = a[pid], p.seconds > before else { return nil }
            return ProcessLoad(id: pid, name: p.name, cores: (p.seconds - before) / dt)
        }
        .sorted { $0.cores > $1.cores }
    }
}

// MARK: - Battery

final class Battery: ObservableObject {
    @Published var percent: Int?            // nil on a Mac without a battery
    @Published var pluggedIn = false
    /// Called when the charger is connected or disconnected, or the battery drops to 20% or 10%.
    var onEvent: (() -> Void)?

    func start() {
        read()
        let ctx = Unmanaged.passUnretained(self).toOpaque()     // lives as long as the app
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            Unmanaged<Battery>.fromOpaque(ctx!).takeUnretainedValue().read()
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        }
    }

    private func read() {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let list = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        for s in list {
            guard let d = IOPSGetPowerSourceDescription(info, s)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let now = d[kIOPSCurrentCapacityKey] as? Int,
                  let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let p = now * 100 / max
            let plugged = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let old = percent, wasPlugged = pluggedIn
            if old != p { percent = p }
            if wasPlugged != plugged { pluggedIn = plugged }
            guard let old else { return }
            let low = !plugged && [20, 10].contains { old > $0 && p <= $0 }
            if wasPlugged != plugged || low { onEvent?() }
            return
        }
    }
}
