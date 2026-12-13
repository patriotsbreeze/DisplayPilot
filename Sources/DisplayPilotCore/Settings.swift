import Foundation

public enum DimMethod: String, Codable, CaseIterable, Identifiable, Sendable {
    case gamma
    case overlay

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .gamma: return "Gamma table"
        case .overlay: return "Overlay"
        }
    }
}

/// Everything DisplayPilot remembers about one physical display.
public struct DisplaySettings: Codable, Equatable, Sendable {
    /// Unified brightness level. -1...0 software dimming, 0...1 hardware, 1...2 XDR boost.
    public var level: Double?
    /// Whether `level` was saved while the display had no hardware control
    /// (nil for settings written by older versions).
    public var levelIsSoftware: Bool?
    public var color = ColorAdjustment()
    /// Continue dimming in software once hardware brightness reaches 0.
    public var dimBelowMinimum = true
    /// Allow boosting past 100% on XDR / HDR panels.
    public var extendedBrightness = true
    public var dimMethod: DimMethod = .gamma
    public var syncWithBuiltIn = false
    public var syncOffset: Double = 0
    public var hiDPIScaling = false
    public var hiDPIWidth: Int?
    public var hiDPIHeight: Int?
    public var customName: String?
    public var hiddenInMenu = false
    /// Restore the last resolution when this display reconnects.
    public var protectResolution = false
    public var savedModeWidth: Int?
    public var savedModeHeight: Int?
    public var savedModeHiDPI: Bool?
    public var savedModeRefresh: Double?

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DisplaySettings()
        level = try c.decodeIfPresent(Double.self, forKey: .level)
        levelIsSoftware = try c.decodeIfPresent(Bool.self, forKey: .levelIsSoftware)
        color = try c.decodeIfPresent(ColorAdjustment.self, forKey: .color) ?? d.color
        dimBelowMinimum = try c.decodeIfPresent(Bool.self, forKey: .dimBelowMinimum) ?? d.dimBelowMinimum
        extendedBrightness = try c.decodeIfPresent(Bool.self, forKey: .extendedBrightness) ?? d.extendedBrightness
        dimMethod = try c.decodeIfPresent(DimMethod.self, forKey: .dimMethod) ?? d.dimMethod
        syncWithBuiltIn = try c.decodeIfPresent(Bool.self, forKey: .syncWithBuiltIn) ?? d.syncWithBuiltIn
        syncOffset = try c.decodeIfPresent(Double.self, forKey: .syncOffset) ?? d.syncOffset
        hiDPIScaling = try c.decodeIfPresent(Bool.self, forKey: .hiDPIScaling) ?? d.hiDPIScaling
        hiDPIWidth = try c.decodeIfPresent(Int.self, forKey: .hiDPIWidth)
        hiDPIHeight = try c.decodeIfPresent(Int.self, forKey: .hiDPIHeight)
        customName = try c.decodeIfPresent(String.self, forKey: .customName)
        hiddenInMenu = try c.decodeIfPresent(Bool.self, forKey: .hiddenInMenu) ?? d.hiddenInMenu
        protectResolution = try c.decodeIfPresent(Bool.self, forKey: .protectResolution) ?? d.protectResolution
        savedModeWidth = try c.decodeIfPresent(Int.self, forKey: .savedModeWidth)
        savedModeHeight = try c.decodeIfPresent(Int.self, forKey: .savedModeHeight)
        savedModeHiDPI = try c.decodeIfPresent(Bool.self, forKey: .savedModeHiDPI)
        savedModeRefresh = try c.decodeIfPresent(Double.self, forKey: .savedModeRefresh)
    }
}

public enum SettingsStore {
    static func key(_ displayKey: String) -> String { "display.\(displayKey)" }

    public static func load(_ displayKey: String, defaults: UserDefaults = .standard) -> DisplaySettings {
        guard let data = defaults.data(forKey: key(displayKey)),
              let settings = try? JSONDecoder().decode(DisplaySettings.self, from: data) else { return DisplaySettings() }
        return settings
    }

    public static func exists(_ displayKey: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.data(forKey: key(displayKey)) != nil
    }

    public static func save(_ settings: DisplaySettings, for displayKey: String, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: key(displayKey)) }
    }
}

// MARK: - Profiles

/// A named snapshot of every display's state ("Work", "Movie night", ...).
public struct DisplayProfile: Codable, Identifiable, Hashable, Sendable {
    public struct Entry: Codable, Hashable, Sendable {
        public var level: Double?
        public var contrast: Double?
        public var volume: Double?
        public var color: ColorAdjustment
        public var modeWidth: Int?
        public var modeHeight: Int?
        public var modeHiDPI: Bool?
        public var modeRefresh: Double?
    }

    public var id = UUID()
    public var name: String
    public var symbol: String
    public var entries: [String: Entry]

    public init(name: String, symbol: String = "rectangle.3.group", entries: [String: Entry]) {
        self.name = name
        self.symbol = symbol
        self.entries = entries
    }
}

