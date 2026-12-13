import AppKit
import CoreMedia
import ScreenCaptureKit
import DisplayPilotCore

/// Streams any display (physical or virtual) into a resizable floating window.
/// Pair it with a virtual screen to get an extra "monitor" inside a window.
@MainActor
final class PiPManager {
    static let shared = PiPManager()
    private var windows: [PiPWindowController] = []

    func open(displayID: CGDirectDisplayID, title: String) {
        if let existing = windows.first(where: { $0.displayID == displayID }) {
            existing.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let controller = PiPWindowController(displayID: displayID, title: title)
        controller.onClose = { [weak self, weak controller] in
            self?.windows.removeAll { $0 === controller }
        }
        windows.append(controller)
        controller.start()
    }

    func closeAll() { windows.forEach { $0.window.close() } }
}

private final class FrameReceiver: NSObject, SCStreamOutput, SCStreamDelegate {
    let layer: CALayer
    var onStop: ((Error) -> Void)?

    init(layer: CALayer) { self.layer = layer }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: statusRaw) == .complete,
              let pixelBuffer = sampleBuffer.imageBuffer,
              let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else { return }
        let layer = self.layer
        DispatchQueue.main.async { layer.contents = surface }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { self.onStop?(error) }
    }
}

@MainActor
final class PiPWindowController: NSObject, NSWindowDelegate {
    let displayID: CGDirectDisplayID
    let window: NSWindow
    var onClose: (() -> Void)?

    private let contentLayer = CALayer()
    private var stream: SCStream?
    private var receiver: FrameReceiver?
    private let queue = DispatchQueue(label: "DisplayPilot.PiP", qos: .userInteractive)

    init(displayID: CGDirectDisplayID, title: String) {
        self.displayID = displayID
        let bounds = CGDisplayBounds(displayID)
        let aspect = bounds.height > 0 ? bounds.width / bounds.height : 16.0 / 9.0
        let width: CGFloat = 640
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: width / aspect),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "\(title) — Picture in Picture"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentAspectRatio = CGSize(width: aspect, height: 1)
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.delegate = self
        window.backgroundColor = .black

        let view = NSView()
        view.wantsLayer = true
        view.layer = CALayer()
        view.layer?.backgroundColor = NSColor.black.cgColor
        contentLayer.contentsGravity = .resizeAspect
        contentLayer.frame = view.bounds
        contentLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.addSublayer(contentLayer)
        window.contentView = view

        let pin = NSButton(image: NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Keep on top")!, target: self, action: #selector(togglePin(_:)))
        pin.bezelStyle = .inline
        pin.isBordered = false
        pin.setButtonType(.toggle)
        pin.state = .on
        pin.toolTip = "Keep on top"
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = pin
        accessory.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(accessory)

        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func togglePin(_ sender: NSButton) {
        window.level = sender.state == .on ? .floating : .normal
    }

    func start() {
        Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                    throw NSError(domain: "DisplayPilot", code: 1, userInfo: [NSLocalizedDescriptionKey: "That display can't be captured (it may be mirrored)."])
                }
                let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
                let config = SCStreamConfiguration()
                let mode = CGDisplayCopyDisplayMode(displayID)
                config.width = mode?.pixelWidth ?? display.width * 2
                config.height = mode?.pixelHeight ?? display.height * 2
                config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.showsCursor = true
                config.queueDepth = 5

                let receiver = FrameReceiver(layer: contentLayer)
                receiver.onStop = { [weak self] error in self?.fail(error) }
                let stream = SCStream(filter: filter, configuration: config, delegate: receiver)
                try stream.addStreamOutput(receiver, type: .screen, sampleHandlerQueue: queue)
                try await stream.startCapture()
                self.receiver = receiver
                self.stream = stream
            } catch {
                fail(error)
            }
        }
    }

    private func fail(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Picture in Picture unavailable"
        alert.informativeText = "\(error.localizedDescription)\n\nDisplayPilot needs Screen Recording permission (System Settings → Privacy & Security → Screen & System Audio Recording)."
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Close")
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        let stream = self.stream
        self.stream = nil
        Task { try? await stream?.stopCapture() }
        onClose?()
    }
}
