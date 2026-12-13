import SwiftUI
import DisplayPilotCore

struct VirtualScreensView: View {
    @EnvironmentObject var manager: VirtualDisplayManager
    @EnvironmentObject var hub: DisplayHub
    @State private var editing: VirtualScreenConfig?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Virtual Screens").font(.title3.bold())
                    Text("Extra displays that only exist in software: use them for screen sharing at any resolution, headless Macs, PiP windows, or as a HiDPI canvas.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    ForEach(VirtualScreenConfig.presets, id: \.name) { preset in
                        Button("\(preset.name) — up to \(preset.maxWidth)px wide") { manager.add(preset) }
                    }
                    Divider()
                    Button("Custom…") {
                        editing = VirtualScreenConfig(name: "Virtual Screen", aspectWidth: 16, aspectHeight: 9, maxWidth: 2560)
                    }
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .fixedSize()
            }

            if !VirtualDisplayManager.isSupported {
                Label("This macOS version does not expose CGVirtualDisplay.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }

            if manager.configs.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.dashed").font(.system(size: 40)).foregroundStyle(.tertiary)
                    Text("No virtual screens yet. Pick a preset from Add.").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(manager.configs) { config in
                        VirtualScreenRow(config: config, connected: manager.isConnected(config.id),
                                         displayID: manager.activeIDs[config.id],
                                         onToggle: { manager.toggle(config.id) },
                                         onEdit: { editing = config },
                                         onDelete: { manager.remove(config.id) })
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .padding(20)
        .sheet(item: $editing) { config in
            VirtualScreenEditor(config: config, isNew: !manager.configs.contains { $0.id == config.id }) { result in
                if manager.configs.contains(where: { $0.id == result.id }) {
                    manager.update(result)
                } else {
                    manager.add(result)
                }
                editing = nil
            } onCancel: {
                editing = nil
            }
        }
    }
}

struct VirtualScreenRow: View {
    let config: VirtualScreenConfig
    let connected: Bool
    let displayID: CGDirectDisplayID?
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: connected ? "rectangle.inset.filled" : "rectangle.dashed")
                .font(.title2)
                .foregroundStyle(connected ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(config.name).font(.headline)
                Text("\(config.aspectLabel) · up to \(config.maxWidth)×\(config.height(forWidth: config.maxWidth))\(config.hiDPI ? " HiDPI" : "") · \(Int(config.refreshRate)) Hz")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let displayID, connected {
                Button {
                    PiPManager.shared.open(displayID: displayID, title: config.name)
                } label: { Image(systemName: "pip") }
                .help("Show in a Picture-in-Picture window")
            }
            Toggle("", isOn: Binding(get: { connected }, set: { _ in onToggle() }))
                .toggleStyle(.switch)
                .labelsHidden()
            Menu {
                Button("Edit…", action: onEdit)
                Button("Delete", role: .destructive, action: onDelete)
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.vertical, 4)
    }
}

struct VirtualScreenEditor: View {
    @State var config: VirtualScreenConfig
    let isNew: Bool
    let onSave: (VirtualScreenConfig) -> Void
    let onCancel: () -> Void

    private var isValid: Bool {
        (1...100).contains(config.aspectWidth) && (1...100).contains(config.aspectHeight) && !config.name.isEmpty
            && config.maxPixelSize.width <= 16384 && config.maxPixelSize.height <= 16384
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                TextField("Name", text: $config.name)
                HStack {
                    Text("Aspect ratio")
                    Spacer()
                    TextField("", value: $config.aspectWidth, format: .number.grouping(.never)).frame(width: 50)
                    Text(":")
                    TextField("", value: $config.aspectHeight, format: .number.grouping(.never)).frame(width: 50)
                }
                Picker("Largest resolution", selection: $config.maxWidth) {
                    ForEach([1280, 1440, 1600, 1920, 2048, 2560, 3008, 3200, 3440, 3840, 4096, 5120, 6016, 7680], id: \.self) { w in
                        Text("\(w) × \(config.height(forWidth: w))").tag(w)
                    }
                }
                Toggle("HiDPI (Retina) modes", isOn: $config.hiDPI)
                Picker("Refresh rate", selection: $config.refreshRate) {
                    ForEach([30.0, 60.0, 75.0, 90.0, 120.0, 144.0], id: \.self) { Text("\(Int($0)) Hz").tag($0) }
                }
                Stepper("Diagonal: \(Int(config.diagonalInches))\"", value: $config.diagonalInches, in: 7...100)
                Toggle("Connect when DisplayPilot launches", isOn: $config.connectOnLaunch)
                Text("\(config.logicalSizes.count) resolutions will be offered (\(config.logicalSizes.first.map { "\(Int($0.width))×\(Int($0.height))" } ?? "") to \(config.maxWidth)×\(config.height(forWidth: config.maxWidth))).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Save") { onSave(config) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid)
            }
            .padding()
        }
        .frame(width: 440)
    }
}
