import SwiftUI
import DisplayPilotCore

/// Control Center-style slider. Optional tinted zones show the software-dim
/// range (left of `lowerZoneEnd`) and the XDR boost range (right of `upperZoneStart`).
struct PillSlider: View {
    var value: Double
    var range: ClosedRange<Double>
    var lowerZoneEnd: Double? = nil
    var upperZoneStart: Double? = nil
    var tint: Color = .accentColor
    var height: CGFloat = 22
    var onChange: (Double) -> Void

    private func x(_ v: Double, _ width: CGFloat) -> CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return CGFloat((v - range.lowerBound) / span) * width
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let fill = min(max(x(value, w), 0), w)
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.primary.opacity(0.09))
                if let low = lowerZoneEnd, low > range.lowerBound {
                    Rectangle().fill(Color.indigo.opacity(0.16)).frame(width: x(low, w))
                }
                if let high = upperZoneStart, high < range.upperBound {
                    Rectangle().fill(Color.orange.opacity(0.18))
                        .frame(width: w - x(high, w))
                        .offset(x: x(high, w))
                }
                Rectangle()
                    .fill(fillStyle(width: w))
                    .frame(width: fill)
                // zone dividers
                ForEach([lowerZoneEnd, upperZoneStart].compactMap { $0 }.filter { range.contains($0) && $0 != range.lowerBound && $0 != range.upperBound }, id: \.self) { mark in
                    Rectangle().fill(Color.primary.opacity(0.25)).frame(width: 1).offset(x: x(mark, w))
                }
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                    .frame(width: height - 4, height: height - 4)
                    .offset(x: min(max(fill - (height - 4) / 2, 2), max(w - (height - 4) - 2, 2)))
            }
            .clipShape(Capsule())
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let fraction = min(max(g.location.x / max(w, 1), 0), 1)
                        onChange(range.lowerBound + Double(fraction) * (range.upperBound - range.lowerBound))
                    }
            )
        }
        .frame(height: height)
    }

    private func fillStyle(width: CGFloat) -> LinearGradient {
        if let high = upperZoneStart, value > high {
            return LinearGradient(colors: [tint, .orange, .yellow], startPoint: .leading, endPoint: .trailing)
        }
        if let low = lowerZoneEnd, value < low {
            return LinearGradient(colors: [.indigo.opacity(0.7), .indigo], startPoint: .leading, endPoint: .trailing)
        }
        return LinearGradient(colors: [tint.opacity(0.85), tint], startPoint: .leading, endPoint: .trailing)
    }
}

/// Icon + slider + value label row.
struct SliderRow: View {
    let symbol: String
    var value: Double
    var range: ClosedRange<Double> = 0...1
    var label: String
    var help: String = ""
    var symbolAction: (() -> Void)? = nil
    var onChange: (Double) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let symbolAction {
                    Button(action: symbolAction) { Image(systemName: symbol) }.buttonStyle(.borderless)
                } else {
                    Image(systemName: symbol)
                }
            }
            .frame(width: 18)
            .foregroundStyle(.secondary)
            PillSlider(value: value, range: range, onChange: onChange)
            Text(label)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .trailing)
        }
        .help(help)
    }
}

struct BrightnessRow: View {
    @ObservedObject var controller: DisplayController

    var body: some View {
        let c = controller
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 18)
                .foregroundStyle(c.level > 1 ? Color.orange : Color.secondary)
            PillSlider(
                value: c.level,
                range: c.minLevel...c.maxLevel,
                lowerZoneEnd: c.minLevel < 0 ? 0 : nil,
                upperZoneStart: c.maxLevel > 1 ? 1 : nil,
                onChange: { c.setLevel($0) }
            )
            .opacity(c.probing ? 0.5 : 1)
            Text(c.levelLabel)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .trailing)
        }
        .help(helpText)
    }

    private var symbol: String {
        let l = controller.level
        if l > 1 { return "sun.max.trianglebadge.exclamationmark" }
        if l < 0 { return "moon.fill" }
        return l > 0.5 ? "sun.max.fill" : "sun.min.fill"
    }

    private var helpText: String {
        var parts = ["Brightness"]
        if controller.minLevel < 0 { parts.append("purple zone: software dimming below the hardware minimum") }
        if controller.maxLevel > 1 { parts.append("orange zone: XDR/HDR extra brightness") }
        if !controller.hasHardwareBrightness { parts.append("software dimming (no hardware control found)") }
        return parts.joined(separator: " · ")
    }
}
