import AppKit
import SwiftUI
import ServiceManagement
import DisplayPilotCore

@main
struct DisplayPilotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environmentObject(appDelegate.hub)
                .environmentObject(appDelegate.hub.virtualScreens)
        } label: {
            Image(systemName: "sun.max.circle")
                .accessibilityLabel("DisplayPilot")
        }
        .menuBarExtraStyle(.window)

        Window("DisplayPilot Settings", id: "settings") {
            SettingsWindow()
                .environmentObject(appDelegate.hub)
                .environmentObject(appDelegate.hub.virtualScreens)
                .environmentObject(appDelegate.keyboard)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let hub = DisplayHub()
    lazy var keyboard = KeyboardController(hub: hub)
    private var hiDPIConfirm: HiDPIConfirmPresenter?

    func applicationDidFinishLaunching(_ notification: Notification) {
        hub.start()
        keyboard.start()
        hiDPIConfirm = HiDPIConfirmPresenter(hub: hub)
        installDebugHooks()
        enableLaunchAtLoginOnFirstRun()
        installSignalHandlers()
        if CommandLine.arguments.contains("--show-panel") { showPanel() }
    }

    private var signalSources: [DispatchSourceSignal] = []

    /// DisplayPilot's settings are saved on disk, but software dimming, XDR
    /// boost, HiDPI scaling and virtual screens only exist while the app runs.
    /// So the first time it runs from /Applications it adds itself to the login
    /// items (macOS shows a notification; it can be turned off in Settings).
    private func enableLaunchAtLoginOnFirstRun() {
        let key = "didSetUpLaunchAtLogin"
        guard !UserDefaults.standard.bool(forKey: key),
              Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        UserDefaults.standard.set(true, forKey: key)
        if SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
    }

    /// With DP_DEBUG set, lets scripts drive the same actions as the menu
    /// (`hidpi-on <display id>`, `hidpi-off <id>`, `hidpi-keep`, `hidpi-revert`)
    /// via a distributed notification, for testing display changes end to end.
    private func installDebugHooks() {
        guard ProcessInfo.processInfo.environment["DP_DEBUG"] != nil else { return }
        DistributedNotificationCenter.default().addObserver(forName: .init("io.github.displaypilot.debug"), object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let command = note.object as? String else { return }
                let parts = command.split(separator: " ")
                let controller = parts.count > 1 ? UInt32(parts[1]).flatMap { self.hub.controller(for: $0) } : nil
                switch parts.first {
                case "hidpi-on": if let controller { self.hub.setHiDPIScaling(controller, enabled: true) }
                case "hidpi-off": if let controller { self.hub.setHiDPIScaling(controller, enabled: false) }
                case "hidpi-keep": self.hub.confirmHiDPI()
                case "hidpi-revert": self.hub.revertHiDPI()
                default: break
                }
            }
        }
    }

    /// `kill` / logout send SIGTERM, which skips applicationWillTerminate. Clean up
    /// anyway so displays get reconnected and gamma tables restored.
    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.hub.shutdown(reconnectDisplays: Prefs.reconnectOnQuit) }
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    /// Menu bars on notched MacBooks fill up fast and hide status items behind
    /// the notch. Opening DisplayPilot again (Spotlight, Finder, Dock) shows the
    /// same controls in a regular window so they're always reachable.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return false
    }

    private var panel: NSWindow?

    func showPanel() {
        if panel == nil {
            let host = NSHostingController(rootView: MenuView()
                .environmentObject(hub)
                .environmentObject(hub.virtualScreens))
            let window = NSWindow(contentViewController: host)
            window.title = "DisplayPilot"
            window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.level = .floating
            window.center()
            panel = window
        }
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        hub.shutdown(reconnectDisplays: Prefs.reconnectOnQuit)
    }
}

/// App-wide preferences. Views bind to the same keys with @AppStorage.
enum Prefs {
    private static var d: UserDefaults { .standard }

    static var mediaKeys: Bool { d.bool(forKey: Key.mediaKeys) }
    static var volumeKeys: Bool { d.bool(forKey: Key.volumeKeys) }
    static var hotkeys: Bool { d.object(forKey: Key.hotkeys) as? Bool ?? true }
    static var showOSD: Bool { d.object(forKey: Key.showOSD) as? Bool ?? true }
    static var reconnectOnQuit: Bool { d.object(forKey: Key.reconnectOnQuit) as? Bool ?? true }
    static var keyTarget: KeyTarget { KeyTarget(rawValue: d.string(forKey: Key.keyTarget) ?? "") ?? .cursor }

    enum Key {
        static let mediaKeys = "mediaKeysEnabled"
        static let volumeKeys = "volumeKeysEnabled"
        static let hotkeys = "hotkeysEnabled"
        static let showOSD = "showOSD"
        static let reconnectOnQuit = "reconnectOnQuit"
        static let keyTarget = "keyTarget"
        static let xdrCap = "xdrCap"
        static let settingsTab = "settingsTab"
    }
}

extension View {
    /// Opens a SwiftUI window from a menu bar extra and brings the app forward.
    func openSettings(_ openWindow: OpenWindowAction, tab: String? = nil) {
        if let tab { UserDefaults.standard.set(tab, forKey: Prefs.Key.settingsTab) }
        openWindow(id: "settings")
        NSApp.activate(ignoringOtherApps: true)
    }
}
