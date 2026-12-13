import CoreGraphics
import Foundation

public struct DisplayMode: Identifiable, Hashable, Sendable {
    public let id: Int32
    /// Logical ("looks like") size in points.
    public let width: Int
    public let height: Int
    /// Backing size in pixels.
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let refreshRate: Double
    public let isHiDPI: Bool
    public let isNative: Bool
    public let isDefault: Bool

    public var sizeLabel: String { "\(width) × \(height)" }

    public var refreshLabel: String {
        refreshRate > 0 ? "\(Int(refreshRate.rounded())) Hz" : "Default"
    }

    public var detailLabel: String {
        var parts: [String] = []
        if isHiDPI { parts.append("HiDPI") }
        if pixelWidth != width { parts.append("\(pixelWidth)×\(pixelHeight)px") }
        if isNative { parts.append("native") }
        return parts.joined(separator: " · ")
    }

    /// Key that ignores refresh rate: used to group refresh variants.
    public var sizeKey: String { "\(width)x\(height)x\(isHiDPI ? 2 : 1)" }
}

public enum DisplayModes {
    private static let nativeFlag: UInt32 = 0x0200_0000
    private static let defaultFlag: UInt32 = 0x0000_0004

    static func cgModes(_ id: CGDirectDisplayID) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        return (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode]) ?? []
    }

    static func make(_ m: CGDisplayMode) -> DisplayMode {
        DisplayMode(
            id: m.ioDisplayModeID,
            width: m.width,
            height: m.height,
            pixelWidth: m.pixelWidth,
            pixelHeight: m.pixelHeight,
            refreshRate: m.refreshRate,
            isHiDPI: m.pixelWidth > m.width,
            isNative: m.ioFlags & nativeFlag != 0,
            isDefault: m.ioFlags & defaultFlag != 0
        )
    }

    /// All desktop-usable modes, largest first, de-duplicated.
    public static func all(for id: CGDirectDisplayID) -> [DisplayMode] {
        var seen = Set<String>()
        var result: [DisplayMode] = []
        for m in cgModes(id) where m.isUsableForDesktopGUI() {
            let mode = make(m)
            let key = "\(mode.width)x\(mode.height)x\(mode.pixelWidth)x\(Int(mode.refreshRate.rounded()))"
            if seen.insert(key).inserted { result.append(mode) }
        }
        return result.sorted {
            if $0.width != $1.width { return $0.width > $1.width }
            if $0.height != $1.height { return $0.height > $1.height }
            if $0.isHiDPI != $1.isHiDPI { return $0.isHiDPI }
            return $0.refreshRate > $1.refreshRate
        }
    }

    public static func current(for id: CGDirectDisplayID) -> DisplayMode? {
        CGDisplayCopyDisplayMode(id).map(make)
    }

    /// Native panel resolution in pixels.
    public static func nativePixelSize(for id: CGDirectDisplayID) -> CGSize {
        let modes = cgModes(id)
        if let native = modes.first(where: { $0.ioFlags & nativeFlag != 0 }) {
            return CGSize(width: native.pixelWidth, height: native.pixelHeight)
        }
        let largest = modes.max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
        return CGSize(width: largest?.pixelWidth ?? Int(CGDisplayPixelsWide(id)),
                      height: largest?.pixelHeight ?? Int(CGDisplayPixelsHigh(id)))
    }

    /// The panel's native 1x mode at its highest refresh rate. A display that
    /// mirrors a HiDPI backing screen must run in this mode, otherwise macOS
    /// squeezes the 2x image into a lower mode and the monitor upscales it (blurry).
    /// - Parameter refresh: preferred refresh rate; the closest one available is
    ///   used (never a faster one than asked for, if a slower match exists).
    public static func nativeCGMode(for id: CGDirectDisplayID, refresh: Double? = nil) -> CGDisplayMode? {
        let native = nativePixelSize(for: id)
        let candidates = cgModes(id)
            .filter { $0.pixelWidth == Int(native.width) && $0.pixelHeight == Int(native.height)
                && $0.width == $0.pixelWidth && $0.isUsableForDesktopGUI() }
        guard let refresh else { return candidates.max { $0.refreshRate < $1.refreshRate } }
        let notFaster = candidates.filter { $0.refreshRate <= refresh + 0.5 }
        return (notFaster.isEmpty ? candidates : notFaster)
            .min { abs($0.refreshRate - refresh) < abs($1.refreshRate - refresh) }
    }

    @discardableResult
    public static func set(_ mode: DisplayMode, on id: CGDirectDisplayID, permanently: Bool = true) -> Bool {
        guard let cg = cgModes(id).first(where: { $0.ioDisplayModeID == mode.id }) else { return false }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return false }
        guard CGConfigureDisplayWithDisplayMode(config, id, cg, nil) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        return CGCompleteDisplayConfiguration(config, permanently ? .permanently : .forSession) == .success
    }

    /// Finds the closest mode to a logical size.
    public static func best(for id: CGDirectDisplayID, width: Int, height: Int, hiDPI: Bool?, refresh: Double? = nil) -> DisplayMode? {
        let candidates = all(for: id).filter { $0.width == width && $0.height == height && (hiDPI == nil || $0.isHiDPI == hiDPI) }
        if let refresh {
            return candidates.min { abs($0.refreshRate - refresh) < abs($1.refreshRate - refresh) }
        }
        return candidates.first
    }
}
