import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreAudio
import DisplayPilotCore

// MARK: - Media key tap (brightness / volume keys)

/// Intercepts the hardware brightness and volume keys (NX_SYSDEFINED events).
/// Needs Accessibility permission.
final class MediaKeyTap {
    typealias Handler = (_ key: Int32, _ down: Bool, _ flags: NSEvent.ModifierFlags) -> Bool

    static let brightnessUp: Int32 = 2
    static let brightnessDown: Int32 = 3
    static let soundUp: Int32 = 0
    static let soundDown: Int32 = 1
    static let mute: Int32 = 7

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private let handler: Handler

    init(handler: @escaping Handler) { self.handler = handler }

    var isRunning: Bool { tap != nil }

    static var hasPermission: Bool { AXIsProcessTrusted() }

    static func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        guard Self.hasPermission else { return false }
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue()
            return me.handle(type: type, event: event)
        }, userInfo: refcon) else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type.rawValue == 14, let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(event)
        }
        let key = Int32((ns.data1 & 0xFFFF_0000) >> 16)
        let flags = ns.data1 & 0xFFFF
        let down = ((flags & 0xFF00) >> 8) == 0xA
        let modifiers = ns.modifierFlags
        let consumed = MainActor.assumeIsolated { handler(key, down, modifiers) }
        return consumed ? nil : Unmanaged.passUnretained(event)
    }
}

// MARK: - Global hotkeys (no permission needed)

final class HotkeyCenter {
    static let shared = HotkeyCenter()

    private var refs: [EventHotKeyRef] = []
    private var actions: [UInt32: () -> Void] = [:]
    private var nextID: UInt32 = 1
    private var handlerInstalled = false

    private func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let id = hotKeyID.id
            DispatchQueue.main.async { HotkeyCenter.shared.actions[id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }

    func register(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        installHandler()
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x4450_4C54), id: id) // 'DPLT'
        if RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
            refs.append(ref)
            actions[id] = action
        }
    }

    func unregisterAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        actions.removeAll()
    }
}

struct HotkeyDescription: Identifiable {
    let id = UUID()
    let keys: String
    let action: String
}

// MARK: - Audio routing

enum AudioRouting {
    private static func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }

    /// Default output device name when it's an HDMI / DisplayPort sink.
    static func displayOutputName() -> String? {
        guard let device: AudioDeviceID = property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0)),
              let transport: UInt32 = property(device, kAudioDevicePropertyTransportType, UInt32(0)),
              transport == kAudioDeviceTransportTypeHDMI || transport == kAudioDeviceTransportTypeDisplayPort else { return nil }
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &name) { AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0) }
        guard status == noErr, let cf = name?.takeRetainedValue() else { return "" }
        return cf as String
    }
}

// MARK: - Controller

@MainActor
final class KeyboardController: ObservableObject {
    private let hub: DisplayHub
    private lazy var tap = MediaKeyTap { [weak self] key, down, flags in
        self?.handleMediaKey(key, down: down, flags: flags) ?? false
    }
    @Published private(set) var tapActive = false
    private var defaultsObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?

    static let hotkeyList: [HotkeyDescription] = [
        HotkeyDescription(keys: "⌃⌥⌘ ↑", action: "Brightness up (display under pointer)"),
        HotkeyDescription(keys: "⌃⌥⌘ ↓", action: "Brightness down (display under pointer)"),
        HotkeyDescription(keys: "⌃⌥⇧⌘ ↑", action: "Brightness up (all displays)"),
        HotkeyDescription(keys: "⌃⌥⇧⌘ ↓", action: "Brightness down (all displays)"),
        HotkeyDescription(keys: "⌃⌥⌘ →", action: "Jump to max (XDR if available)"),
        HotkeyDescription(keys: "⌃⌥⌘ ←", action: "Jump to 50%"),
        HotkeyDescription(keys: "⌃⌥⌘ 0", action: "Reset color & boosts on all displays"),
    ]

    init(hub: DisplayHub) { self.hub = hub }

