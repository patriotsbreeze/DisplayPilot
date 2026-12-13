import Foundation
import IOKit
import CoreGraphics
import CPrivateAPI

/// Common MCCS VCP codes.
public enum VCP: UInt8, CaseIterable {
    case factoryReset = 0x04
    case brightness = 0x10
    case contrast = 0x12
    case colorPreset = 0x14
    case redGain = 0x16
    case greenGain = 0x18
    case blueGain = 0x1A
    case inputSource = 0x60
    case volume = 0x62
    case sharpness = 0x87
    case mute = 0x8D
    case powerMode = 0xD6
}

/// Well-known MCCS input source values. Vendors deviate, so the UI also lets you
/// type a raw value.
public enum InputSource: UInt16, CaseIterable, Identifiable {
    case vga1 = 0x01, vga2 = 0x02
    case dvi1 = 0x03, dvi2 = 0x04
    case displayPort1 = 0x0F, displayPort2 = 0x10
    case hdmi1 = 0x11, hdmi2 = 0x12
    case usbC1 = 0x1B, usbC2 = 0x1C

    public var id: UInt16 { rawValue }

    public var name: String {
        switch self {
        case .vga1: return "VGA 1"
        case .vga2: return "VGA 2"
        case .dvi1: return "DVI 1"
        case .dvi2: return "DVI 2"
        case .displayPort1: return "DisplayPort 1"
        case .displayPort2: return "DisplayPort 2"
        case .hdmi1: return "HDMI 1"
        case .hdmi2: return "HDMI 2"
        case .usbC1: return "USB-C 1"
        case .usbC2: return "USB-C 2"
        }
    }
}

public struct DDCValue: Equatable, Sendable {
    public let current: UInt16
    public let max: UInt16
}

/// A DDC/CI channel to one external monitor. All I/O happens on a private serial
/// queue; writes of the same VCP code are coalesced so dragging a slider never
/// floods the (slow) I2C bus.
public final class DDCChannel: @unchecked Sendable {
    private let service: IOAVService
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pendingWrites: [UInt8: UInt16] = [:]
    /// Display-controller node this channel talks to (e.g. "dispext0"); stable
    /// for a given port, used to keep channel assignment consistent on hot-plug.
    public let node: String?

    init(service: IOAVService, node: String?, label: String) {
        self.service = service
        self.node = node
        self.queue = DispatchQueue(label: "DisplayPilot.DDC.\(label)", qos: .userInitiated)
    }

    // MARK: Synchronous primitives (call from a background thread)

    @discardableResult
    public func writeSync(_ code: UInt8, _ value: UInt16) -> Bool {
        var packet: [UInt8] = [0x84, 0x03, code, UInt8(value >> 8), UInt8(value & 0xFF), 0]
        packet[5] = packet[0..<5].reduce(UInt8(0x6E ^ 0x51)) { $0 ^ $1 }
        var ok = false
        // Many monitors drop the first packet, so every write is sent twice.
        for _ in 0..<2 {
            usleep(10_000)
            if IOAVServiceWriteI2C(service, 0x37, 0x51, &packet, UInt32(packet.count)) == kIOReturnSuccess {
                ok = true
            }
        }
        return ok
    }

    static let debug = ProcessInfo.processInfo.environment["DP_DEBUG"] != nil

    public func readSync(_ code: UInt8, attempts: Int = 4) -> DDCValue? {
        var request: [UInt8] = [0x82, 0x01, code, 0]
        request[3] = 0x6E ^ request[0] ^ request[1] ^ request[2]
        for _ in 0..<attempts {
            usleep(10_000)
            let w = IOAVServiceWriteI2C(service, 0x37, 0x51, &request, UInt32(request.count))
            if DDCChannel.debug { print("DDC write ->", String(w, radix: 16)) }
            guard w == kIOReturnSuccess else {
                usleep(20_000)
                continue
            }
            usleep(50_000)
            var reply = [UInt8](repeating: 0, count: 11)
            let r = IOAVServiceReadI2C(service, 0x37, 0x51, &reply, UInt32(reply.count))
            if DDCChannel.debug { print("DDC read ->", String(r, radix: 16), reply.map { String($0, radix: 16) }) }
            if r == kIOReturnSuccess {
                let checksum = reply[0..<10].reduce(UInt8(0x50)) { $0 ^ $1 }
                if checksum == reply[10], reply[2] == 0x02, reply[4] == code {
                    if reply[3] != 0 { return nil } // unsupported VCP code
                    let max = UInt16(reply[6]) << 8 | UInt16(reply[7])
                    let current = UInt16(reply[8]) << 8 | UInt16(reply[9])
                    return DDCValue(current: current, max: max)
                }
            }
            usleep(20_000)
        }
        return nil
    }

    // MARK: Async API

    /// Coalesced write: if a write for the same code is already queued, only its
    /// value is replaced.
    public func write(_ code: UInt8, _ value: UInt16) {
        lock.lock()
        let alreadyQueued = pendingWrites[code] != nil
        pendingWrites[code] = value
        lock.unlock()
        guard !alreadyQueued else { return }
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let latest = self.pendingWrites.removeValue(forKey: code)
            self.lock.unlock()
            if let latest { self.writeSync(code, latest) }
        }
    }

    public func read(_ code: UInt8, completion: @escaping (DDCValue?) -> Void) {
        queue.async { [weak self] in
            let value = self?.readSync(code)
            DispatchQueue.main.async { completion(value) }
        }
    }

    public func write(_ vcp: VCP, _ value: UInt16) { write(vcp.rawValue, value) }
    public func read(_ vcp: VCP, completion: @escaping (DDCValue?) -> Void) { read(vcp.rawValue, completion: completion) }
}

