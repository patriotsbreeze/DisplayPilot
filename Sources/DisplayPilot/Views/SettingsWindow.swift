import ServiceManagement
import SwiftUI
import DisplayPilotCore

struct SettingsWindow: View {
    @AppStorage(Prefs.Key.settingsTab) private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }.tag("general")
            DisplaysSettings().tabItem { Label("Displays", systemImage: "display.2") }.tag("displays")
            VirtualScreensView().tabItem { Label("Virtual Screens", systemImage: "rectangle.dashed") }.tag("virtual")
            ProfilesView().tabItem { Label("Profiles", systemImage: "rectangle.stack") }.tag("profiles")
            KeyboardSettings().tabItem { Label("Keyboard", systemImage: "keyboard") }.tag("keyboard")
            AboutView().tabItem { Label("About", systemImage: "info.circle") }.tag("about")
        }
        .frame(width: 640, height: 520)
    }
}

// MARK: - General

struct GeneralSettings: View {
    @AppStorage(Prefs.Key.showOSD) private var showOSD = true
    @AppStorage(Prefs.Key.reconnectOnQuit) private var reconnectOnQuit = true
    @AppStorage(Prefs.Key.xdrCap) private var xdrCap = 2.0
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var revertingLogin = false

    var body: some View {
        Form {
            Section {
                Toggle("Launch DisplayPilot at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        if revertingLogin { revertingLogin = false; return }
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = error.localizedDescription
                            let actual = SMAppService.mainApp.status == .enabled
                            if actual != launchAtLogin {
                                revertingLogin = true
                                launchAtLogin = actual
                            }
                        }
                    }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
                Toggle("Show on-screen display when brightness or volume changes", isOn: $showOSD)
                Toggle("Reconnect disconnected displays when quitting", isOn: $reconnectOnQuit)
            }
            Section("XDR / HDR extra brightness") {
                VStack(alignment: .leading) {
                    Slider(value: $xdrCap, in: 1.25...4, step: 0.25) {
                        Text("Maximum boost")
                    } minimumValueLabel: { Text("1.25×") } maximumValueLabel: { Text("4×") }
                    Text("Up to \(xdrCap, specifier: "%.2f")× SDR brightness (≈\(Int(500 * xdrCap)) nits on a MacBook Pro XDR panel). The panel's own limits always apply; sustained full-screen brightness is limited to about 1000 nits.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("How brightness works") {
                Text("One slider covers the whole range: the purple zone dims in software below the hardware minimum, the middle drives the real backlight (DisplayServices for Apple displays, DDC/CI for external monitors), and the orange zone boosts XDR/HDR panels past 100%. Displays without hardware control are dimmed in software.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Displays

struct DisplaysSettings: View {
    @EnvironmentObject var hub: DisplayHub
    @State private var selection: CGDirectDisplayID?

    var body: some View {
        HSplitView {
            List(hub.controllers, selection: $selection) { c in
                Label(c.displayName, systemImage: c.info.isBuiltin ? "laptopcomputer" : (c.info.isVirtual ? "rectangle.dashed" : "display"))
                    .tag(c.id)
            }
            .frame(minWidth: 180, maxWidth: 220)

            Group {
                if let id = selection ?? hub.controllers.first?.id, let c = hub.controller(for: id) {
                    DisplaySettingsDetail(controller: c)
                } else {
                    Text("No display selected").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 380)
        }
    }
}

struct DisplaySettingsDetail: View {
    @ObservedObject var controller: DisplayController
    @EnvironmentObject var hub: DisplayHub
    @State private var rawCode = "0x10"
    @State private var rawValue = ""
    @State private var rawResult = ""

    var body: some View {
        let c = controller
        Form {
            Section("Identity") {
                TextField("Name", text: Binding(get: { c.settings.customName ?? "" }, set: { c.settings.customName = $0.isEmpty ? nil : $0 }), prompt: Text(c.info.name))
                Toggle("Hide in menu", isOn: Binding(get: { c.settings.hiddenInMenu }, set: { c.settings.hiddenInMenu = $0 }))
                LabeledContent("Display ID", value: "\(c.info.id)")
                LabeledContent("Vendor / Model", value: String(format: "0x%04X / 0x%04X", c.info.vendorID, c.info.modelID))
                LabeledContent("Serial", value: "\(c.info.serial)")
                LabeledContent("Native resolution", value: nativeLabel)
                LabeledContent("Brightness control", value: brightnessSource)
                LabeledContent("EDR headroom", value: String(format: "%.1f×", EDRBoostManager.potentialHeadroom(c.modeSourceID)))
            }
            Section("Brightness") {
                Picker("Software dimming", selection: Binding(get: { c.settings.dimMethod }, set: { c.setDimMethod($0) })) {
                    ForEach(DimMethod.allCases) { Text($0.label).tag($0) }
                }
                Text("Gamma dims without an extra window; overlay works everywhere (AirPlay, DisplayLink, virtual screens).")
                    .font(.caption).foregroundStyle(.secondary)
                if !c.info.isBuiltin {
                    Toggle("Follow built-in display", isOn: Binding(get: { c.settings.syncWithBuiltIn }, set: { c.settings.syncWithBuiltIn = $0 }))
                    if c.settings.syncWithBuiltIn {
                        Slider(value: Binding(get: { c.settings.syncOffset }, set: { c.settings.syncOffset = $0; hub.syncFromBuiltIn() }), in: -0.5...0.5) {
                            Text("Offset")
                        }
                    }
                }
            }
            Section("Resolution") {
                Toggle("Restore this resolution when reconnected", isOn: Binding(get: { c.settings.protectResolution }, set: { c.settings.protectResolution = $0 }))
            }
            if c.hasDDC {
                Section("DDC/CI (advanced)") {
                    HStack {
                        TextField("VCP", text: $rawCode).frame(width: 70)
                        TextField("Value", text: $rawValue).frame(width: 80)
                        Button("Read") {
                            guard let code = parse(rawCode).flatMap(UInt8.init(exactly:)) else { rawResult = "VCP code must be 0x00–0xFF"; return }
                            c.readRawDDC(code: code) { v in rawResult = v.map { "current \($0.current), max \($0.max)" } ?? "no answer" }
                        }
                        Button("Write") {
                            guard let code = parse(rawCode).flatMap(UInt8.init(exactly:)) else { rawResult = "VCP code must be 0x00–0xFF"; return }
                            guard let value = parse(rawValue).flatMap(UInt16.init(exactly:)) else { rawResult = "Value must be 0–65535"; return }
                            c.sendRawDDC(code: code, value: value)
                            rawResult = "sent"
                        }
                    }
                    if !rawResult.isEmpty { Text(rawResult).font(.caption.monospaced()) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func parse(_ s: String) -> Int? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        if t.hasPrefix("0x") { return Int(t.dropFirst(2), radix: 16) }
        return Int(t)
    }

    private var nativeLabel: String {
        let s = DisplayModes.nativePixelSize(for: controller.id)
        return "\(Int(s.width)) × \(Int(s.height)) px"
    }

    private var brightnessSource: String {
        if controller.nativeBrightness { return "Native (DisplayServices)" }
        if controller.ddcBrightnessSupported { return "DDC/CI" }
        if controller.probing { return "Detecting…" }
        return "Software only"
    }
}

// MARK: - Keyboard

struct KeyboardSettings: View {
    @EnvironmentObject var keyboard: KeyboardController
    @AppStorage(Prefs.Key.mediaKeys) private var mediaKeys = false
    @AppStorage(Prefs.Key.volumeKeys) private var volumeKeys = false
    @AppStorage(Prefs.Key.hotkeys) private var hotkeys = true
    @AppStorage(Prefs.Key.keyTarget) private var keyTarget = KeyTarget.cursor.rawValue

    var body: some View {
        Form {
            Section("Brightness & volume keys") {
                Toggle("Brightness keys control all displays", isOn: $mediaKeys)
                Picker("Brightness keys adjust", selection: $keyTarget) {
                    ForEach(KeyTarget.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .disabled(!mediaKeys)
                Toggle("Volume keys control monitor speakers (HDMI/DisplayPort audio)", isOn: $volumeKeys)
                Text("Hold ⇧⌥ while pressing a key for fine steps.").font(.caption).foregroundStyle(.secondary)
                if (mediaKeys || volumeKeys) && !keyboard.tapActive {
                    HStack {
                        Image(systemName: "lock.shield").foregroundStyle(.orange)
                        Text("DisplayPilot needs Accessibility permission to read media keys.")
                        Spacer()
                        Button("Grant…") { keyboard.requestAccessibility() }
                    }
                }
            }
            Section("Global shortcuts") {
                Toggle("Enable shortcuts", isOn: $hotkeys)
                ForEach(KeyboardController.hotkeyList) { hk in
                    LabeledContent(hk.action) { Text(hk.keys).font(.body.monospaced()) }
                }
                .opacity(hotkeys ? 1 : 0.4)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - About

struct AboutView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "sun.max.circle.fill").font(.system(size: 64)).foregroundStyle(.orange)
            Text("DisplayPilot").font(.title.bold())
            Text("Free, open-source display control for macOS.").foregroundStyle(.secondary)
            Text("Brightness & XDR boost · DDC/CI · HiDPI scaling · Virtual screens · PiP · Profiles")
                .font(.caption).foregroundStyle(.secondary)
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