    func start() {
        reconfigure()
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconfigure() }
        }
        // Accessibility may have been granted while we weren't looking.
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconfigure() }
        }
    }

    private var hotkeysRegistered = false

    func reconfigure() {
        if Prefs.mediaKeys || Prefs.volumeKeys {
            tapActive = tap.start()
        } else {
            tap.stop()
            tapActive = false
        }
        if Prefs.hotkeys != hotkeysRegistered {
            HotkeyCenter.shared.unregisterAll()
            if Prefs.hotkeys { registerHotkeys() }
            hotkeysRegistered = Prefs.hotkeys
        }
    }

    private var permissionTimer: Timer?

    func requestAccessibility() {
        MediaKeyTap.requestPermission()
        // Permission is granted asynchronously in System Settings: keep checking
        // (for up to 10 minutes) until the tap can start.
        permissionTimer?.invalidate()
        var ticks = 0
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                ticks += 1
                guard let self else { timer.invalidate(); return }
                self.reconfigure()
                if self.tapActive || ticks > 300 || !(Prefs.mediaKeys || Prefs.volumeKeys) {
                    timer.invalidate()
                    self.permissionTimer = nil
                }
            }
        }
    }

    private func registerHotkeys() {
        let base = controlKey | optionKey | cmdKey
        HotkeyCenter.shared.register(keyCode: kVK_UpArrow, modifiers: base) { [weak self] in self?.step(.cursor, 1) }
        HotkeyCenter.shared.register(keyCode: kVK_DownArrow, modifiers: base) { [weak self] in self?.step(.cursor, -1) }
        HotkeyCenter.shared.register(keyCode: kVK_UpArrow, modifiers: base | shiftKey) { [weak self] in self?.step(.all, 1) }
        HotkeyCenter.shared.register(keyCode: kVK_DownArrow, modifiers: base | shiftKey) { [weak self] in self?.step(.all, -1) }
        HotkeyCenter.shared.register(keyCode: kVK_RightArrow, modifiers: base) { [weak self] in
            guard let self else { return }
            for c in self.hub.targets(for: .cursor) {
                c.setLevel(c.maxLevel)
                OSD.shared.show(brightnessOf: c)
            }
        }
        HotkeyCenter.shared.register(keyCode: kVK_LeftArrow, modifiers: base) { [weak self] in
            guard let self else { return }
            for c in self.hub.targets(for: .cursor) {
                c.setLevel(0.5)
                OSD.shared.show(brightnessOf: c)
            }
        }
        HotkeyCenter.shared.register(keyCode: kVK_ANSI_0, modifiers: base) { [weak self] in self?.hub.resetAll() }
    }

    private func step(_ target: KeyTarget, _ direction: Double, fine: Bool = false) {
        let delta = direction * (fine ? 1.0 / 64 : 1.0 / 16)
        for c in hub.adjustBrightness(target, by: delta) { OSD.shared.show(brightnessOf: c) }
    }

    private func handleMediaKey(_ key: Int32, down: Bool, flags: NSEvent.ModifierFlags) -> Bool {
        let fine = flags.contains(.shift) && flags.contains(.option)
        switch key {
        case MediaKeyTap.brightnessUp, MediaKeyTap.brightnessDown:
            guard Prefs.mediaKeys else { return false }
            if down { step(Prefs.keyTarget, key == MediaKeyTap.brightnessUp ? 1 : -1, fine: fine) }
            return true
        case MediaKeyTap.soundUp, MediaKeyTap.soundDown, MediaKeyTap.mute:
            guard Prefs.volumeKeys, let outputName = AudioRouting.displayOutputName() else { return false }
            let candidates = hub.controllers.filter { $0.volume != nil }
            guard let c = candidates.first(where: { !outputName.isEmpty && outputName.localizedCaseInsensitiveContains($0.info.name) })
                    ?? (candidates.count == 1 ? candidates.first : nil) else { return false }
            if down {
                if key == MediaKeyTap.mute {
                    c.setMuted(!c.muted)
                } else {
                    let delta = (fine ? 1.0 / 64 : 1.0 / 16) * (key == MediaKeyTap.soundUp ? 1 : -1)
                    c.setVolume((c.volume ?? 0) + delta)
                }
                OSD.shared.show(volumeOf: c)
            }
            return true
        default:
            return false
        }
    }
}
