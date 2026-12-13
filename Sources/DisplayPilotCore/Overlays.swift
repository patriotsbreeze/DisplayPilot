import AppKit
import Metal
import MetalKit
import QuartzCore

@MainActor
enum OverlayWindow {
    static func make(for screen: NSScreen) -> NSWindow {
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.setFrame(screen.frame, display: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.animationBehavior = .none
        return window
    }
}

// MARK: - Overlay dimming

/// Dims a display with a translucent black overlay. Works on displays where the
/// gamma table is unavailable (AirPlay, DisplayLink, some virtual screens).
@MainActor
public final class DimOverlayManager {
    public static let shared = DimOverlayManager()
    private var windows: [CGDirectDisplayID: NSWindow] = [:]

    /// `factor` is the remaining brightness (1 = no dimming).
    public func set(_ id: CGDirectDisplayID, factor: Double) {
        let alpha = min(max(1 - factor, 0), 0.95)
        guard alpha > 0.001, let screen = NSScreen.screen(for: id) else {
            remove(id)
            return
        }
        let window = windows[id] ?? OverlayWindow.make(for: screen)
        windows[id] = window
        window.setFrame(screen.frame, display: true)
        window.backgroundColor = NSColor.black.withAlphaComponent(alpha)
        window.orderFrontRegardless()
    }

    public func remove(_ id: CGDirectDisplayID) {
        windows[id]?.orderOut(nil)
        windows[id] = nil
    }

    public func removeAll() { windows.keys.forEach(remove) }

    public func refreshFrames() {
        for (id, window) in windows {
            if let screen = NSScreen.screen(for: id) { window.setFrame(screen.frame, display: true) } else { remove(id) }
        }
    }
}

// MARK: - XDR / HDR extra brightness

/// A full-screen Metal layer filled with an EDR value > 1.0 and composited with
/// a multiply blend. On XDR/HDR panels macOS then drives the backlight past the
/// SDR limit and the multiply keeps the image looking identical, just brighter.
final class EDRView: MTKView {
    private let commandQueue: MTLCommandQueue?
    var factor: Double = 1 {
        didSet {
            clearColor = MTLClearColor(red: factor, green: factor, blue: factor, alpha: 1)
            needsDisplay = true
        }
    }

    init(frame: CGRect, device: MTLDevice) {
        commandQueue = device.makeCommandQueue()
        super.init(frame: frame, device: device)
        colorPixelFormat = .rgba16Float
        colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        framebufferOnly = true
        isPaused = true
        enableSetNeedsDisplay = true
        autoResizeDrawable = true
        wantsLayer = true
        if let metalLayer = layer as? CAMetalLayer {
            metalLayer.wantsExtendedDynamicRangeContent = true
            metalLayer.isOpaque = false
            metalLayer.compositingFilter = "multiplyBlendMode"
        }
        clearColor = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func draw(_ dirtyRect: NSRect) {
        guard let pass = currentRenderPassDescriptor,
              let drawable = currentDrawable,
              let buffer = commandQueue?.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}

@MainActor
public final class EDRBoostManager {
    public static let shared = EDRBoostManager()
    private var windows: [CGDirectDisplayID: (NSWindow, EDRView)] = [:]
    private let device = MTLCreateSystemDefaultDevice()

    /// Highest EDR multiplier the panel can reach (1 = no EDR support).
    nonisolated public static func potentialHeadroom(_ id: CGDirectDisplayID) -> Double {
        guard let screen = NSScreen.screen(for: id) else { return 1 }
        return Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)
    }

    nonisolated public static func isSupported(_ id: CGDirectDisplayID) -> Bool {
        potentialHeadroom(id) > 1.05
    }

    /// `factor` 1 = off, 2 = twice the SDR brightness, ...
    public func set(_ id: CGDirectDisplayID, factor: Double) {
        guard factor > 1.001, let screen = NSScreen.screen(for: id), let device else {
            remove(id)
            return
        }
        if let (window, view) = windows[id] {
            window.setFrame(screen.frame, display: false)
            view.factor = factor
            return
        }
        let window = OverlayWindow.make(for: screen)
        let view = EDRView(frame: CGRect(origin: .zero, size: screen.frame.size), device: device)
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        window.orderFrontRegardless()
        view.factor = factor
        windows[id] = (window, view)
    }

    public func factor(for id: CGDirectDisplayID) -> Double { windows[id]?.1.factor ?? 1 }

    public func remove(_ id: CGDirectDisplayID) {
        windows[id]?.0.orderOut(nil)
        windows[id] = nil
    }

    public func removeAll() { windows.keys.forEach(remove) }

    public func refreshFrames() {
        for (id, entry) in windows {
            if let screen = NSScreen.screen(for: id) {
                entry.0.setFrame(screen.frame, display: true)
                entry.1.needsDisplay = true
            } else {
                remove(id)
            }
        }
    }
}
