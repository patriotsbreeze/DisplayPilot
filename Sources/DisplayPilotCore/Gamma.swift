import CoreGraphics
import Foundation

/// Software color adjustments applied through the display's gamma table.
public struct ColorAdjustment: Codable, Hashable, Sendable {
    public var red: Double = 1
    public var green: Double = 1
    public var blue: Double = 1
    /// Exponent applied to the transfer curve. 1 = unchanged, <1 brighter mids, >1 darker mids.
    public var gamma: Double = 1
    /// Software contrast around mid-grey. 1 = unchanged.
    public var contrast: Double = 1
    public var invert: Bool = false

    public init() {}

    public var isIdentity: Bool {
        abs(red - 1) < 0.001 && abs(green - 1) < 0.001 && abs(blue - 1) < 0.001
            && abs(gamma - 1) < 0.001 && abs(contrast - 1) < 0.001 && !invert
    }

    /// Warm/cool shortcut: -1 (warm) ... +1 (cool).
    public static func temperature(_ t: Double) -> ColorAdjustment {
        var c = ColorAdjustment()
        if t < 0 {
            c.green = 1 + 0.25 * t
            c.blue = 1 + 0.6 * t
        } else {
            c.red = 1 - 0.4 * t
            c.green = 1 - 0.15 * t
        }
        return c
    }
}

/// Composes dimming + color adjustments on top of each display's original
/// (ColorSync-calibrated) gamma table.
public final class GammaController: @unchecked Sendable {
    public static let shared = GammaController()

    private struct Table { var r: [CGGammaValue]; var g: [CGGammaValue]; var b: [CGGammaValue] }
    private var originals: [CGDirectDisplayID: Table] = [:]
    private var applied: [CGDirectDisplayID: Table] = [:]
    /// Recent watchdog rewrites per display, to notice another app writing the same table.
    private var rewrites: [CGDirectDisplayID: [Date]] = [:]
    /// Displays where another app keeps replacing our table. We stop rewriting
    /// it (each rewrite is a visible brightness/color jump) until the next apply().
    public private(set) var conflicted: Set<CGDirectDisplayID> = []
    private static let maxRewrites = 3
    private static let rewriteWindow: TimeInterval = 10
    private let lock = NSLock()

    /// The display's own (ColorSync) table. Captured right before we first
    /// modify a display and kept only while our modification is active, so
    /// profile changes made in System Settings are picked up next time.
    private func original(for id: CGDirectDisplayID) -> Table {
        if let t = originals[id] { return t }
        let capacity = max(CGDisplayGammaTableCapacity(id), 256)
        var r = [CGGammaValue](repeating: 0, count: Int(capacity))
        var g = r, b = r
        var count: UInt32 = 0
        if CGGetDisplayTransferByTable(id, capacity, &r, &g, &b, &count) == .success, count > 1 {
            let table = Table(r: Array(r.prefix(Int(count))), g: Array(g.prefix(Int(count))), b: Array(b.prefix(Int(count))))
            originals[id] = table
            return table
        }
        // Read failed: fall back to a linear table. It is cached for as long as our
        // modification is active so we never re-read (and re-capture) our own
        // dimmed table, and restore() still has something to write back.
        let identity = (0..<256).map { CGGammaValue(Double($0) / 255) }
        let table = Table(r: identity, g: identity, b: identity)
        originals[id] = table
        return table
    }

    /// Applies `dim` (0...1 multiplier) and `color` to the display.
    @discardableResult
    public func apply(_ id: CGDirectDisplayID, dim: Double, color: ColorAdjustment) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if dim >= 0.999 && color.isIdentity {
            // Nothing to apply: only touch the display if we changed it before.
            return restoreLocked(id)
        }
        let base = original(for: id)
        func transform(_ v: CGGammaValue, _ gain: Double) -> CGGammaValue {
            var x = Double(v)
            if color.gamma != 1 { x = pow(max(x, 0), color.gamma) }
            if color.contrast != 1 { x = (x - 0.5) * color.contrast + 0.5 }
            if color.invert { x = 1 - x }
            x *= gain * dim
            return CGGammaValue(min(max(x, 0), 1))
        }
        let table = Table(
            r: base.r.map { transform($0, color.red) },
            g: base.g.map { transform($0, color.green) },
            b: base.b.map { transform($0, color.blue) }
        )
        applied[id] = table
        conflicted.remove(id)
        rewrites[id] = nil
        return set(id, table)
    }

    /// Whether the display currently shows `table` (checked at a few probe points).
    private func isShowing(_ id: CGDirectDisplayID, _ table: Table) -> Bool? {
        let n = UInt32(table.r.count)
        var r = [CGGammaValue](repeating: 0, count: Int(n))
        var g = r, b = r
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, n, &r, &g, &b, &count) == .success, count == n else { return nil }
        let probe = Int(n) - 1
        return abs(r[probe] - table.r[probe]) <= 0.01 && abs(b[probe] - table.b[probe]) <= 0.01
            && abs(g[probe / 2] - table.g[probe / 2]) <= 0.01
    }

    private func set(_ id: CGDirectDisplayID, _ t: Table) -> Bool {
        CGSetDisplayTransferByTable(id, UInt32(t.r.count), t.r, t.g, t.b) == .success
    }

    public func restore(_ id: CGDirectDisplayID) {
        lock.lock(); defer { lock.unlock() }
        restoreLocked(id)
    }

    @discardableResult
    private func restoreLocked(_ id: CGDirectDisplayID) -> Bool {
        guard let ours = applied.removeValue(forKey: id) else { return true }
        conflicted.remove(id)
        rewrites[id] = nil
        var ok = true
        // Only put the original back if our table is still the one showing:
        // otherwise another app (or macOS) owns the table now, and writing an
        // old snapshot over it would be a visible jump.
        if let base = originals[id], isShowing(id, ours) != false { ok = set(id, base) }
        originals[id] = nil
        return ok
    }

    public func restoreAll() {
        lock.lock()
        let ids = Array(applied.keys)
        lock.unlock()
        ids.forEach(restore)
    }

    /// macOS resets gamma tables on wake, Night Shift changes, etc. Re-applies
    /// our table when the live one drifted.
    public func reassertIfNeeded() {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        for (id, table) in applied where !conflicted.contains(id) {
            guard isShowing(id, table) == false else { continue }
            // Drift once in a while (wake, Night Shift) is normal; drift over and
            // over means another app writes this table too, so stop fighting it.
            var recent = (rewrites[id] ?? []).filter { now.timeIntervalSince($0) < Self.rewriteWindow }
            if recent.count >= Self.maxRewrites {
                conflicted.insert(id)
                rewrites[id] = nil
                dpDebug("gamma: \(id) keeps being overwritten, stopped reasserting")
                continue
            }
            recent.append(now)
            rewrites[id] = recent
            _ = set(id, table)
        }
    }

    /// Clears the conflict state so the watchdog defends our tables again (wake).
    public func resetConflicts() {
        lock.lock(); defer { lock.unlock() }
        conflicted.removeAll()
        rewrites.removeAll()
    }

    public func forget(_ id: CGDirectDisplayID) {
        lock.lock(); defer { lock.unlock() }
        originals[id] = nil
        applied[id] = nil
        conflicted.remove(id)
        rewrites[id] = nil
    }
}
