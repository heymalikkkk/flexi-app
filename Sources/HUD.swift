import AppKit
import AudioToolbox
import CoreAudio

/// The default output's volume, through CoreAudio.
enum Volume {
    private static func address(_ s: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static var device: AudioObjectID? {
        var a = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
        var id = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        let r = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id)
        return r == noErr && id != 0 ? id : nil
    }
    private static func settable(_ d: AudioObjectID, _ a: inout AudioObjectPropertyAddress) -> Bool {
        var ok = DarwinBoolean(false)
        return AudioObjectHasProperty(d, &a) && AudioObjectIsPropertySettable(d, &a, &ok) == noErr && ok.boolValue
    }

    /// nil when the output has no volume of its own (many HDMI displays).
    static var level: Float? {
        get {
            guard let d = device else { return nil }
            var a = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            guard settable(d, &a) else { return nil }
            var v = Float32(0), size = UInt32(MemoryLayout<Float32>.size)
            return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr ? v : nil
        }
        set {
            guard let d = device, var v = newValue else { return }
            var a = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            AudioObjectSetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
        }
    }
    static var muted: Bool? {
        get {
            guard let d = device else { return nil }
            var a = address(kAudioDevicePropertyMute)
            guard settable(d, &a) else { return nil }
            var v = UInt32(0), size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr ? v != 0 : nil
        }
        set {
            guard let d = device, let newValue else { return }
            var a = address(kAudioDevicePropertyMute)
            var v: UInt32 = newValue ? 1 : 0
            AudioObjectSetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v)
        }
    }
}

/// The built-in display's brightness. macOS has no public way to set it, so this looks up the system
/// framework at run time; if that ever goes away, the brightness keys just work as normal.
enum Brightness {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private static let lib = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let getter = lib.flatMap { dlsym($0, "DisplayServicesGetBrightness") }
        .map { unsafeBitCast($0, to: Get.self) }
    private static let setter = lib.flatMap { dlsym($0, "DisplayServicesSetBrightness") }
        .map { unsafeBitCast($0, to: Set.self) }
    private static var display: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8), n: UInt32 = 0
        CGGetActiveDisplayList(8, &ids, &n)
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 }
    }
    static var level: Float? {
        guard let display, let getter, setter != nil else { return nil }
        var v: Float = 0
        return getter(display, &v) == 0 ? v : nil
    }
    static func set(_ v: Float) -> Bool {
        guard let display, let setter else { return false }
        return setter(display, v) == 0
    }
}

/// Takes over the volume and brightness keys, so the level shows in the notch and not in the system's pop-up.
/// Needs the Accessibility permission.
final class HUDKeys {
    var onChange: ((Activity) -> Void)?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    static var allowed: Bool { AXIsProcessTrusted() }
    static func askForPermission() {
        _ = AXIsProcessTrustedWithOptions(
            [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    /// Starts or stops to match the setting. Safe to call often.
    func sync() {
        let want = Pref.on(Pref.hud) && Self.allowed
        if want && tap == nil { start() } else if !want && tap != nil { stop() }
    }

    private func start() {
        let me = Unmanaged.passUnretained(self).toOpaque()
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: 1 << 14 /* system-defined keys */, callback: { _, type, event, me in
            let hud = Unmanaged<HUDKeys>.fromOpaque(me!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = hud.tap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return hud.handle(event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: me)
        guard let tap else { return }
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
    }

    /// True if Flexi dealt with the key and macOS shouldn't see it.
    private func handle(_ cg: CGEvent) -> Bool {
        guard let e = NSEvent(cgEvent: cg), e.type == .systemDefined, e.subtype.rawValue == 8 else { return false }
        let key = (e.data1 & 0xFFFF_0000) >> 16
        let down = (e.data1 & 0xFF00) >> 8 == 0x0A
        let mods = e.modifierFlags.intersection([.option, .shift])
        if mods == .option { return false }                       // Option + key opens System Settings
        let step: Float = mods == [.option, .shift] ? 1 / 64 : 1 / 16
        switch key {
        case 0, 1:                                                // volume up, down
            guard let v = Volume.level else { return false }
            guard down else { return true }
            let new = min(1, max(0, v + (key == 0 ? step : -step)))
            Volume.level = new
            if Volume.muted == true { Volume.muted = false }
            onChange?(.volume(Double(new)))
        case 7:                                                   // mute
            guard let m = Volume.muted else { return false }
            guard down else { return true }
            Volume.muted = !m
            onChange?(.volume(m ? Double(Volume.level ?? 0) : 0))
        case 2, 3:                                                // brightness up, down
            guard let v = Brightness.level else { return false }
            guard down else { return true }
            let new = min(1, max(0, v + (key == 2 ? step : -step)))
            guard Brightness.set(new) else { return false }
            onChange?(.brightness(Double(new)))
        default: return false
        }
        return true
    }
}
