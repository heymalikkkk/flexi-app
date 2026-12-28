import AppKit
import UniformTypeIdentifiers

/// Files parked in the notch. The shelf only remembers where they are; it never moves or deletes them.
final class Shelf: ObservableObject {
    @Published var files: [URL] = []
    private let key = "shelfBookmarks"

    func load() {
        files = (UserDefaults.standard.array(forKey: key) as? [Data] ?? []).compactMap {
            var stale = false
            return try? URL(resolvingBookmarkData: $0, options: [.withoutUI, .withoutMounting],
                            relativeTo: nil, bookmarkDataIsStale: &stale)
        }
    }

    private func save() {
        UserDefaults.standard.set(files.compactMap { try? $0.bookmarkData() }, forKey: key)
    }

    func add(_ urls: [URL]) {
        let before = files.count
        for u in urls.map(\.standardizedFileURL) where u.isFileURL && !files.contains(u) { files.append(u) }
        guard files.count > before else { return }
        save()
    }

    func remove(_ url: URL) { files.removeAll { $0 == url }; save() }
    func clear() { files = []; save() }

    func accept(_ providers: [NSItemProvider]) -> Bool {
        let usable = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        for p in usable {
            _ = p.loadObject(ofClass: URL.self) { [weak self] url, _ in
                if let url { DispatchQueue.main.async { self?.add([url]) } }
            }
        }
        return !usable.isEmpty
    }

    func airDrop() {
        let there = files.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !there.isEmpty, let s = NSSharingService(named: .sendViaAirDrop), s.canPerform(withItems: there)
        else { NSSound.beep(); return }
        NSApp.activate(ignoringOtherApps: true)
        s.perform(withItems: there)
    }
}
