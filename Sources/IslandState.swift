import SwiftUI

enum Tab: CaseIterable {
    case home, shelf, cpu
    var symbol: String {
        switch self {
        case .home: return "house.fill"
        case .shelf: return "tray.fill"
        case .cpu: return "cpu"
        }
    }
    var title: String {
        switch self {
        case .home: return "Home"
        case .shelf: return "Shelf"
        case .cpu: return "CPU"
        }
    }
}

/// Something that shows beside the notch for a moment.
enum Activity: Equatable {
    case volume(Double), brightness(Double)       // 0–1
    case power(percent: Int, pluggedIn: Bool)
    case cpu(percent: Double, process: String?)
}

final class IslandState: ObservableObject {
    @Published var expanded = false
    @Published var tab = Tab.home
    @Published var activity: Activity?
    @Published var notchWidth: CGFloat = 180
    @Published var notchHeight: CGFloat = 32
    private var hide: DispatchWorkItem?

    func show(_ a: Activity, for seconds: Double) {
        activity = a
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.activity = nil }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// How far the closed island sticks out each side of the notch.
    var wing: CGFloat {
        switch activity {
        case .volume, .brightness, .cpu: return 118
        case .power: return 92
        case nil: return 62
        }
    }
    static let expandedWidth: CGFloat = 640
    static let contentHeight: CGFloat = 182
    static let windowSize = CGSize(width: 720, height: 270)

    var size: CGSize {
        expanded ? CGSize(width: Self.expandedWidth, height: notchHeight + Self.contentHeight)
            : CGSize(width: notchWidth + wing * 2, height: notchHeight)
    }
}

/// Everything the island shows, in one place.
final class Model {
    let usage = UsageStore()
    let music = NowPlaying()
    let cpu = CPUMonitor()
    let battery = Battery()
    let agenda = Agenda()
    let lyrics = Lyrics()
    let shelf = Shelf()
    let mirror = Mirror()
    let state = IslandState()
    var media: MediaWatcher?
    var openSettings: () -> Void = {}
}
