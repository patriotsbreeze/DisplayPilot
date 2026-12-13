import AppKit
import Combine
import CoreGraphics
import CPrivateAPI

/// State and actions for one display: unified brightness (software dim →
/// hardware → XDR boost), DDC controls, color, resolution and rotation.
@MainActor
public final class DisplayController: ObservableObject, Identifiable {
    public nonisolated let id: CGDirectDisplayID
    public let key: String

    @Published public private(set) var info: DisplayInfo
    @Published public var settings: DisplaySettings {
        didSet { if settings != oldValue { scheduleSave() } }
    }

    @Published public private(set) var level: Double = 1
    @Published public private(set) var contrast: Double?
    @Published public private(set) var volume: Double?
    @Published public private(set) var muted = false
    @Published public private(set) var inputSource: UInt16?
    @Published public private(set) var ddcBrightnessSupported = false
    @Published public private(set) var probing = true
    @Published public private(set) var modes: [DisplayMode] = []
    @Published public private(set) var currentMode: DisplayMode?
    @Published public private(set) var rotation: Int?
    @Published public private(set) var canRotate = false

    public let nativeBrightness: Bool
    public private(set) var ddc: DDCChannel?
    private var ddcMax: [UInt8: UInt16] = [:]
    private var lastHardware: Double?
    private var saveWork: DispatchWorkItem?
    private var probeAttempts = 0
    /// Result of the last completed probe (nil = never probed).
    private var probedHardware: Bool?
    /// Level requested while a probe was running; applied when it finishes.
    private var pendingLevel: Double?
    private var retryWork: DispatchWorkItem?
    /// Display the dim / XDR overlay windows were last placed on.
    private var appliedOverlayTarget: CGDirectDisplayID?
    private var appliedBoost = 1.0
    weak var hub: DisplayHub?

    /// - Parameter key: persistent settings key; defaults to `info.persistentKey`
    ///   (the hub passes a disambiguated key when two monitors report the same EDID).
    init(info: DisplayInfo, key: String? = nil, ddc: DDCChannel?, hub: DisplayHub?) {
        self.id = info.id
        self.info = info
        self.key = key ?? info.persistentKey
        self.ddc = ddc
        self.hub = hub
        self.nativeBrightness = DPNativeBrightnessSupported(info.id)
        let storageKey = key ?? info.persistentKey
        var loaded = SettingsStore.load(storageKey)
        if info.isVirtual && !SettingsStore.exists(storageKey) { loaded.dimMethod = .overlay }
        self.settings = loaded
        reloadModes()
        probe()
    }

    // MARK: Derived

    public var displayName: String {
        if let name = settings.customName, !name.isEmpty { return name }
        return info.name
    }

    public var hasHardwareBrightness: Bool { nativeBrightness || ddcBrightnessSupported }
    public var hasDDC: Bool { ddc != nil && ddcBrightnessSupported }
    public var xdrSupported: Bool { EDRBoostManager.isSupported(overlayTargetID) }
    public var xdrMaxFactor: Double { max(1, min(EDRBoostManager.potentialHeadroom(overlayTargetID), hub?.xdrCap ?? 2)) }
    public var minLevel: Double { hasHardwareBrightness && settings.dimBelowMinimum ? -1 : 0 }
    public var maxLevel: Double { xdrSupported && settings.extendedBrightness ? 2 : 1 }

    /// When HiDPI scaling is on, the physical display mirrors a backing virtual
    /// screen: modes and overlays then live on that screen.
    public var modeSourceID: CGDirectDisplayID {
        hub?.virtualScreens.backingDisplayID(forKey: key) ?? id
    }

    /// Main display, counting a HiDPI backing screen as this display.
    public var isMain: Bool { CGDisplayIsMain(modeSourceID) != 0 }

    var overlayTargetID: CGDirectDisplayID {
        NSScreen.screen(for: id) != nil ? id : modeSourceID
    }

    public var isHiDPIScalingActive: Bool { hub?.virtualScreens.backingDisplayID(forKey: key) != nil }

    public var summary: String {
        guard let m = currentMode else { return "" }
        var parts = [m.sizeLabel]
        if m.refreshRate > 0 { parts.append(m.refreshLabel) }
        if m.isHiDPI { parts.append("HiDPI") }
        return parts.joined(separator: " · ")
    }

    // MARK: Lifecycle

    func update(info newInfo: DisplayInfo) {
        if newInfo != info { info = newInfo }
        reloadModes()
    }

