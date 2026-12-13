import AppKit
import Combine
import CoreGraphics

public struct DisconnectedDisplay: Identifiable, Hashable, Sendable {
    public let id: CGDirectDisplayID
    public let name: String
    public let key: String
}

/// Which displays keyboard / hotkey brightness changes go to.
public enum KeyTarget: String, CaseIterable, Identifiable, Sendable {
    case cursor
    case all
    case externals

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .cursor: return "Display under the pointer"
        case .all: return "All displays"
        case .externals: return "External displays only"
        }
    }
}

/// Root object: tracks every connected display, owns virtual screens, profiles,
/// brightness sync and gamma watchdog.
@MainActor
public final class DisplayHub: ObservableObject {
    @Published public private(set) var controllers: [DisplayController] = []
    @Published public private(set) var disconnected: [DisconnectedDisplay] = []
    @Published public private(set) var profiles: [DisplayProfile] = []
    @Published public private(set) var lastError: String?
    /// A HiDPI switch the user still has to confirm; reverted automatically at `deadline`.
    @Published public private(set) var hiDPIConfirmation: HiDPIConfirmation?

    public let virtualScreens: VirtualDisplayManager
    private let defaults: UserDefaults
    private var ddcChannels: [CGDirectDisplayID: DDCChannel] = [:]
    private var refreshWork: DispatchWorkItem?
    private var timer: Timer?
    private var lastBuiltInBrightness: Double?
    private var observers: [NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []
    private var hiDPIPending: Set<String> = []
    /// Bumped on every HiDPI on/off so delayed steps of an older request bail out.
    private var hiDPIGeneration: [String: Int] = [:]
    /// Panel mode before HiDPI scaling was switched on, restored when it's switched off.
    private var hiDPIPreviousMode: [String: CGDisplayMode] = [:]
    /// Panel modes to put back when a display that dropped out during an
    /// unconfirmed HiDPI switch comes back online.
    private var pendingModeRestore: [String: SavedMode] = [:]
    /// HiDPI backings whose physical display went offline. Kept for a few
    /// seconds so a short dropout (HDMI resync, monitor waking up) re-mirrors
    /// the existing backing in one step instead of rebuilding it.
    private var orphanedBackings: [String: DispatchWorkItem] = [:]
    private static let orphanGraceSeconds: TimeInterval = 4
    /// Recent times the HiDPI mirror had to be restored, per display key.
    private var mirrorRestores: [String: [Date]] = [:]
    private var reportedGammaConflicts: Set<CGDirectDisplayID> = []
    private static let maxMirrorRestores = 3
    private static let mirrorRestoreWindow: TimeInterval = 60

    struct SavedMode {
        let width: Int, height: Int, pixelWidth: Int, refresh: Double
        init(_ m: CGDisplayMode) { width = m.width; height = m.height; pixelWidth = m.pixelWidth; refresh = m.refreshRate }
        func find(on id: CGDirectDisplayID) -> CGDisplayMode? {
            DisplayModes.cgModes(id).filter { $0.width == width && $0.height == height && $0.pixelWidth == pixelWidth && $0.isUsableForDesktopGUI() }
                .min { abs($0.refreshRate - refresh) < abs($1.refreshRate - refresh) }
        }
    }
    private static let profilesKey = "profiles.v1"

    public var xdrCap: Double {
        let v = defaults.double(forKey: "xdrCap")
        return v > 1 ? v : 2
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.virtualScreens = VirtualDisplayManager(defaults: defaults)
        if let data = defaults.data(forKey: Self.profilesKey),
           let decoded = try? JSONDecoder().decode([DisplayProfile].self, from: data) {
            profiles = decoded
        }
        virtualScreens.objectWillChange
            .sink { [weak self] in self?.scheduleRefresh(delay: 0.6) }
            .store(in: &cancellables)
    }

    /// Call once at launch.
    public func start(monitor: Bool = true) {
        virtualScreens.connectOnLaunchScreens()
        refresh()
        guard monitor else { return }

        let pointer = Unmanaged.passUnretained(self).toOpaque()
        CGDisplayRegisterReconfigurationCallback({ _, flags, userInfo in
            guard let userInfo, !flags.contains(.beginConfigurationFlag) else { return }
            let hub = Unmanaged<DisplayHub>.fromOpaque(userInfo).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { hub.scheduleRefresh() } }
        }, pointer)

        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.mirrorRestores.removeAll()
                GammaController.shared.resetConflicts()
                self?.scheduleRefresh(delay: 2)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    self?.controllers.forEach {
                        $0.reapplySoftware()
                        $0.reprobeIfNeeded()
                    }
                }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleRefresh()
                EDRBoostManager.shared.refreshFrames()
                DimOverlayManager.shared.refreshFrames()
            }
        })

        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    // MARK: Refresh

    public func scheduleRefresh(delay: TimeInterval = 0.3) {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    public func refresh() {
        dpDebug("refresh: online \(DisplayEnumerator.onlineDisplayIDs())")
        let backing = virtualScreens.backingDisplayIDs
        let infos = DisplayEnumerator.allDisplays().filter { !backing.contains($0.id) }
        let onlineIDs = Set(infos.map(\.id))

        // DDC matching is deterministic (by display-controller node), so when a
        // display has no channel yet, re-match all externals and only replace
        // channels whose assignment actually changed.
        let externals = infos.filter { !$0.isBuiltin && !$0.isVirtual }
        if externals.contains(where: { ddcChannels[$0.id] == nil }) {
            let fresh = DDCServiceLocator.channels(for: externals)
            for (id, channel) in fresh {
                if let existing = ddcChannels[id], existing.node != nil, existing.node == channel.node { continue }
                ddcChannels[id] = channel
            }
        }
        ddcChannels = ddcChannels.filter { onlineIDs.contains($0.key) }


        var next: [DisplayController] = []
        for info in infos {
            if let existing = controllers.first(where: { $0.id == info.id }) {
                existing.update(info: info)
                existing.attach(ddc: ddcChannels[info.id], replace: true)
                next.append(existing)
            } else {
                next.append(DisplayController(info: info, key: settingsKey(for: info), ddc: ddcChannels[info.id], hub: self))
            }
        }
        let nextKeys = Set(next.map(\.key))
        for gone in controllers where !onlineIDs.contains(gone.id) {
            let wasUnconfirmed = hiDPIConfirmation?.key == gone.key
            if wasUnconfirmed {
                // Dropped out while the user was still deciding: the monitor most
                // likely can't show the mode. Undo it when it comes back.
                hiDPIConfirmation = nil
                if let previous = hiDPIPreviousMode[gone.key] { pendingModeRestore[gone.key] = SavedMode(previous) }
                lastError = "\(gone.displayName) lost its signal after HiDPI scaling was turned on, so it was turned off again."
            }
            gone.teardown()
            GammaController.shared.forget(gone.id)
            // A HiDPI backing screen without its physical display would linger
            // as an invisible desktop (possibly holding the menu bar), but a short
            // dropout shouldn't destroy and rebuild it: wait before removing it.
            if !nextKeys.contains(gone.key), virtualScreens.backingDisplayID(forKey: gone.key) != nil {
                // An unconfirmed switch that lost the signal is being undone: drop it now.
                scheduleOrphanRemoval(gone.key, after: wasUnconfirmed ? 0 : Self.orphanGraceSeconds)
            }
        }
        for key in nextKeys {
            if let work = orphanedBackings.removeValue(forKey: key) {
                dpDebug("hidpi: \(key) came back, keeping its backing")
                work.cancel()
            }
        }
        controllers = next.sorted { a, b in
            if a.info.isBuiltin != b.info.isBuiltin { return a.info.isBuiltin }
            if a.info.isVirtual != b.info.isVirtual { return !a.info.isVirtual }
            return a.info.bounds.minX < b.info.bounds.minX
        }
        for c in controllers {
            if let saved = pendingModeRestore.removeValue(forKey: c.key), !c.isHiDPIScalingActive, let mode = saved.find(on: c.id) {
                DisplayConfigurator.transact(.forSession) { CGConfigureDisplayWithDisplayMode($0, c.id, mode, nil) }
            }
            maintainHiDPI(c)
            c.reapplyOverlays()
        }
        disconnected.removeAll { onlineIDs.contains($0.id) && CGDisplayIsActive($0.id) != 0 }
    }

    /// Settings key for a display. Monitors that report identical EDID data
    /// (common with cheap panels) would share a key, so the first display seen
    /// with a key owns it and later ones get their UUID appended. The
    /// assignment is remembered, so it doesn't depend on connection order later.
    private func settingsKey(for info: DisplayInfo) -> String {
        let storeKey = "displayKeys.v1"
        var assignments = defaults.dictionary(forKey: storeKey) as? [String: String] ?? [:]
        if let existing = assignments[info.uuid] { return existing }
        let base = info.persistentKey
        let owner = assignments.first { $0.value == base }?.key
        let key = (owner == nil || owner == info.uuid) ? base : "\(base)-\(info.uuid)"
        assignments[info.uuid] = key
        defaults.set(assignments, forKey: storeKey)
        return key
    }

    /// Mirroring makes macOS pick the panel mode itself, sometimes a lower one;
    /// put the panel on its native resolution at the given refresh rate. Done a
    /// bounded number of times per activation so we never fight another app.
    private func pinNativeMode(_ physical: CGDirectDisplayID, refresh: Double) {
        guard let native = DisplayModes.nativeCGMode(for: physical, refresh: refresh),
              let current = CGDisplayCopyDisplayMode(physical) else { return }
        // Already showing at least native detail at the same refresh rate: leave it.
        if current.pixelWidth >= native.pixelWidth, current.pixelHeight >= native.pixelHeight,
           abs(current.refreshRate - native.refreshRate) < 1 { return }
        dpDebug("hidpi: pin native \(physical) from \(current.pixelWidth)x\(current.pixelHeight)@\(current.refreshRate)")
        DisplayConfigurator.transact(.forSession) { CGConfigureDisplayWithDisplayMode($0, physical, native, nil) }
    }

    /// Keeps HiDPI scaling in the state the settings ask for: creates the backing
    /// screen when missing and restores the mirror macOS sometimes drops on wake.
    private func maintainHiDPI(_ c: DisplayController) {
        guard c.settings.hiDPIScaling, !hiDPIPending.contains(c.key) else { return }
        if let backingID = virtualScreens.backingDisplayID(forKey: c.key) {
            if CGDisplayMirrorsDisplay(c.id) != backingID {
                // macOS dropped the mirror (e.g. on wake). Restore it with the panel
                // on its native mode at the refresh rate it had before HiDPI, but
                // not endlessly if something else keeps undoing it.
                guard allowMirrorRestore(c) else { return }
                dpDebug("hidpi: restoring mirror \(c.id) -> \(backingID) (was \(CGDisplayMirrorsDisplay(c.id)))")
                let refresh = hiDPIPreviousMode[c.key]?.refreshRate ?? CGDisplayCopyDisplayMode(c.id)?.refreshRate ?? 60
                let native = DisplayModes.nativeCGMode(for: c.id, refresh: refresh > 0 ? refresh : 60)
                let pinned = native.map { native in
                    DisplayConfigurator.transact(.forSession) { config in
                        CGConfigureDisplayWithDisplayMode(config, c.id, native, nil)
                        return CGConfigureDisplayMirrorOfDisplay(config, c.id, backingID)
                    }
                } ?? false
                if !pinned { DisplayConfigurator.mirror(c.id, of: backingID, permanently: false) }
            }
        } else {
            activateHiDPI(c)
        }
    }

    private func scheduleOrphanRemoval(_ key: String, after delay: TimeInterval) {
        guard orphanedBackings[key] == nil else { return }
        guard delay > 0 else { removeOrphanedBacking(key); return }
        dpDebug("hidpi: \(key) went offline, removing its backing in \(delay)s unless it returns")
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.orphanedBackings[key] = nil
            guard !self.controllers.contains(where: { $0.key == key }) else { return }
            self.removeOrphanedBacking(key)
        }
        orphanedBackings[key] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func removeOrphanedBacking(_ key: String) {
        guard virtualScreens.backingDisplayID(forKey: key) != nil else { return }
        dpDebug("hidpi: removing backing of offline \(key)")
        hiDPIGeneration[key, default: 0] += 1
        hiDPIPending.remove(key)
        hiDPIPreviousMode[key] = nil
        virtualScreens.removeBacking(forKey: key)
    }

    /// Records a mirror restore; false once it has happened too often recently,
    /// which means another app (or macOS) keeps undoing it.
    private func allowMirrorRestore(_ c: DisplayController) -> Bool {
        let now = Date()
        var recent = (mirrorRestores[c.key] ?? []).filter { now.timeIntervalSince($0) < Self.mirrorRestoreWindow }
        guard recent.count < Self.maxMirrorRestores else {
            // Give up cleanly: switch HiDPI scaling off (removing the backing, which
            // would otherwise linger as an invisible screen) instead of fighting.
            dpDebug("hidpi: mirror fight on \(c.key), turning HiDPI off")
            c.settings.hiDPIScaling = false
            if hiDPIConfirmation?.key == c.key { hiDPIConfirmation = nil }
            deactivateHiDPI(c)
            let others = conflictingApps
            let who = others.isEmpty ? "Another app or macOS" : others.joined(separator: " / ")
            lastError = "\(who) kept changing \(c.displayName)'s mirroring, so DisplayPilot turned HiDPI scaling off to stop the flicker. Quit the other app, then turn it back on."
            return false
        }
        recent.append(now)
        mirrorRestores[c.key] = recent
        return true
    }

    public func controller(for id: CGDirectDisplayID) -> DisplayController? {
        controllers.first { $0.id == id || $0.modeSourceID == id }
    }

    public var visibleControllers: [DisplayController] { controllers.filter { !$0.settings.hiddenInMenu } }

    // MARK: Periodic work

    private func tick() {
        GammaController.shared.reassertIfNeeded()
        let gammaConflicts = GammaController.shared.conflicted
        if gammaConflicts != reportedGammaConflicts {
            let fresh = gammaConflicts.subtracting(reportedGammaConflicts)
            reportedGammaConflicts = gammaConflicts
            if let id = fresh.first, let c = controller(for: id) {
                let others = conflictingApps
                let who = others.isEmpty ? "Another app" : others.joined(separator: " / ")
                lastError = "\(who) keeps changing \(c.displayName)'s colors or dimming too, so DisplayPilot stopped re-applying its own to avoid flicker."
            }
        }
        var builtInValue: Double?
        for c in controllers {
            let v = c.pollNativeBrightness()
            if c.info.isBuiltin { builtInValue = v }
        }
        if let b = builtInValue {
            if let last = lastBuiltInBrightness, abs(last - b) > 0.004 {
                syncFromBuiltIn(b)
            }
            lastBuiltInBrightness = b
        }
    }

    /// External displays with "sync" on follow the built-in display (and thus
    /// the ambient light sensor).
    public func syncFromBuiltIn(_ value: Double? = nil) {
        guard let builtIn = controllers.first(where: { $0.info.isBuiltin }) else { return }
        let b = value ?? builtIn.level
        for c in controllers where c !== builtIn && c.settings.syncWithBuiltIn {
            c.setLevel(min(max(b + c.settings.syncOffset, 0), 1))
        }
    }

    // MARK: Keyboard

    public func targets(for target: KeyTarget) -> [DisplayController] {
        switch target {
        case .all: return controllers
        case .externals: return controllers.filter { !$0.info.isBuiltin }
        case .cursor:
            guard let id = DisplayEnumerator.displayUnderCursor(), let c = controller(for: id) else {
                return Array(controllers.prefix(1))
            }
            return [c]
        }
    }

    @discardableResult
    public func adjustBrightness(_ target: KeyTarget, by delta: Double) -> [DisplayController] {
        let list = targets(for: target)
        list.forEach { $0.adjust(by: delta) }
        return list
    }

    // MARK: Connection

    public var canDisconnect: Bool { DisplayConfigurator.canDisconnect }

    public func disconnect(_ c: DisplayController) {
        // A HiDPI-scaled display mirrors its own backing screen; it still counts as active.
        let active = controllers.filter {
            CGDisplayIsActive($0.id) != 0 && (!$0.info.isMirrored || $0.info.mirrorSource == $0.modeSourceID)
        }
        guard active.count > 1 else {
            lastError = "Can't disconnect the only active display."
            return
        }
        let entry = DisconnectedDisplay(id: c.id, name: c.displayName, key: c.key)
        if DisplayConfigurator.setConnected(c.id, false) {
            disconnected.append(entry)
            scheduleRefresh(delay: 0.8)
        } else {
            lastError = "macOS refused to disconnect \(c.displayName)."
        }
    }

    public func reconnect(_ d: DisconnectedDisplay) {
        if DisplayConfigurator.setConnected(d.id, true) {
            disconnected.removeAll { $0.id == d.id }
        }
        scheduleRefresh(delay: 1)
    }

    public func reconnectAll() { disconnected.forEach(reconnect) }

    // MARK: Arrangement

    public func makeMain(_ c: DisplayController) {
        DisplayConfigurator.setMain(c.modeSourceID)
        scheduleRefresh()
    }

    /// Whether `c` mirrors another display (as opposed to its own HiDPI backing screen).
    public func isMirroringAnother(_ c: DisplayController) -> Bool {
        guard let source = c.info.mirrorSource else { return false }
        return source != virtualScreens.backingDisplayID(forKey: c.key)
    }

    public func mirror(_ c: DisplayController, of source: DisplayController?) {
        if c.isHiDPIScalingActive {
            // Mirroring something else replaces HiDPI scaling; tear the backing down first.
            setHiDPIScaling(c, enabled: false)
            guard let source else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                DisplayConfigurator.mirror(c.id, of: source.modeSourceID)
                self?.scheduleRefresh()
            }
            return
        }
        if let source {
            DisplayConfigurator.mirror(c.id, of: source.modeSourceID)
        } else {
            DisplayConfigurator.stopMirroring(c.id)
        }
        scheduleRefresh()
    }

    // MARK: HiDPI scaling

    /// Seconds the user has to confirm HiDPI scaling before it is reverted.
    public static let hiDPIConfirmSeconds: TimeInterval = 15

    /// Turns HiDPI scaling on or off from the UI. Turning it on is only saved once
    /// the user confirms it works (`confirmHiDPI`); until then it is reverted on
    /// timeout, quit or relaunch, so a mode the monitor can't show never sticks.
    public func setHiDPIScaling(_ c: DisplayController, enabled: Bool) {
        if enabled {
            if let pending = hiDPIConfirmation, pending.key != c.key {
                lastError = "Keep or revert HiDPI scaling on \(pending.displayName) first."
                return
            }
            guard !c.isHiDPIScalingActive else { return }
            activateHiDPI(c, askToConfirm: true)
        } else {
            if hiDPIConfirmation?.key == c.key { hiDPIConfirmation = nil }
            c.settings.hiDPIScaling = false
            deactivateHiDPI(c)
        }
    }

    /// Whether HiDPI scaling is on for `c`, including a switch waiting for confirmation.
    public func isHiDPIScalingOn(_ c: DisplayController) -> Bool {
        c.settings.hiDPIScaling || hiDPIConfirmation?.key == c.key
    }

    /// Keeps HiDPI scaling on after the user saw that it works.
    public func confirmHiDPI() {
        guard let pending = hiDPIConfirmation else { return }
        dpDebug("hidpi: confirmed \(pending.key)")
        hiDPIConfirmation = nil
        controllers.first { $0.key == pending.key }?.settings.hiDPIScaling = true
    }

    /// Turns HiDPI scaling back off (the "Revert" button, or the countdown ran out).
    public func revertHiDPI() {
        guard let pending = hiDPIConfirmation else { return }
        dpDebug("hidpi: reverting \(pending.key)")
        hiDPIConfirmation = nil
        guard let c = controllers.first(where: { $0.key == pending.key }) else { return }
        deactivateHiDPI(c)
    }

    private func activateHiDPI(_ c: DisplayController, askToConfirm: Bool = false) {
        guard !hiDPIPending.contains(c.key), VirtualDisplayManager.isSupported else { return }
        let generation = (hiDPIGeneration[c.key] ?? 0) + 1
        hiDPIGeneration[c.key] = generation
        mirrorRestores[c.key] = nil
        let physical = c.id
        let origin = CGDisplayBounds(physical).origin
        let wasMain = CGDisplayIsMain(physical) != 0
        let previous = CGDisplayCopyDisplayMode(physical)
        // Never change the refresh rate: the cable / port may not carry more
        // than what the monitor runs at right now (a black "no signal" screen).
        let refresh = (previous?.refreshRate ?? 0) > 0 ? previous!.refreshRate : 60
        let target = c.settings.hiDPIWidth.flatMap { w in c.settings.hiDPIHeight.map { (w, $0) } }
            ?? previous.map { ($0.width, $0.height) }
        guard let virtualID = virtualScreens.createBacking(forKey: c.key, name: c.info.name, physical: physical, refreshRate: refresh) else {
            c.settings.hiDPIScaling = false
            lastError = "Could not create a HiDPI screen for \(c.displayName)."
            return
        }
        if let previous, hiDPIPreviousMode[c.key] == nil { hiDPIPreviousMode[c.key] = previous }
        hiDPIPending.insert(c.key)
        if askToConfirm {
            hiDPIConfirmation = HiDPIConfirmation(key: c.key, displayName: c.displayName,
                                                  deadline: Date().addingTimeInterval(Self.hiDPIConfirmSeconds))
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.hiDPIConfirmSeconds) { [weak self] in
                guard let self, self.hiDPIConfirmation?.key == c.key, self.hiDPIGeneration[c.key] == generation else { return }
                self.revertHiDPI()
            }
        }
        dpDebug("hidpi: created backing \(virtualID) for \(physical) @\(refresh)Hz")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, self.hiDPIGeneration[c.key] == generation,
                  self.virtualScreens.backingDisplayID(forKey: c.key) == virtualID else { return }
            let nativeMode = DisplayModes.nativeCGMode(for: physical, refresh: refresh)
            func mirror(pinningNative: Bool) -> Bool {
                DisplayConfigurator.transact(.forSession) { config in
                    CGConfigureDisplayOrigin(config, virtualID, Int32(origin.x), Int32(origin.y))
                    // Keep the panel at its native resolution (same refresh rate) so the
                    // 2x image is downsampled once, straight to the panel's real pixels.
                    if pinningNative, let nativeMode { CGConfigureDisplayWithDisplayMode(config, physical, nativeMode, nil) }
                    return CGConfigureDisplayMirrorOfDisplay(config, physical, virtualID)
                }
            }
            let ok = mirror(pinningNative: true) || mirror(pinningNative: false)
            dpDebug("hidpi: mirror \(physical) -> \(virtualID) ok=\(ok)")
            guard ok else {
                self.hiDPIPending.remove(c.key)
                c.settings.hiDPIScaling = false
                if self.hiDPIConfirmation?.key == c.key { self.hiDPIConfirmation = nil }
                self.virtualScreens.removeBacking(forKey: c.key)
                self.hiDPIPreviousMode[c.key] = nil
                self.lastError = "macOS refused to mirror \(c.displayName) for HiDPI scaling."
                return
            }
            // Then pick the "looks like" size. Default: 3/4 of the panel width
            // (1920x1080 on a 1440p panel, 2560x1440 on 4K): sharp text, normal UI size.
            let hiDPIModes = DisplayModes.all(for: virtualID).filter(\.isHiDPI)
            let nativeWidth = Int(DisplayModes.nativePixelSize(for: physical).width)
            let preferredWidth = nativeWidth * 3 / 4
            let mode = target.flatMap { t in hiDPIModes.first { $0.width == t.0 && $0.height == t.1 && t.0 > nativeWidth / 2 } }
                ?? hiDPIModes.min { abs($0.width - preferredWidth) < abs($1.width - preferredWidth) }
            let setOK = mode.map { DisplayModes.set($0, on: virtualID, permanently: false) }
            dpDebug("hidpi: looks-like \(String(describing: mode.map { "\($0.width)x\($0.height)" })) set=\(String(describing: setOK))")
            if wasMain { DisplayConfigurator.setMain(virtualID, permanently: false) }
            // macOS settles the mirror asynchronously; check the panel mode once afterwards.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.hiDPIGeneration[c.key] == generation else { return }
                self.hiDPIPending.remove(c.key)
                if CGDisplayMirrorsDisplay(physical) == virtualID { self.pinNativeMode(physical, refresh: refresh) }
                c.reloadModes()
                self.scheduleRefresh(delay: 0.5)
            }
        }
    }

    private func deactivateHiDPI(_ c: DisplayController) {
        let generation = (hiDPIGeneration[c.key] ?? 0) + 1
        hiDPIGeneration[c.key] = generation
        hiDPIPending.remove(c.key)
        mirrorRestores[c.key] = nil
        orphanedBackings.removeValue(forKey: c.key)?.cancel()
        let previous = hiDPIPreviousMode.removeValue(forKey: c.key)
        guard let virtualID = virtualScreens.backingDisplayID(forKey: c.key) else { return }
        let origin = CGDisplayBounds(virtualID).origin
        let wasMain = CGDisplayIsMain(virtualID) != 0
        let physical = c.id
        // Unmirror and put the panel back on the mode it had before, in one step.
        DisplayConfigurator.transact(.forSession) { config in
            if let previous { CGConfigureDisplayWithDisplayMode(config, physical, previous, nil) }
            return CGConfigureDisplayMirrorOfDisplay(config, physical, kCGNullDirectDisplay)
        }
        virtualScreens.removeBacking(forKey: c.key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard self?.hiDPIGeneration[c.key] == generation else { return }
            DisplayConfigurator.transact(.forSession) { CGConfigureDisplayOrigin($0, physical, Int32(origin.x), Int32(origin.y)) }
            if wasMain { DisplayConfigurator.setMain(physical, permanently: false) }
            c.reloadModes()
            self?.scheduleRefresh()
        }
    }

    // MARK: Profiles

    private func persistProfiles() {
        if let data = try? JSONEncoder().encode(profiles) { defaults.set(data, forKey: Self.profilesKey) }
    }

    @discardableResult
    public func saveProfile(named name: String, symbol: String = "rectangle.3.group") -> DisplayProfile {
        var entries: [String: DisplayProfile.Entry] = [:]
        for c in controllers { entries[c.key] = c.snapshot() }
        let profile = DisplayProfile(name: name, symbol: symbol, entries: entries)
        profiles.append(profile)
        persistProfiles()
        return profile
    }

    public func updateProfile(_ profile: DisplayProfile) {
        guard let i = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        var entries: [String: DisplayProfile.Entry] = profile.entries
        for c in controllers { entries[c.key] = c.snapshot() }
        profiles[i].entries = entries
        persistProfiles()
    }

    public func renameProfile(_ id: UUID, to name: String) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[i].name = name
        persistProfiles()
    }

    public func deleteProfile(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        persistProfiles()
    }

    public func apply(_ profile: DisplayProfile) {
        for c in controllers {
            if let entry = profile.entries[c.key] { c.apply(entry) }
        }
    }

    // MARK: Reset / shutdown

    public func resetAll() {
        for c in controllers {
            c.setColor(ColorAdjustment())
            c.setLevel(min(max(c.level, 0), 1))
        }
    }

    public func shutdown(reconnectDisplays: Bool = true) {
        timer?.invalidate()
        hiDPIConfirmation = nil
        controllers.forEach { $0.teardown() }
        GammaController.shared.restoreAll()
        EDRBoostManager.shared.removeAll()
        DimOverlayManager.shared.removeAll()
        if reconnectDisplays { reconnectAll() }
        for c in controllers where c.isHiDPIScalingActive {
            let previous = hiDPIPreviousMode[c.key]
            DisplayConfigurator.transact(.forSession) { config in
                if let previous { CGConfigureDisplayWithDisplayMode(config, c.id, previous, nil) }
                return CGConfigureDisplayMirrorOfDisplay(config, c.id, kCGNullDirectDisplay)
            }
        }
        virtualScreens.disconnectAll()
    }

    public func clearError() { lastError = nil }

    /// Other display managers that change the same settings (modes, mirroring,
    /// gamma) and fight with DisplayPilot while running.
    public var conflictingApps: [String] {
        let ids: [String: String] = [
            "pro.betterdisplay.BetterDisplay": "BetterDisplay",
            "me.guillaumeb.MonitorControl": "MonitorControl",
            "com.lunar.app": "Lunar", "fyi.lunar.Lunar": "Lunar",
            "com.waydabber.BetterDummy": "BetterDummy",
            "com.alienator88.SwitchResX": "SwitchResX", "fr.madrau.switchresx.app": "SwitchResX",
        ]
        let running = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier.flatMap { ids[$0] } }
        return Array(Set(running)).sorted()
    }
}

public struct HiDPIConfirmation: Equatable {
    public let key: String
    public let displayName: String
    public let deadline: Date
}

let dpDebugEnabled = ProcessInfo.processInfo.environment["DP_DEBUG"] != nil
func dpDebug(_ message: @autoclosure () -> String) {
    guard dpDebugEnabled else { return }
    let stamp = String(format: "%.2f ", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))
    FileHandle.standardError.write(Data((stamp + message() + "\n").utf8))
}
