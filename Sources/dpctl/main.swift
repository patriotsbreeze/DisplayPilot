import AppKit
import CoreGraphics
import DisplayPilotCore

// dpctl — command-line control for DisplayPilot.
// Every command talks to the hardware directly, so it also works without the app.

setvbuf(stdout, nil, _IONBF, 0)

let usage = """
dpctl — DisplayPilot command line

USAGE
  dpctl list                              List displays
  dpctl info <display>                    Show details for a display
  dpctl modes <display>                   List resolutions
  dpctl mode <display> <W>x<H> [hidpi|lodpi] [hz]
  dpctl brightness <display> [0-100]      Get / set hardware brightness
  dpctl contrast <display> [0-100]        DDC contrast
  dpctl volume <display> [0-100]          DDC volume
  dpctl mute <display> on|off             DDC mute
  dpctl input <display> [code|hdmi1|dp1|usbc1...]
  dpctl ddc <display> <vcp> [value]       Raw DDC read / write (hex or decimal)
  dpctl rotate <display> 0|90|180|270
  dpctl main <display>                    Make display the main display
  dpctl mirror <display> <source>|off
  dpctl disconnect <display>              Logically disconnect (session only)
  dpctl connect <display-id>
  dpctl virtual <W>x<H> [hidpi] [name]    Create a virtual screen until Ctrl-C

<display> is an index from `dpctl list`, a display ID, "main", "builtin" or part of a name.
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

func parseNumber(_ s: String) -> Int? {
    if s.lowercased().hasPrefix("0x") { return Int(s.dropFirst(2), radix: 16) }
    return Int(s)
}

let displays = DisplayEnumerator.allDisplays()

func resolve(_ query: String) -> DisplayInfo {
    let q = query.lowercased()
    if q == "main", let d = displays.first(where: \.isMain) { return d }
    if q == "builtin", let d = displays.first(where: \.isBuiltin) { return d }
    if let n = Int(q) {
        if n >= 1, n <= displays.count { return displays[n - 1] }
        if let raw = UInt32(exactly: n), let d = displays.first(where: { $0.id == raw }) { return d }
    }
    if let d = displays.first(where: { $0.name.lowercased().contains(q) }) { return d }
    fail("No display matches '\(query)'. Run `dpctl list`.")
}

func ddcChannel(_ d: DisplayInfo) -> DDCChannel {
    guard !d.isBuiltin else { fail("DDC is not available on the built-in display.") }
    guard let channel = DDCServiceLocator.channels(for: displays.filter { !$0.isBuiltin && !$0.isVirtual })[d.id] else {
        fail("No DDC channel found for \(d.name). (DDC needs Apple Silicon and a DDC/CI capable monitor.)")
    }
    return channel
}

func percentCommand(_ d: DisplayInfo, _ vcp: VCP, _ arg: String?) {
    let channel = ddcChannel(d)
    guard let value = channel.readSync(vcp.rawValue) else { fail("Monitor did not answer VCP 0x\(String(vcp.rawValue, radix: 16)).") }
    guard let arg else {
        print("\(Int((Double(value.current) / Double(max(value.max, 1)) * 100).rounded()))  (raw \(value.current)/\(value.max))")
        return
    }
    guard let percent = Double(arg), percent.isFinite else { fail("Expected a number from 0 to 100") }
    let raw = UInt16((min(max(percent, 0), 100) / 100 * Double(value.max)).rounded())
    print(channel.writeSync(vcp.rawValue, raw) ? "ok" : "write failed")
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { print(usage); exit(0) }

switch command {
case "list", "ls":
    for (i, d) in displays.enumerated() {
        var flags: [String] = []
        if d.isMain { flags.append("main") }
        if d.isBuiltin { flags.append("built-in") }
        if d.isVirtual { flags.append("virtual") }
        if let m = d.mirrorSource { flags.append("mirrors \(m)") }
        let mode = DisplayModes.current(for: d.id)
        let res = mode.map { "\($0.sizeLabel)\($0.isHiDPI ? " HiDPI" : "") @ \($0.refreshLabel)" } ?? "-"
        print("\(i + 1). [\(d.id)] \(d.name)  \(res)  \(flags.joined(separator: ", "))")
    }

case "info":
    guard args.count >= 2 else { fail(usage) }
    let d = resolve(args[1])
    let native = DisplayModes.nativePixelSize(for: d.id)
    print("""
    Name:        \(d.name)
    ID:          \(d.id)
    UUID:        \(d.uuid)
    Vendor:      0x\(String(d.vendorID, radix: 16))  Model: 0x\(String(d.modelID, radix: 16))  Serial: \(d.serial)
    Built-in:    \(d.isBuiltin)   Virtual: \(d.isVirtual)   Main: \(d.isMain)
    Bounds:      \(d.bounds)
    Native:      \(Int(native.width))×\(Int(native.height)) px
    Rotation:    \(DisplayConfigurator.rotation(d.id).map { "\($0)°" } ?? "unknown")
    EDR headroom: \(EDRBoostManager.potentialHeadroom(d.id))
    Key:         \(d.persistentKey)
    """)

case "modes":
    guard args.count >= 2 else { fail(usage) }
    let d = resolve(args[1])
    let current = DisplayModes.current(for: d.id)
    for m in DisplayModes.all(for: d.id) {
        let mark = m.id == current?.id ? "*" : " "
        print("\(mark) \(m.sizeLabel.padding(toLength: 14, withPad: " ", startingAt: 0)) \(m.refreshLabel.padding(toLength: 8, withPad: " ", startingAt: 0)) \(m.detailLabel)  [id \(m.id)]")
    }

case "mode":
    guard args.count >= 3 else { fail(usage) }
    let d = resolve(args[1])
    let parts = args[2].lowercased().split(separator: "x").compactMap { Int($0) }
    guard parts.count == 2, parts.allSatisfy({ $0 > 0 }) else { fail("Size must look like 1920x1080") }
    var hiDPI: Bool?
    var hz: Double?
    for extra in args.dropFirst(3) {
        if extra == "hidpi" { hiDPI = true } else if extra == "lodpi" { hiDPI = false } else if let v = Double(extra) { hz = v }
    }
    guard let mode = DisplayModes.best(for: d.id, width: parts[0], height: parts[1], hiDPI: hiDPI, refresh: hz) else {
        fail("No such mode. See `dpctl modes \(args[1])`.")
    }
    print(DisplayModes.set(mode, on: d.id) ? "Set \(mode.sizeLabel) \(mode.detailLabel) \(mode.refreshLabel)" : "failed")

case "brightness":
    guard args.count >= 2 else { fail(usage) }
    let d = resolve(args[1])
    if DPNativeBrightness.supported(d.id) {
        if args.count > 2 {
            guard let p = Double(args[2]), p.isFinite else { fail("Expected a number from 0 to 100") }
            print(DPNativeBrightness.set(d.id, p / 100) ? "ok" : "failed")
        } else {
            print(Int(((DPNativeBrightness.get(d.id) ?? 0) * 100).rounded()))
        }
    } else if d.isBuiltin {
        fail("Brightness control is not available for this display.")
    } else {
        percentCommand(d, .brightness, args.count > 2 ? args[2] : nil)
    }

case "contrast":
    guard args.count >= 2 else { fail(usage) }
    percentCommand(resolve(args[1]), .contrast, args.count > 2 ? args[2] : nil)

case "volume":
    guard args.count >= 2 else { fail(usage) }
    percentCommand(resolve(args[1]), .volume, args.count > 2 ? args[2] : nil)

case "mute":
    guard args.count >= 3 else { fail(usage) }
    let channel = ddcChannel(resolve(args[1]))
    print(channel.writeSync(VCP.mute.rawValue, args[2] == "on" ? 1 : 2) ? "ok" : "failed")

case "input":
    guard args.count >= 2 else { fail(usage) }
    let channel = ddcChannel(resolve(args[1]))
    if args.count == 2 {
        guard let v = channel.readSync(VCP.inputSource.rawValue) else { fail("No answer") }
        let code = v.current & 0xFF
        print("0x\(String(code, radix: 16)) \(InputSource(rawValue: code)?.name ?? "")")
    } else {
        let aliases: [String: UInt16] = ["hdmi1": 0x11, "hdmi2": 0x12, "dp1": 0x0F, "dp2": 0x10, "usbc1": 0x1B, "usbc2": 0x1C, "dvi1": 0x03, "vga1": 0x01]
        guard let code = aliases[args[2].lowercased()] ?? parseNumber(args[2]).flatMap(UInt16.init(exactly:)) else {
            fail("Unknown input '\(args[2])'. Use hdmi1, dp1, usbc1… or a code 0-65535.")
        }
        print(channel.writeSync(VCP.inputSource.rawValue, code) ? "ok" : "failed")
    }

case "ddc":
    guard args.count >= 3 else { fail(usage) }
    guard let vcp = parseNumber(args[2]).flatMap(UInt8.init(exactly:)) else { fail("VCP code must be 0x00-0xFF") }
    let channel = ddcChannel(resolve(args[1]))
    if args.count > 3 {
        guard let value = parseNumber(args[3]).flatMap(UInt16.init(exactly:)) else { fail("Value must be 0-65535") }
        print(channel.writeSync(vcp, value) ? "ok" : "failed")
    } else if let v = channel.readSync(vcp) {
        print("current \(v.current)  max \(v.max)")
    } else {
        fail("No answer")
    }

case "rotate":
    guard args.count >= 3, let deg = Int(args[2]), [0, 90, 180, 270].contains(deg) else { fail(usage) }
    print(DisplayConfigurator.setRotation(resolve(args[1]).id, degrees: deg) ? "ok" : "failed")

case "main":
    guard args.count >= 2 else { fail(usage) }
    print(DisplayConfigurator.setMain(resolve(args[1]).id) ? "ok" : "failed")

case "mirror":
    guard args.count >= 3 else { fail(usage) }
    let d = resolve(args[1])
    if args[2] == "off" {
        print(DisplayConfigurator.stopMirroring(d.id) ? "ok" : "failed")
    } else {
        print(DisplayConfigurator.mirror(d.id, of: resolve(args[2]).id) ? "ok" : "failed")
    }

case "disconnect":
    guard args.count >= 2 else { fail(usage) }
    let d = resolve(args[1])
    guard displays.filter({ CGDisplayIsActive($0.id) != 0 }).count > 1 else { fail("Refusing to disconnect the only active display.") }
    if DisplayConfigurator.setConnected(d.id, false) {
        print("Disconnected \(d.name). Reconnect with: dpctl connect \(d.id)")
    } else {
        fail("failed")
    }

case "connect":
    guard args.count >= 2, let id = UInt32(args[1]) else { fail(usage) }
    print(DisplayConfigurator.setConnected(id, true) ? "ok" : "failed")

case "virtual":
    guard args.count >= 2 else { fail(usage) }
    let parts = args[1].lowercased().split(separator: "x").compactMap { Int($0) }
    guard parts.count == 2, (320...8192).contains(parts[0]), (200...8192).contains(parts[1]) else {
        fail("Size must look like 2560x1440 (320-8192 wide)")
    }
    let hiDPI = args.contains("hidpi")
    let name = args.dropFirst(2).filter { $0 != "hidpi" }.joined(separator: " ")
    let g = { (a: Int, b: Int) -> Int in var a = a, b = b; while b != 0 { (a, b) = (b, a % b) }; return a }(parts[0], parts[1])
    let config = VirtualScreenConfig(name: name.isEmpty ? "dpctl Virtual" : name, aspectWidth: parts[0] / g, aspectHeight: parts[1] / g,
                                     maxWidth: parts[0], hiDPI: hiDPI, connectOnLaunch: false)
    let manager = MainActor.assumeIsolated { VirtualDisplayManager(defaults: UserDefaults(suiteName: "dpctl.ephemeral")!) }
    let id = MainActor.assumeIsolated { () -> CGDirectDisplayID? in
        let uuid = manager.add(config, connect: true)
        return manager.activeIDs[uuid]
    }
    guard let id else { fail("Could not create a virtual display.") }
    print("Virtual display \(id) created (\(parts[0])x\(parts[1])\(hiDPI ? ", HiDPI" : "")). Press Ctrl-C to remove it.")
    signal(SIGINT) { _ in exit(0) }
    RunLoop.main.run()

case "help", "-h", "--help":
    print(usage)

default:
    fail("Unknown command '\(command)'.\n\n\(usage)")
}
