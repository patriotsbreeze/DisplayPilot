import AppKit
import SwiftUI
import Combine
import DisplayPilotCore

/// Small on-screen HUD shown on the display being changed.
@MainActor
final class OSD {
    static let shared = OSD()

    private final class Model: ObservableObject {
        @Published var symbol = "sun.max.fill"
        @Published var fraction = 0.5
        @Published var label = ""
        @Published var boosted = false
        @Published var title = ""
    }

    private var panels: [CGDirectDisplayID: (NSPanel, Model)] = [:]
    private var hideWork: [CGDirectDisplayID: DispatchWorkItem] = [:]
    /// Incremented on every show; a fade-out only hides the panel if no newer show happened.
    private var generation: [CGDirectDisplayID: Int] = [:]

    func show(brightnessOf c: DisplayController) {
        let span = c.maxLevel - c.minLevel
        let fraction = span > 0 ? (c.level - c.minLevel) / span : c.level
        let symbol = c.level > 1 ? "sun.max.trianglebadge.exclamationmark" : (c.level < 0 ? "moon.fill" : "sun.max.fill")
        show(symbol: symbol, fraction: fraction, label: c.levelLabel, title: c.displayName, boosted: c.level > 1, on: c.modeSourceID)
    }

    func show(volumeOf c: DisplayController) {
        let v = c.volume ?? 0
        show(symbol: c.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", fraction: c.muted ? 0 : v,
             label: c.muted ? "Muted" : "\(Int((v * 100).rounded()))%", title: c.displayName, boosted: false, on: c.modeSourceID)
    }

    func show(symbol: String, fraction: Double, label: String, title: String, boosted: Bool, on id: CGDirectDisplayID) {
        guard Prefs.showOSD, let screen = NSScreen.screen(for: id) ?? NSScreen.main else { return }
        let (panel, model) = panels[id] ?? makePanel()
        panels[id] = (panel, model)
        model.symbol = symbol
        model.fraction = min(max(fraction, 0), 1)
        model.label = label
        model.title = title
        model.boosted = boosted

        let size = CGSize(width: 300, height: 64)
        let frame = screen.visibleFrame
        panel.setFrame(CGRect(x: frame.midX - size.width / 2, y: frame.minY + 90, width: size.width, height: size.height), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        hideWork[id]?.cancel()
        let current = (generation[id] ?? 0) + 1
        generation[id] = current
        // Stop any fade-out that is already running.
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            panel.animator().alphaValue = 1
        }
        let work = DispatchWorkItem { [weak self, weak panel] in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.35
                panel?.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated {
                    guard self?.generation[id] == current else { return }
                    panel?.orderOut(nil)
                }
            })
        }
        hideWork[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    private func makePanel() -> (NSPanel, Model) {
        let model = Model()
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 300, height: 64),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 18
        effect.layer?.masksToBounds = true

        let host = NSHostingView(rootView: OSDView(model: model))
        host.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            host.topAnchor.constraint(equalTo: effect.topAnchor),
            host.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        panel.contentView = effect
        return (panel, model)
    }

    private struct OSDView: View {
        @ObservedObject var model: Model

        var body: some View {
            HStack(spacing: 12) {
                Image(systemName: model.symbol)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(model.boosted ? Color.orange : Color.primary)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(model.title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                        Spacer()
                        Text(model.label).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.15))
                            Capsule()
                                .fill(model.boosted
                                      ? AnyShapeStyle(LinearGradient(colors: [.white, .orange, .yellow], startPoint: .leading, endPoint: .trailing))
                                      : AnyShapeStyle(Color.primary.opacity(0.85)))
                                .frame(width: max(6, geo.size.width * model.fraction))
                        }
                    }
                    .frame(height: 6)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - HiDPI confirmation

/// "Keep HiDPI scaling?" prompt with a countdown, like macOS shows after a
/// resolution change. It appears on every screen except the one being switched
/// (which may be black if the monitor can't show the new mode); with no other
/// screen it appears on that one too. No answer = revert.
@MainActor
final class HiDPIConfirmPresenter {
    private let hub: DisplayHub
    private var windows: [NSPanel] = []
    private var cancellable: AnyCancellable?

    init(hub: DisplayHub) {
        self.hub = hub
        cancellable = hub.$hiDPIConfirmation
            .receive(on: RunLoop.main)
            .sink { [weak self] request in
                MainActor.assumeIsolated { self?.update(request) }
            }
    }

    private func update(_ request: HiDPIConfirmation?) {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        guard let request else { return }
        let switching = Set(hub.controllers.filter { $0.key == request.key }.flatMap { [$0.id, $0.modeSourceID] })
        var screens = NSScreen.screens.filter { !switching.contains($0.displayID ?? 0) }
        if screens.isEmpty { screens = NSScreen.screens }
        for screen in screens {
            let view = HiDPIConfirmView(request: request,
                                        keep: { [weak self] in self?.hub.confirmHiDPI() },
                                        revert: { [weak self] in self?.hub.revertHiDPI() })
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: 360, height: 150)
            let panel = NSPanel(contentRect: host.frame, styleMask: [.nonactivatingPanel, .hudWindow, .titled, .utilityWindow],
                                backing: .buffered, defer: false)
            panel.title = "DisplayPilot"
            panel.contentView = host
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - host.frame.width / 2, y: f.midY - host.frame.height / 2))
            panel.orderFrontRegardless()
            windows.append(panel)
        }
    }
}

private struct HiDPIConfirmView: View {
    let request: HiDPIConfirmation
    let keep: () -> Void
    let revert: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let remaining = max(0, Int(request.deadline.timeIntervalSince(context.date).rounded(.up)))
            VStack(spacing: 12) {
                Text("Keep HiDPI scaling on \(request.displayName)?").font(.headline)
                Text("If the screen is black or garbled, do nothing: it switches back in \(remaining) s.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack {
                    Button("Revert", action: revert).keyboardShortcut(.cancelAction)
                    Button("Keep", action: keep).keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
            .frame(width: 360, height: 150)
        }
    }
}
