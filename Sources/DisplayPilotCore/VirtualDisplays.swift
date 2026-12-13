import AppKit
import Combine
import CoreGraphics
import CPrivateAPI

public struct VirtualScreenConfig: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    public var aspectWidth: Int
    public var aspectHeight: Int
    /// Largest logical ("looks like") width offered.
    public var maxWidth: Int
    public var hiDPI: Bool
    public var refreshRate: Double
    public var diagonalInches: Double
    public var serial: UInt32
    /// Re-create this screen when DisplayPilot launches.
    public var connectOnLaunch: Bool

    public init(name: String, aspectWidth: Int, aspectHeight: Int, maxWidth: Int, hiDPI: Bool = true,
                refreshRate: Double = 60, diagonalInches: Double = 27, serial: UInt32 = UInt32.random(in: 1000...999_999),
                connectOnLaunch: Bool = true) {
        self.name = name
        self.aspectWidth = aspectWidth
        self.aspectHeight = aspectHeight
        self.maxWidth = maxWidth
        self.hiDPI = hiDPI
        self.refreshRate = refreshRate
        self.diagonalInches = diagonalInches
        self.serial = serial
        self.connectOnLaunch = connectOnLaunch
    }

    public var aspectLabel: String { "\(aspectWidth):\(aspectHeight)" }

    static let commonWidths = [640, 720, 800, 960, 1024, 1152, 1280, 1360, 1440, 1600, 1680, 1728, 1792, 1920, 2048,
                               2240, 2304, 2560, 2880, 3008, 3200, 3360, 3440, 3840, 4096, 4480, 5120, 5760, 6016, 6144, 6400, 7680]

    public func height(forWidth w: Int) -> Int {
        guard aspectWidth > 0, aspectHeight > 0 else { return 0 }
        let h = Double(w) * Double(aspectHeight) / Double(aspectWidth)
        return Int((h / 2).rounded()) * 2
    }

    /// Logical sizes offered to the user.
    public var logicalSizes: [CGSize] {
        guard aspectWidth > 0, aspectHeight > 0, maxWidth > 0 else { return [] }
        var widths = Set(Self.commonWidths.filter { $0 <= maxWidth })
        widths.insert(maxWidth)
        return widths.sorted().map { CGSize(width: $0, height: height(forWidth: $0)) }
    }

    /// Pixel-size modes handed to CGVirtualDisplay. With hiDPI on, macOS exposes
    /// every pixel mode both at 1x and as a 2x "looks like" half-size mode, so we
    /// also add the doubled sizes.
    public var pixelModes: [CGSize] {
        var sizes = logicalSizes
        if hiDPI { sizes += logicalSizes.map { CGSize(width: $0.width * 2, height: $0.height * 2) } }
        var seen = Set<String>()
        return sizes.filter { seen.insert("\(Int($0.width))x\(Int($0.height))").inserted }
            .sorted { $0.width > $1.width }
    }

    public var maxPixelSize: CGSize {
        let scale = hiDPI ? 2 : 1
        return CGSize(width: maxWidth * scale, height: height(forWidth: maxWidth) * scale)
    }

    public var sizeInMillimeters: CGSize {
        let a = Double(aspectWidth), b = Double(aspectHeight)
        let diagonal = diagonalInches * 25.4
        let k = diagonal / (a * a + b * b).squareRoot()
        return CGSize(width: a * k, height: b * k)
    }

    public static let presets: [VirtualScreenConfig] = [
        VirtualScreenConfig(name: "16:9 Screen", aspectWidth: 16, aspectHeight: 9, maxWidth: 3840),
        VirtualScreenConfig(name: "16:10 Screen", aspectWidth: 16, aspectHeight: 10, maxWidth: 3840),
        VirtualScreenConfig(name: "21:9 Ultrawide", aspectWidth: 21, aspectHeight: 9, maxWidth: 5120),
        VirtualScreenConfig(name: "32:9 Super Ultrawide", aspectWidth: 32, aspectHeight: 9, maxWidth: 5120),
        VirtualScreenConfig(name: "4:3 Screen", aspectWidth: 4, aspectHeight: 3, maxWidth: 2560),
        VirtualScreenConfig(name: "3:2 Screen", aspectWidth: 3, aspectHeight: 2, maxWidth: 3000),
        VirtualScreenConfig(name: "9:16 Portrait", aspectWidth: 9, aspectHeight: 16, maxWidth: 2160),
        VirtualScreenConfig(name: "1:1 Square", aspectWidth: 1, aspectHeight: 1, maxWidth: 2560),
    ]
}

/// Owns every CGVirtualDisplay DisplayPilot creates. Virtual displays only live
/// as long as the object holding them, so this manager is the single owner.
@MainActor
public final class VirtualDisplayManager: ObservableObject {
    @Published public private(set) var configs: [VirtualScreenConfig] = []
    @Published public private(set) var activeIDs: [UUID: CGDirectDisplayID] = [:]