    /// Attaches (or, with `replace`, swaps) the DDC channel and re-probes.
    func attach(ddc channel: DDCChannel?, replace: Bool = false) {
        guard let channel, ddc == nil || (replace && ddc !== channel) else { return }
        ddc = channel
        ddcBrightnessSupported = false
        probeAttempts = 0
        probe()
    }

    /// Re-tries DDC detection, e.g. after wake: slow monitors often miss the first probe.
    func reprobeIfNeeded() {
        guard ddc != nil, !ddcBrightnessSupported, !probing, !info.isBuiltin else { return }
        probeAttempts = 0
        probe()
    }

    private func probe() {
        probing = true
        canRotate = DisplayConfigurator.canRotate(id)
        rotation = DisplayConfigurator.rotation(id)

        if nativeBrightness {
            var value: Float = 0
            if DPGetNativeBrightness(id, &value) { lastHardware = Double(value) }
        }

        guard let ddc, !info.isBuiltin else {
            finishProbe()
            return
        }
        probeAttempts += 1
        ddc.read(.brightness) { [weak self] value in
            guard let self else { return }
            if let value, value.max > 0 {
                self.ddcBrightnessSupported = true
                self.ddcMax[VCP.brightness.rawValue] = value.max
                self.lastHardware = Double(value.current) / Double(value.max)
            } else {
                self.scheduleProbeRetry()
            }
            self.finishProbe()
            guard self.ddcBrightnessSupported else { return }
            ddc.read(.contrast) { [weak self] v in
                guard let self, let v, v.max > 0 else { return }
                self.ddcMax[VCP.contrast.rawValue] = v.max
                self.contrast = Double(v.current) / Double(v.max)
            }
            ddc.read(.volume) { [weak self] v in
                guard let self, let v, v.max > 0 else { return }
                self.ddcMax[VCP.volume.rawValue] = v.max
                self.volume = Double(v.current) / Double(v.max)
            }
            ddc.read(.mute) { [weak self] v in
                guard let self, let v else { return }
                self.muted = v.current == 1
            }
            ddc.read(.inputSource) { [weak self] v in
                guard let self, let v else { return }
                self.inputSource = v.current & 0xFF
            }
        }
    }

