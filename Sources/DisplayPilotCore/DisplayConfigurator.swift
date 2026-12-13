import CoreGraphics
import Foundation
import CPrivateAPI

/// Display arrangement operations: mirroring, main display, rotation, connect.
public enum DisplayConfigurator {
    @discardableResult
    static func transact(_ option: CGConfigureOption = .permanently, _ body: (CGDisplayConfigRef?) -> CGError) -> Bool {
        var config: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&config)
        guard begin == .success else { dpDebug("transact: begin failed \(begin.rawValue)"); return false }
        let result = body(config)
        guard result == .success else {
            dpDebug("transact: body failed \(result.rawValue)")
            CGCancelDisplayConfiguration(config)
            return false
        }
        let complete = CGCompleteDisplayConfiguration(config, option)
        if complete != .success { dpDebug("transact: complete failed \(complete.rawValue)") }
        return complete == .success
    }

    /// Makes `display` show the content of `source`.
    @discardableResult
    public static func mirror(_ display: CGDirectDisplayID, of source: CGDirectDisplayID, permanently: Bool = true) -> Bool {
        transact(permanently ? .permanently : .forSession) { CGConfigureDisplayMirrorOfDisplay($0, display, source) }
    }

    @discardableResult
    public static func stopMirroring(_ display: CGDirectDisplayID, permanently: Bool = true) -> Bool {
        transact(permanently ? .permanently : .forSession) { CGConfigureDisplayMirrorOfDisplay($0, display, 0) }
    }

    /// Moves the menu bar / dock to `display` by placing it at the origin.
    @discardableResult
    public static func setMain(_ display: CGDirectDisplayID, permanently: Bool = true) -> Bool {
        let target = CGDisplayBounds(display).origin
        guard target != .zero else { return true }
        let ids = DisplayEnumerator.onlineDisplayIDs().filter { CGDisplayMirrorsDisplay($0) == 0 }
        return transact(permanently ? .permanently : .forSession) { config in
            for id in ids {
                let b = CGDisplayBounds(id).origin
                let err = CGConfigureDisplayOrigin(config, id, Int32(b.x - target.x), Int32(b.y - target.y))
                if err != .success { return err }
            }
            return .success
        }
    }

    /// Places `display` relative to `anchor`.
    public enum Edge: String, CaseIterable, Sendable { case left, right, above, below }

    @discardableResult
    public static func arrange(_ display: CGDirectDisplayID, _ edge: Edge, of anchor: CGDirectDisplayID) -> Bool {
        let a = CGDisplayBounds(anchor), d = CGDisplayBounds(display)
        let origin: CGPoint
        switch edge {
        case .left: origin = CGPoint(x: a.minX - d.width, y: a.minY + (a.height - d.height) / 2)
        case .right: origin = CGPoint(x: a.maxX, y: a.minY + (a.height - d.height) / 2)
        case .above: origin = CGPoint(x: a.minX + (a.width - d.width) / 2, y: a.minY - d.height)
        case .below: origin = CGPoint(x: a.minX + (a.width - d.width) / 2, y: a.maxY)
        }
        return transact { CGConfigureDisplayOrigin($0, display, Int32(origin.x), Int32(origin.y)) }
    }

    public static var canDisconnect: Bool { DPDisplayEnableSupported() }

    @discardableResult
    public static func setConnected(_ display: CGDirectDisplayID, _ connected: Bool) -> Bool {
        DPSetDisplayEnabled(display, connected)
    }

    public static func canRotate(_ display: CGDirectDisplayID) -> Bool { DPCanRotate(display) }

    public static func rotation(_ display: CGDirectDisplayID) -> Int? {
        let r = DPGetRotation(display)
        return r < 0 ? nil : Int(r)
    }

    @discardableResult
    public static func setRotation(_ display: CGDirectDisplayID, degrees: Int) -> Bool {
        DPSetRotation(display, Int32(degrees))
    }
}