/// Finds the IOAVService for each external display by walking the IORegistry.
///
/// Matching is done by display-controller node: CoreDisplay reports each
/// display's framebuffer path (".../dispext0@88000000/AppleCLCD2") and the
/// matching DDC service lives at ".../dispext0:dcpav-service-epic:0/DCPAVServiceProxy".
/// EDID data (vendor / product / serial) is only a fallback, and ambiguous
/// fallback matches are left unassigned rather than guessed.
public enum DDCServiceLocator {
    struct Candidate {
        let service: IOAVService
        let node: String?
        let vendor: UInt32?
        let product: UInt32?
        let serial: UInt32?
        let name: String?
    }

    static func path(of entry: io_registry_entry_t) -> String {
        var buffer = [CChar](repeating: 0, count: 1024)
        guard IORegistryEntryGetPath(entry, kIOServicePlane, &buffer) == KERN_SUCCESS else { return "" }
        return String(cString: buffer)
    }

    /// "…/dispext0@88000000/AppleCLCD2" -> "dispext0"
    static func framebufferNode(_ path: String) -> String? {
        let parts = path.split(separator: "/")
        guard let last = parts.last, last == "AppleCLCD2" || last == "IOMobileFramebufferShim", parts.count >= 2 else { return nil }
        return parts[parts.count - 2].split(separator: "@").first.map(String.init)
    }

    /// "…/dispext0:dcpav-service-epic:0/DCPAVServiceProxy" -> "dispext0"
    static func serviceNode(_ path: String) -> String? {
        for part in path.split(separator: "/") where part.contains(":dcpav-service") {
            return part.split(separator: ":").first.map(String.init)
        }
        return nil
    }

    /// Display-controller node for a CoreGraphics display, if known.
    public static func node(for display: CGDirectDisplayID) -> String? {
        guard let location = DPDisplayInfoDictionary(display)?["IODisplayLocation"] as? String else { return nil }
        return framebufferNode(location)
    }

    static func candidates() -> [Candidate] {
        var result: [Candidate] = []
        var iterator = io_iterator_t()
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        guard IORegistryEntryCreateIterator(root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var attributesByNode: [String: [String: Any]] = [:]
        var services: [(service: IOAVService, node: String?)] = []
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            defer { IOObjectRelease(entry) }

            var nameBuffer = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(entry, &nameBuffer)
            let name = String(cString: nameBuffer)

            if name == "AppleCLCD2" || name == "IOMobileFramebufferShim" {
                if let node = framebufferNode(path(of: entry)),
                   let attributes = IORegistryEntryCreateCFProperty(entry, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any] {
                    attributesByNode[node] = attributes
                }
            } else if name == "DCPAVServiceProxy" {
                let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String
                guard location == "External", let service = IOAVServiceCreateWithService(kCFAllocatorDefault, entry) else {
                    continue
                }
                services.append((service, serviceNode(path(of: entry))))
            }
        }
        for (service, node) in services {
            let product = node.flatMap { attributesByNode[$0] }?["ProductAttributes"] as? [String: Any]
            result.append(Candidate(
                service: service,
                node: node,
                vendor: (product?["LegacyManufacturerID"] as? NSNumber)?.uint32Value,
                product: (product?["ProductID"] as? NSNumber)?.uint32Value,
                serial: (product?["SerialNumber"] as? NSNumber)?.uint32Value,
                name: product?["ProductName"] as? String
            ))
        }
        return result
    }

    /// Maps external display IDs to DDC channels.
    public static func channels(for displays: [DisplayInfo]) -> [CGDirectDisplayID: DDCChannel] {
        #if arch(arm64)
        var remaining = candidates()
        var map: [CGDirectDisplayID: DDCChannel] = [:]
        let externals = displays.filter { !$0.isBuiltin && !$0.isVirtual }

        // 1. Exact match by display-controller node.
        var unmatched: [DisplayInfo] = []
        for display in externals {
            if let node = node(for: display.id), let index = remaining.firstIndex(where: { $0.node == node }) {
                map[display.id] = DDCChannel(service: remaining[index].service, node: node, label: "\(display.id)")
                remaining.remove(at: index)
            } else {
                unmatched.append(display)
            }
        }

        // 2. Fallback: EDID attributes, only when the best match is unique.
        func score(_ c: Candidate, _ d: DisplayInfo) -> Int {
            var s = 0
            if let v = c.vendor, v == d.vendorID { s += 4 }
            if let p = c.product, p == d.modelID { s += 4 }
            if let sn = c.serial, sn != 0, sn == d.serial { s += 8 }
            if let n = c.name, n == d.name { s += 2 }
            return s
        }
        var stillUnmatched: [DisplayInfo] = []
        for display in unmatched {
            let scores = remaining.map { score($0, display) }
            guard let best = scores.max(), best >= 8, scores.filter({ $0 == best }).count == 1,
                  let index = scores.firstIndex(of: best) else {
                stillUnmatched.append(display)
                continue
            }
            map[display.id] = DDCChannel(service: remaining[index].service, node: remaining[index].node, label: "\(display.id)")
            remaining.remove(at: index)
        }

        // 3. Exactly one display and one service left: they belong together.
        if stillUnmatched.count == 1, remaining.count == 1, let display = stillUnmatched.first {
            map[display.id] = DDCChannel(service: remaining[0].service, node: remaining[0].node, label: "\(display.id)")
        }
        return map
        #else
        return [:]
        #endif
    }
}
