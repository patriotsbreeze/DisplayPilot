import SwiftUI
import DisplayPilotCore

struct DisplayCard: View {
    @ObservedObject var controller: DisplayController
    @EnvironmentObject var hub: DisplayHub
    @State private var expanded = UserDefaults.standard.bool(forKey: "debugExpandCards")

    var body: some View {
        let c = controller
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.displayName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(c.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                badges
                Button {
                    withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
                } label: {
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(expanded ? "Fewer options" : "More options")
            }

            BrightnessRow(controller: c)

            if let contrast = c.contrast {
                SliderRow(symbol: "circle.lefthalf.filled", value: contrast, label: "\(Int((contrast * 100).rounded()))%",
                          help: "Contrast (DDC)") { c.setContrast($0) }
            }
            if let volume = c.volume {
                SliderRow(symbol: c.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                          value: c.muted ? 0 : volume,
                          label: c.muted ? "Muted" : "\(Int((volume * 100).rounded()))%",
                          help: "Monitor speakers (DDC). Click the icon to mute.",
                          symbolAction: { c.setMuted(!c.muted) }) { c.setVolume($0) }
            }

            if expanded {
                DisplayDetails(controller: c)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06))
        )
    }

    private var icon: String {
        if controller.info.isBuiltin { return "laptopcomputer" }
        if controller.info.isVirtual { return "rectangle.dashed" }
        return "display"
    }

    @ViewBuilder private var badges: some View {
        HStack(spacing: 4) {
            if controller.isMain { Badge(text: "Main") }
            if controller.isHiDPIScalingActive { Badge(text: "HiDPI", color: .blue) }
            if hub.isMirroringAnother(controller) { Badge(text: "Mirror", color: .purple) }
            if controller.level > 1 { Badge(text: "XDR", color: .orange) }
        }
    }
}

struct Badge: View {
    let text: String
    var color: Color = .secondary

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(Capsule().fill(color.opacity(0.15)))
    }
}

// MARK: - Expanded options

struct DisplayDetails: View {
    @ObservedObject var controller: DisplayController
    @EnvironmentObject var hub: DisplayHub
    @State private var showColor = false

    var body: some View {
        let c = controller
        VStack(alignment: .leading, spacing: 8) {
            Divider()

            OptionRow(symbol: "aspectratio", title: "Resolution") {
                ResolutionMenu(controller: c)
            }
            if let current = c.currentMode, refreshVariants.count > 1 {
                OptionRow(symbol: "timer", title: "Refresh rate") {
                    Picker("", selection: Binding(get: { current.id }, set: { id in
                        if let m = refreshVariants.first(where: { $0.id == id }) { c.setMode(m) }
                    })) {
                        ForEach(refreshVariants) { m in Text(m.refreshLabel).tag(m.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }

            if !c.info.isBuiltin && !c.info.isVirtual && VirtualDisplayManager.isSupported {
                ToggleRow(symbol: "sparkles.rectangle.stack", title: "HiDPI scaling",
                          help: "Renders at 2× and scales down, giving crisp text at any resolution (like Retina).",
                          isOn: Binding(get: { hub.isHiDPIScalingOn(c) }, set: { hub.setHiDPIScaling(c, enabled: $0) }))
            }
            if c.xdrSupported {
                ToggleRow(symbol: "sun.max.trianglebadge.exclamationmark", title: "Extra brightness (XDR)",
                          help: "Lets the slider go past 100% using the panel's HDR headroom.",
                          isOn: Binding(get: { c.settings.extendedBrightness }, set: { on in
                              c.settings.extendedBrightness = on
                              if !on && c.level > 1 { c.setLevel(1) }
                          }))
            }
            if c.hasHardwareBrightness {
                ToggleRow(symbol: "moon", title: "Dim below minimum",
                          help: "Keeps dimming in software after the backlight reaches 0.",
                          isOn: Binding(get: { c.settings.dimBelowMinimum }, set: { on in
                              c.settings.dimBelowMinimum = on
                              if !on && c.level < 0 { c.setLevel(0) }
                          }))
            }
            if !c.info.isBuiltin && hub.controllers.contains(where: { $0.info.isBuiltin }) {
                ToggleRow(symbol: "link", title: "Follow built-in brightness",
                          help: "Mirrors the built-in display's brightness (including auto-brightness).",
                          isOn: Binding(get: { c.settings.syncWithBuiltIn }, set: { on in
                              c.settings.syncWithBuiltIn = on
                              if on { hub.syncFromBuiltIn() }
                          }))
            }

            if c.canRotate {
                OptionRow(symbol: "rotate.right", title: "Rotation") {
                    Picker("", selection: Binding(get: { c.rotation ?? 0 }, set: { c.setRotation($0) })) {
                        ForEach([0, 90, 180, 270], id: \.self) { Text("\($0)°").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 170)
                }
            }

            if c.hasDDC {
                OptionRow(symbol: "cable.connector", title: "Input") {
                    Menu(inputName) {
                        ForEach(InputSource.allCases) { source in
                            Button {
                                c.setInput(source.rawValue)
                            } label: {
                                if c.inputSource == source.rawValue { Label(source.name, systemImage: "checkmark") } else { Text(source.name) }
                            }
                        }
                        Divider()
                        Button("Turn Monitor Off (DDC)") { c.powerOff() }
                    }
                    .fixedSize()
                }
            }

            DisclosureGroup(isExpanded: $showColor) {
                ColorControls(controller: c).padding(.top, 4)
            } label: {
                Label("Color & gamma", systemImage: "paintpalette").font(.callout)
            }

            actions
        }
        .controlSize(.small)
    }

    private var refreshVariants: [DisplayMode] {
        guard let current = controller.currentMode else { return [] }
        return controller.modes.filter { $0.sizeKey == current.sizeKey && $0.pixelWidth == current.pixelWidth }
    }

    private var inputName: String {
        guard let code = controller.inputSource else { return "Choose" }
        return InputSource(rawValue: code)?.name ?? String(format: "0x%02X", code)
    }

    private var actions: some View {
        let c = controller
        let others = hub.controllers.filter { $0.id != c.id }
        return HStack(spacing: 6) {
            ActionButton(symbol: "menubar.rectangle", title: "Main") { hub.makeMain(c) }
                .disabled(c.isMain)
            Menu {
                if hub.isMirroringAnother(c) {
                    Button("Stop Mirroring") { hub.mirror(c, of: nil) }
                    Divider()
                }
                ForEach(others) { other in
                    Button("Show \(other.displayName)") { hub.mirror(c, of: other) }
                }
            } label: {
                ActionLabel(symbol: "rectangle.on.rectangle", title: "Mirror")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .disabled(others.isEmpty)
            ActionButton(symbol: "pip", title: "PiP") {
                PiPManager.shared.open(displayID: c.modeSourceID, title: c.displayName)
            }
            if hub.canDisconnect {
                ActionButton(symbol: "powerplug", title: "Disconnect") { hub.disconnect(c) }
                    .disabled(hub.controllers.count < 2)
            }
        }
    }
}

struct OptionRow<Content: View>: View {
    let symbol: String
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack {
            Label(title, systemImage: symbol).font(.callout)
            Spacer()
            content
        }
    }
}

struct ToggleRow: View {
    let symbol: String
    let title: String
    var help: String = ""
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Label(title, systemImage: symbol).font(.callout)
        }
        .toggleStyle(.switch)
        .help(help)
    }
}

struct ActionLabel: View {
    let symbol: String
    let title: String

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: symbol).font(.system(size: 13))
            Text(title).font(.system(size: 9))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
        .contentShape(Rectangle())
    }
}

struct ActionButton: View {
    let symbol: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { ActionLabel(symbol: symbol, title: title) }
            .buttonStyle(.plain)
    }
}

