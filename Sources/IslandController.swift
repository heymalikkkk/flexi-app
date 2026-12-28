import AppKit
import SwiftUI

/// Lets buttons work on the first click, without Flexi becoming the active app.
final class FirstClickHostingView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The island's window: opens on hover, swipe or file drag, and closes when the pointer leaves.
final class IslandController: NSObject {
    let panel: NSPanel
    private let model: Model
    private var state: IslandState { model.state }
    private var monitors: [Any] = []
    private var pendingExpand: DispatchWorkItem?
    private var screenFrame: NSRect = .zero
    private var waitForExit = false          // after swiping closed, don't reopen until the pointer leaves
    private var dragCount = 0                // the drag pasteboard's state when the mouse went down
    private var swipe = CGSize.zero
    private var swipeDone = false

    init(model: Model) {
        self.model = model
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: IslandState.windowSize),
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

        let host = FirstClickHostingView(rootView: IslandView(model: model))
        host.sizingOptions = []
        panel.contentView = host

        position()
        NotificationCenter.default.addObserver(self, selector: #selector(position),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handle($0) }) {
            monitors.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handle($0); return $0 }) {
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
        let s = IslandState.windowSize
        panel.setFrame(NSRect(x: f.midX - s.width / 2, y: f.maxY - s.height, width: s.width, height: s.height),
                       display: true)
    }

    func show(_ on: Bool) {
        guard panel.isVisible != on else { return }
        if on { panel.orderFrontRegardless() } else { panel.orderOut(nil); setExpanded(false) }
    }

    private func pointerInside(margin: CGFloat = 0) -> Bool {
        let s = state.size, w = s.width + margin * 2
        // Extend a few points above the screen edge so the very top pixel row counts.
        return NSRect(x: screenFrame.midX - w / 2, y: screenFrame.maxY - s.height - margin,
                      width: w, height: s.height + margin + 4).contains(NSEvent.mouseLocation)
    }

    private func handle(_ e: NSEvent) {
        guard panel.isVisible else { return }
        switch e.type {
        case .leftMouseDown: dragCount = NSPasteboard(name: .drag).changeCount
        case .leftMouseDragged: dragged()
        case .scrollWheel: scrolled(e)
        default: moved()
        }
    }

    private func moved() {
        if state.expanded {
            // Stay open while the button is held, so files can be dragged in and out.
            if NSEvent.pressedMouseButtons & 1 == 0, !pointerInside(margin: 10) { setExpanded(false) }
            return
        }
        guard pointerInside() else {
            waitForExit = false
            pendingExpand?.cancel()
            pendingExpand = nil
            return
        }
        guard Pref.on(Pref.hover), !waitForExit, pendingExpand == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingExpand = nil
            if self.pointerInside(), !self.waitForExit { self.setExpanded(true) }
        }
        pendingExpand = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// Opens the shelf when a file (not a window or a text selection) is dragged up to the notch.
    private func dragged() {
        guard !state.expanded, pointerInside(margin: 20) else { return }
        let pb = NSPasteboard(name: .drag)
        guard pb.changeCount != dragCount, pb.types?.contains(.fileURL) == true else { return }
        state.tab = .shelf
        setExpanded(true)
    }

    /// Two fingers down opens, up closes, sideways changes the song. One action per swipe.
    private func scrolled(_ e: NSEvent) {
        guard Pref.on(Pref.gestures), e.hasPreciseScrollingDeltas else { return }
        // Untimed lyrics scroll by hand, so leave swipes over them alone.
        if state.expanded, state.tab == .home, model.lyrics.scrolls,
           UserDefaults.standard.string(forKey: Pref.sidePanel) == "lyrics",
           NSEvent.mouseLocation.x > screenFrame.midX { return }
        if e.phase == .began { swipe = .zero; swipeDone = false }
        guard !swipeDone, e.phase == .changed || e.phase == .began, pointerInside() else { return }
        // Measure finger movement, whichever way "natural scrolling" is set.
        let sign: CGFloat = e.isDirectionInvertedFromDevice ? 1 : -1
        swipe.width += e.scrollingDeltaX * sign
        swipe.height += e.scrollingDeltaY * sign
        if abs(swipe.height) > 40, abs(swipe.height) > abs(swipe.width) {
            swipeDone = true
            if swipe.height > 0 {
                waitForExit = false
                setExpanded(true)
            } else if state.expanded {
                waitForExit = true
                setExpanded(false)
            }
        } else if abs(swipe.width) > 70, abs(swipe.width) > abs(swipe.height) * 2, model.music.track != nil,
                  !(state.expanded && state.tab == .shelf) {       // the shelf scrolls sideways
            swipeDone = true
            model.media?.control(swipe.width < 0 ? "next track" : "previous track")
        }
    }

    func setExpanded(_ on: Bool) {
        guard state.expanded != on else { return }
        if on {
            if state.tab == .shelf, model.shelf.files.isEmpty, NSEvent.pressedMouseButtons & 1 == 0 { state.tab = .home }
            model.agenda.day = Calendar.current.startOfDay(for: Date())      // also reloads
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        } else {
            model.mirror.stop()
        }
        state.expanded = on
        panel.ignoresMouseEvents = !on
    }
}
