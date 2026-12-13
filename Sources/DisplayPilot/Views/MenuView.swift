import SwiftUI
import DisplayPilotCore

struct MenuView: View {
    @EnvironmentObject var hub: DisplayHub
    @EnvironmentObject var virtualScreens: VirtualDisplayManager
    @Environment(\.openWindow) private var openWindow
    @State private var contentHeight: CGFloat = 200
    @State private var conflicts: [String] = []

    private var maxListHeight: CGFloat {
        max(300, (NSScreen.main?.visibleFrame.height ?? 900) - 160)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if let error = hub.lastError {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    Text(error).font(.caption)
                    Spacer()
                    Button { hub.clearError() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.yellow.opacity(0.12)))
            }

            if let pending = hub.hiDPIConfirmation {
                HStack {
                    Image(systemName: "timer").foregroundStyle(.blue)
                    Text("Keep HiDPI on \(pending.displayName)?").font(.caption)
                    Spacer()
                    Button("Revert") { hub.revertHiDPI() }.controlSize(.small)
                    Button("Keep") { hub.confirmHiDPI() }.controlSize(.small).buttonStyle(.borderedProminent)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.blue.opacity(0.12)))
            }

            if !conflicts.isEmpty {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("\(conflicts.joined(separator: ", ")) is also running and changes the same display settings. Quit it to avoid flicker, black screens and settings being undone.")
                        .font(.caption)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            }

            ScrollView {
                cards.background(
                    GeometryReader { geo in
                        Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                    }
                )
            }
            .frame(height: min(max(contentHeight, 60), maxListHeight))
            .onPreferenceChange(ContentHeightKey.self) { contentHeight = $0 }

            if !hub.disconnected.isEmpty { disconnectedSection }

            Divider()
            footer
        }
        .padding(12)
        .frame(width: 372)
        .onAppear { conflicts = hub.conflictingApps }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in conflicts = hub.conflictingApps }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in conflicts = hub.conflictingApps }
    }

    private var cards: some View {
        VStack(spacing: 8) {
            ForEach(hub.visibleControllers) { controller in
                DisplayCard(controller: controller)
            }
            if hub.visibleControllers.isEmpty {
                Text("No displays").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sun.max.circle.fill")
                .font(.title2)
                .foregroundStyle(.orange)
            Text("DisplayPilot").font(.headline)
            Spacer()
            Menu {
                if hub.profiles.isEmpty {
                    Text("No profiles yet")
                }
                ForEach(hub.profiles) { profile in
                    Button { hub.apply(profile) } label: { Label(profile.name, systemImage: profile.symbol) }
                }
                Divider()
                Button("Save Current Setup…") { openSettings(openWindow, tab: "profiles") }
            } label: {
                Image(systemName: "rectangle.stack")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Profiles")

            Button { hub.resetAll() } label: { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(.borderless)
                .help("Reset color and brightness boosts on all displays")
        }
    }

    private var disconnectedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Disconnected").font(.caption).foregroundStyle(.secondary)
            ForEach(hub.disconnected) { d in
                HStack {
                    Image(systemName: "display.trianglebadge.exclamationmark").foregroundStyle(.secondary)
                    Text(d.name)
                    Spacer()
                    Button("Reconnect") { hub.reconnect(d) }.controlSize(.small)
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button {
                openSettings(openWindow, tab: "virtual")
            } label: {
                Label("Virtual Screens", systemImage: "rectangle.dashed.badge.record")
            }
            Spacer()
            Button {
                openSettings(openWindow)
            } label: {
                Image(systemName: "gearshape")
            }
            .help("Settings")
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .help("Quit DisplayPilot")
        }
        .buttonStyle(.borderless)
    }
}

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
