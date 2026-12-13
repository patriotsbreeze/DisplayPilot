import AppKit
import CoreGraphics
import CPrivateAPI

/// Vendor ID stamped on every virtual display DisplayPilot creates.
public let displayPilotVirtualVendorID: UInt32 = 0xD1A7

public struct DisplayInfo: Identifiable, Hashable, Sendable {
    public let id: CGDirectDisplayID
    public let name: String
    public let vendorID: UInt32
    public let modelID: UInt32
    public let serial: UInt32
    public let isBuiltin: Bool
    public let isVirtual: Bool
    public let isMain: Bool
    public let isActive: Bool
    /// Display this one mirrors, if any.
    public let mirrorSource: CGDirectDisplayID?
    public let bounds: CGRect
    public let uuid: String

    /// Stable identifier used to persist per-display settings across reconnects.
    public var persistentKey: String {
        if isBuiltin { return "builtin-\(vendorID)-\(modelID)" }
        if serial != 0 { return "\(vendorID)-\(modelID)-\(serial)" }
        return "\(vendorID)-\(modelID)-\(uuid)"
    }

    public var isMirrored: Bool { mirrorSource != nil }
}

public extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static func screen(for id: CGDirectDisplayID) -> NSScreen? {
        screens.first { $0.displayID == id }
    }
}

public enum DisplayEnumerator {
    public static func onlineDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        guard CGGetOnlineDisplayList(32, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    public static func name(for id: CGDirectDisplayID) -> String {
        if let screen = NSScreen.screen(for: id) { return screen.localizedName }
        if let info = DPDisplayInfoDictionary(id),
           let names = info["DisplayProductName"] as? [String: String],
           let name = names["en_US"] ?? names.values.first {
            return name
        }
        if CGDisplayIsBuiltin(id) != 0 { return "Built-in Display" }
        return "Display \(id)"
    }

    public static func info(for id: CGDirectDisplayID) -> DisplayInfo {
        let vendor = CGDisplayVendorNumber(id)
        let uuid: String
        if let cfUUID = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
           let str = CFUUIDCreateString(nil, cfUUID) as String? {
            uuid = str
        } else {
            uuid = "\(id)"
        }
        let mirror = CGDisplayMirrorsDisplay(id)
        return DisplayInfo(
            id: id,
            name: name(for: id),
            vendorID: vendor,
            modelID: CGDisplayModelNumber(id),
            serial: CGDisplaySerialNumber(id),
            isBuiltin: CGDisplayIsBuiltin(id) != 0,
            isVirtual: vendor == displayPilotVirtualVendorID,
            isMain: CGDisplayIsMain(id) != 0,
            isActive: CGDisplayIsActive(id) != 0,
            mirrorSource: mirror == 0 ? nil : mirror,
            bounds: CGDisplayBounds(id),
            uuid: uuid
        )
    }

    public static func allDisplays() -> [DisplayInfo] {
        onlineDisplayIDs().map(info(for:))
    }

    /// Display currently containing the mouse pointer.
    public static func displayUnderCursor() -> CGDirectDisplayID? {
        guard let location = CGEvent(source: nil)?.location else { return nil }
        var count: UInt32 = 0
        var id: CGDirectDisplayID = 0
        guard CGGetDisplaysWithPoint(location, 1, &id, &count) == .success, count > 0 else { return nil }
        return id
    }
}