    private var handles: [UUID: DPVirtualDisplay] = [:]
    /// Backing screens for "HiDPI scaling" of physical displays (not user visible).
    private var backingHandles: [String: DPVirtualDisplay] = [:]
    private let defaults: UserDefaults
    private static let storeKey = "virtualScreens.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storeKey),
           let decoded = try? JSONDecoder().decode([VirtualScreenConfig].self, from: data) {
            configs = decoded
        }
    }

    public static var isSupported: Bool { DPVirtualDisplay.isSupported() }

    private func persist() {
        if let data = try? JSONEncoder().encode(configs) { defaults.set(data, forKey: Self.storeKey) }
    }

    public func connectOnLaunchScreens() {
        for config in configs where config.connectOnLaunch { connect(config.id) }
    }

    public func isConnected(_ id: UUID) -> Bool { handles[id] != nil }

    public var allVirtualDisplayIDs: Set<CGDirectDisplayID> {
        Set(handles.values.map(\.displayID)).union(backingHandles.values.map(\.displayID))
    }

    public var backingDisplayIDs: Set<CGDirectDisplayID> { Set(backingHandles.values.map(\.displayID)) }

    @discardableResult
    public func add(_ config: VirtualScreenConfig, connect: Bool = true) -> UUID {
        var config = config
        config.id = UUID()
        configs.append(config)
        persist()
        if connect { self.connect(config.id) }
        return config.id
    }

    public func update(_ config: VirtualScreenConfig) {
        guard let index = configs.firstIndex(where: { $0.id == config.id }) else { return }
        let wasConnected = isConnected(config.id)
        configs[index] = config
        persist()
        if wasConnected {
            disconnect(config.id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.connect(config.id) }
        }
    }

    public func remove(_ id: UUID) {
        disconnect(id)
        configs.removeAll { $0.id == id }
        persist()
    }

    public func toggle(_ id: UUID) {
        if isConnected(id) { disconnect(id) } else { connect(id) }
    }

    @discardableResult
    public func connect(_ id: UUID) -> CGDirectDisplayID? {
        if let existing = handles[id] { return existing.displayID }
        guard let config = configs.first(where: { $0.id == id }),
              let handle = Self.create(config) else { return nil }
        handles[id] = handle
        activeIDs[id] = handle.displayID
        return handle.displayID
    }

    public func disconnect(_ id: UUID) {
        handles[id] = nil
        activeIDs[id] = nil
    }

    public func disconnectAll() {
        handles.removeAll()
        backingHandles.removeAll()
        activeIDs.removeAll()
    }

    static func create(_ config: VirtualScreenConfig) -> DPVirtualDisplay? {
        let maxPixels = config.maxPixelSize
        let mm = config.sizeInMillimeters
        guard let display = DPVirtualDisplay(
            name: config.name,
            maxPixelsWide: UInt32(maxPixels.width),
            maxPixelsHigh: UInt32(maxPixels.height),
            sizeInMillimeters: mm,
            serialNum: config.serial,
            productID: UInt32(0x1000 + (config.aspectWidth * 100 + config.aspectHeight) % 0xEFFF),
            vendorID: displayPilotVirtualVendorID
        ) else { return nil }
        let modes = config.pixelModes.map { NSValue(size: $0) }
        guard display.applyModes(modes, refreshRate: config.refreshRate, hiDPI: config.hiDPI) else { return nil }
        return display
    }

    // MARK: HiDPI backing screens

    public func backingDisplayID(forKey key: String) -> CGDirectDisplayID? { backingHandles[key]?.displayID }

    /// Creates an invisible-to-the-user virtual screen with the same aspect ratio
    /// as `physical` but up to 2× its pixel count, so macOS offers HiDPI modes.
    public func createBacking(forKey key: String, name: String, physical: CGDirectDisplayID, refreshRate: Double) -> CGDirectDisplayID? {
        if let existing = backingHandles[key] { return existing.displayID }
        let native = DisplayModes.nativePixelSize(for: physical)
        let w = Int(native.width), h = Int(native.height)
        guard w > 0, h > 0 else { return nil }
        let divisor = gcd(w, h)
        let physicalSize = CGDisplayScreenSize(physical)
        let diagonal = physicalSize.width > 0 ? (physicalSize.width * physicalSize.width + physicalSize.height * physicalSize.height).squareRoot() / 25.4 : 27
        let config = VirtualScreenConfig(
            name: "\(name) (HiDPI)",
            aspectWidth: w / divisor,
            aspectHeight: h / divisor,
            maxWidth: min(w, 8192),
            hiDPI: true,
            // Same refresh rate the panel runs at now (see DisplayHub.activateHiDPI).
            refreshRate: max(refreshRate, 30),
            diagonalInches: diagonal,
            serial: UInt32(truncatingIfNeeded: abs(key.hashValueStable)),
            connectOnLaunch: false
        )
        guard let handle = Self.create(config) else { return nil }
        backingHandles[key] = handle
        objectWillChange.send()
        return handle.displayID
    }

    public func removeBacking(forKey key: String) {
        backingHandles[key] = nil
        objectWillChange.send()
    }
}

func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }

extension String {
    /// FNV-1a: stable across launches (unlike `hashValue`).
    var hashValueStable: Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return Int(truncatingIfNeeded: hash & 0x7FFF_FFFF)
    }
}