    /// Monitors that answer slowly (or only after wake) get a few more tries
    /// in the background; the display works in software mode meanwhile.
    private func scheduleProbeRetry() {
        let delays: [Double] = [3, 10, 30]
        guard probeAttempts <= delays.count else { return }
        retryWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.ddcBrightnessSupported, !self.probing else { return }
            self.probe()
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delays[probeAttempts - 1], execute: work)
    }

    private func finishProbe() {
        probing = false
        defer {
            if let pending = pendingLevel {
                pendingLevel = nil
                setLevel(pending)
            }
        }
        // A retry that didn't change anything (still software / still hardware)
        // must not reset the current state, e.g. an active XDR boost.
        let isFirstProbe = probedHardware == nil
        guard isFirstProbe || probedHardware != hasHardwareBrightness else { return }
        probedHardware = hasHardwareBrightness
        let saved = settings.level
        if hasHardwareBrightness {
            if let saved, saved < 0, settings.dimBelowMinimum {
                setLevel(saved, persist: false)
            } else {
                // The monitor itself remembers its backlight: show that, and make
                // sure no software dim / boost from an earlier mode lingers.
                level = lastHardware ?? 1
                applySoftware(dim: 1)
                setBoost(1)
            }
        } else if settings.levelIsSoftware != false {
            // Only re-apply levels that were saved as software dimming, never a
            // hardware backlight level (that would dim twice).
            setLevel(min(saved ?? 1, 1), persist: false)
        } else {
            setLevel(1, persist: false)
        }
        if isFirstProbe { restoreResolutionIfNeeded() }
    }

    // MARK: Brightness

    public func setLevel(_ value: Double, persist: Bool = true) {
        // While detection runs we don't yet know whether the level means
        // hardware or software brightness; user input waits for the result.
        if probing && persist {
            pendingLevel = value
            return
        }
        let v = min(max(value, minLevel), maxLevel)
        level = v
        var dim = 1.0
        var boost = 1.0
        if hasHardwareBrightness {
            let hardware: Double
            if v < 0 {
                hardware = 0
                dim = 1 + 0.85 * v
            } else if v <= 1 {
                hardware = v
            } else {
                hardware = 1
                boost = 1 + (v - 1) * (xdrMaxFactor - 1)
            }
            writeHardware(hardware)
        } else if v <= 1 {
            dim = 0.15 + 0.85 * max(v, 0)
        } else {
            boost = 1 + (v - 1) * (xdrMaxFactor - 1)
        }
        applySoftware(dim: dim)
        setBoost(boost)
        if persist {
            settings.level = v
            settings.levelIsSoftware = !hasHardwareBrightness
        }
    }

    private func setBoost(_ boost: Double) {
        appliedBoost = boost
        retarget()
        EDRBoostManager.shared.set(overlayTargetID, factor: boost)
    }

    /// Moves overlay windows when the screen hosting them changed (HiDPI scaling
    /// switches the display onto / off its backing virtual screen).
    private func retarget() {
        let target = overlayTargetID
        if let old = appliedOverlayTarget, old != target {
            EDRBoostManager.shared.remove(old)
            DimOverlayManager.shared.remove(old)
        }
        appliedOverlayTarget = target
    }

    /// Re-creates dim / XDR overlays on the current target screen. Called by the
    /// hub after display reconfiguration, which can drop overlay windows.
    func reapplyOverlays() {
        guard !probing else { return }
        retarget()
        if settings.dimMethod == .overlay { DimOverlayManager.shared.set(overlayTargetID, factor: softwareDim) }
        EDRBoostManager.shared.set(overlayTargetID, factor: appliedBoost)
    }

    /// Adds `delta` to the unified level (keyboard / hotkeys).
    public func adjust(by delta: Double) {
        var target = level + delta
        // Pause briefly at the hardware edges so you don't fall into dim/XDR zones by accident.
        if level > 0, target < 0, level - 0 > 0.001 { target = 0 }
        if level < 1, target > 1, 1 - level > 0.001 { target = 1 }
        setLevel(target)
    }

    private func writeHardware(_ value: Double) {
        if let last = lastHardware, abs(last - value) < 0.0005 { return }
        lastHardware = value
        if nativeBrightness {
            _ = DPSetNativeBrightness(id, Float(value))
        } else if let ddc, ddcBrightnessSupported {
            let maxValue = Double(ddcMax[VCP.brightness.rawValue] ?? 100)
            ddc.write(.brightness, UInt16((value * maxValue).rounded()))
        }
    }

    private var softwareDim = 1.0

    private func applySoftware(dim: Double) {
        softwareDim = dim
        retarget()
        switch settings.dimMethod {
        case .gamma:
            DimOverlayManager.shared.remove(overlayTargetID)
            GammaController.shared.apply(id, dim: dim, color: settings.color)
        case .overlay:
            GammaController.shared.apply(id, dim: 1, color: settings.color)
            DimOverlayManager.shared.set(overlayTargetID, factor: dim)
        }
    }

    /// Picks up brightness changes made outside DisplayPilot (keyboard, ambient light sensor).
    func pollNativeBrightness() -> Double? {
        guard nativeBrightness else { return nil }
        var value: Float = 0
        guard DPGetNativeBrightness(id, &value) else { return nil }
        let v = Double(value)
        guard abs(v - (lastHardware ?? -1)) > 0.004 else { return v }
        lastHardware = v
        if level >= 0, level <= 1 {
            level = v
        } else {
            // In the dim or XDR zone the backlight must stay pinned (0 or 100%);
            // undo changes made by the ambient light sensor / Control Center.
            let pinned: Double = level < 0 ? 0 : 1
            if abs(v - pinned) > 0.004 { writeHardware(pinned) }
        }
        return v
    }

    public var levelLabel: String {
        if level < 0 { return "\(Int(((1 + 0.85 * level) * 100).rounded()))% dim" }
        if level > 1 { return "XDR \(Int((100 + (level - 1) * (xdrMaxFactor - 1) * 100).rounded()))%" }
        return "\(Int((level * 100).rounded()))%"
    }

    // MARK: DDC controls

    private func ddcValue(_ vcp: VCP, _ fraction: Double) -> UInt16 {
        UInt16((min(max(fraction, 0), 1) * Double(ddcMax[vcp.rawValue] ?? 100)).rounded())
    }

    public func setContrast(_ value: Double) {
        contrast = value
        ddc?.write(.contrast, ddcValue(.contrast, value))
    }

    public func setVolume(_ value: Double) {
        let v = min(max(value, 0), 1)
        volume = v
        ddc?.write(.volume, ddcValue(.volume, v))
        if muted && v > 0 { setMuted(false) }
    }

    public func setMuted(_ value: Bool) {
        muted = value
        ddc?.write(.mute, value ? 1 : 2)
    }

    public func setInput(_ value: UInt16) {
        inputSource = value
        ddc?.write(.inputSource, value)
    }

    /// DPMS standby/off via DDC (wake by switching input or touching the monitor).
    public func powerOff() { ddc?.write(.powerMode, 0x05) }

    public func sendRawDDC(code: UInt8, value: UInt16) { ddc?.write(code, value) }

    public func readRawDDC(code: UInt8, completion: @escaping (DDCValue?) -> Void) {
        guard let ddc else { completion(nil); return }
        ddc.read(code, completion: completion)
    }

    // MARK: Color

    public func setColor(_ color: ColorAdjustment) {
        settings.color = color
        applySoftware(dim: softwareDim)
    }

    public func setDimMethod(_ method: DimMethod) {
        settings.dimMethod = method
        DimOverlayManager.shared.remove(overlayTargetID)
        GammaController.shared.restore(id)
        setLevel(level, persist: false)
    }

    func reapplySoftware() { applySoftware(dim: softwareDim) }

    // MARK: Resolution

    public func reloadModes() {
        let source = modeSourceID
        modes = DisplayModes.all(for: source)
        currentMode = DisplayModes.current(for: source)
    }

    public func setMode(_ mode: DisplayMode) {
        guard DisplayModes.set(mode, on: modeSourceID) else { return }
        if isHiDPIScalingActive {
            settings.hiDPIWidth = mode.width
            settings.hiDPIHeight = mode.height
        }
        settings.savedModeWidth = mode.width
        settings.savedModeHeight = mode.height
        settings.savedModeHiDPI = mode.isHiDPI
        settings.savedModeRefresh = mode.refreshRate
        reloadModes()
    }

    /// Modes grouped by logical size, each group holding its refresh variants.
    public var modeGroups: [(key: String, modes: [DisplayMode])] {
        var order: [String] = []
        var groups: [String: [DisplayMode]] = [:]
        for m in modes {
            if groups[m.sizeKey] == nil { order.append(m.sizeKey) }
            groups[m.sizeKey, default: []].append(m)
        }
        return order.map { ($0, groups[$0]!) }
    }

    private func restoreResolutionIfNeeded() {
        guard settings.protectResolution, !isHiDPIScalingActive,
              let w = settings.savedModeWidth, let h = settings.savedModeHeight,
              let current = currentMode,
              current.width != w || current.height != h || current.isHiDPI != (settings.savedModeHiDPI ?? current.isHiDPI),
              let mode = DisplayModes.best(for: id, width: w, height: h, hiDPI: settings.savedModeHiDPI, refresh: settings.savedModeRefresh)
        else { return }
        DisplayModes.set(mode, on: id)
        reloadModes()
    }

    // MARK: Rotation

    public func setRotation(_ degrees: Int) {
        guard DisplayConfigurator.setRotation(id, degrees: degrees) else { return }
        rotation = degrees
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.rotation = DisplayConfigurator.rotation(self?.id ?? 0)
            self?.reloadModes()
        }
    }

    // MARK: Persistence

    private func scheduleSave() {
        saveWork?.cancel()
        let snapshot = settings
        let key = key
        let work = DispatchWorkItem { SettingsStore.save(snapshot, for: key) }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func flushSave() {
        saveWork?.cancel()
        SettingsStore.save(settings, for: key)
    }

    func teardown() {
        retryWork?.cancel()
        flushSave()
        for target in Set([overlayTargetID, appliedOverlayTarget ?? overlayTargetID]) {
            EDRBoostManager.shared.remove(target)
            DimOverlayManager.shared.remove(target)
        }
        GammaController.shared.restore(id)
    }

    // MARK: Profiles

    func snapshot() -> DisplayProfile.Entry {
        DisplayProfile.Entry(
            level: level,
            contrast: contrast,
            volume: volume,
            color: settings.color,
            modeWidth: currentMode?.width,
            modeHeight: currentMode?.height,
            modeHiDPI: currentMode?.isHiDPI,
            modeRefresh: currentMode?.refreshRate
        )
    }

    func apply(_ entry: DisplayProfile.Entry) {
        if let w = entry.modeWidth, let h = entry.modeHeight,
           currentMode?.width != w || currentMode?.height != h || currentMode?.isHiDPI != entry.modeHiDPI,
           let mode = DisplayModes.best(for: modeSourceID, width: w, height: h, hiDPI: entry.modeHiDPI, refresh: entry.modeRefresh) {
            setMode(mode)
        }
        settings.color = entry.color
        reapplySoftware()
        if let l = entry.level { setLevel(l) }
        if let c = entry.contrast, contrast != nil { setContrast(c) }
        if let v = entry.volume, volume != nil { setVolume(v) }
    }
}