// MARK: - Resolution menu

struct ResolutionMenu: View {
    @ObservedObject var controller: DisplayController

    var body: some View {
        let groups = controller.modeGroups
        let hiDPI = groups.filter { $0.modes.first?.isHiDPI == true }
        let standard = groups.filter { $0.modes.first?.isHiDPI == false }
        Menu(controller.currentMode?.sizeLabel ?? "—") {
            if !hiDPI.isEmpty {
                Section("HiDPI (sharp)") { ForEach(hiDPI, id: \.key) { item(for: $0.modes) } }
            }
            if !standard.isEmpty {
                Section("Standard") { ForEach(standard, id: \.key) { item(for: $0.modes) } }
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private func item(for modes: [DisplayMode]) -> some View {
        let current = controller.currentMode
        let preferred = modes.first { abs($0.refreshRate - (current?.refreshRate ?? 0)) < 0.5 } ?? modes[0]
        let selected = modes.contains { $0.id == current?.id }
        Button {
            controller.setMode(preferred)
        } label: {
            let text = preferred.isNative ? "\(preferred.sizeLabel)  (native)" : preferred.sizeLabel
            if selected { Label(text, systemImage: "checkmark") } else { Text(text) }
        }
    }
}

// MARK: - Color

struct ColorControls: View {
    @ObservedObject var controller: DisplayController

    var body: some View {
        let color = controller.settings.color
        VStack(spacing: 6) {
            channel("R", .red, color.red) { var c = color; c.red = $0; controller.setColor(c) }
            channel("G", .green, color.green) { var c = color; c.green = $0; controller.setColor(c) }
            channel("B", .blue, color.blue) { var c = color; c.blue = $0; controller.setColor(c) }
            HStack(spacing: 8) {
                Text("γ").frame(width: 14)
                PillSlider(value: color.gamma, range: 0.5...2.0, height: 16) { v in
                    var c = color; c.gamma = abs(v - 1) < 0.03 ? 1 : v; controller.setColor(c)
                }
                Text(String(format: "%.2f", color.gamma)).font(.caption.monospacedDigit()).frame(width: 36)
            }
            HStack(spacing: 8) {
                Image(systemName: "circle.righthalf.filled").frame(width: 14)
                PillSlider(value: color.contrast, range: 0.5...1.5, height: 16) { v in
                    var c = color; c.contrast = abs(v - 1) < 0.03 ? 1 : v; controller.setColor(c)
                }
                Text(String(format: "%.2f", color.contrast)).font(.caption.monospacedDigit()).frame(width: 36)
            }
            HStack {
                Button("Warm") { controller.setColor(.temperature(-0.6)) }
                Button("Cool") { controller.setColor(.temperature(0.5)) }
                Toggle("Invert", isOn: Binding(get: { color.invert }, set: { var c = color; c.invert = $0; controller.setColor(c) }))
                Spacer()
                Button("Reset") { controller.setColor(ColorAdjustment()) }
            }
            .buttonStyle(.bordered)
        }
    }

    private func channel(_ name: String, _ tint: Color, _ value: Double, _ set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.caption.bold()).foregroundStyle(tint).frame(width: 14)
            PillSlider(value: value, range: 0.2...1, tint: tint, height: 16, onChange: set)
            Text("\(Int((value * 100).rounded()))%").font(.caption.monospacedDigit()).frame(width: 36)
        }
    }
}
