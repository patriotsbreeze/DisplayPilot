import CoreGraphics
import CPrivateAPI

/// Brightness for Apple displays (built-in, Studio Display, Pro Display XDR)
/// through DisplayServices.
public enum DPNativeBrightness {
    public static func supported(_ id: CGDirectDisplayID) -> Bool { DPNativeBrightnessSupported(id) }

    public static func get(_ id: CGDirectDisplayID) -> Double? {
        var value: Float = 0
        return DPGetNativeBrightness(id, &value) ? Double(value) : nil
    }

    @discardableResult
    public static func set(_ id: CGDirectDisplayID, _ value: Double) -> Bool {
        DPSetNativeBrightness(id, Float(min(max(value, 0), 1)))
    }
}
