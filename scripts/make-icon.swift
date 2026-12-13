// DisplayPilot app icon: a monitor whose screen shows a rising sun (brightness).
// Draws a 1024x1024 macOS Big Sur-style icon with CoreGraphics, no external assets.
// Usage: swift scripts/make-icon.swift <out.png> <out_64.png>
// Then `make icon` turns the PNG into Resources/AppIcon.icns.
import AppKit
import CoreGraphics

let S: CGFloat = 1024
let args = CommandLine.arguments
let outPath = args.count > 1 ? args[1] : "logo_sun.png"
let smallPath = args.count > 2 ? args[2] : "logo_sun_64.png"

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
func gradient(_ stops: [(CGColor, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: cs, colors: stops.map { $0.0 } as CFArray, locations: stops.map { $0.1 })!
}

// Continuous-curvature rounded rect (Apple-style "squircle"), built from the
// well-known UIBezierPath continuous-corner approximation.
func continuousRect(_ r: CGRect, radius rad: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let limit = min(r.width, r.height) / 2 / 1.52866483
    let c = min(rad, limit)
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    let l = r.minX, t = r.minY, rr = r.maxX, b = r.maxY  // y-down coordinates
    p.move(to: pt(l + 1.52866483 * c, t))
    p.addLine(to: pt(rr - 1.52866471 * c, t))
    p.addCurve(to: pt(rr - 0.66993427 * c, t + 0.06549600 * c), control1: pt(rr - 1.08849323 * c, t), control2: pt(rr - 0.86840689 * c, t))
    p.addLine(to: pt(rr - 0.63149399 * c, t + 0.07491100 * c))
    p.addCurve(to: pt(rr - 0.07491176 * c, t + 0.63149399 * c), control1: pt(rr - 0.37282392 * c, t + 0.16905899 * c), control2: pt(rr - 0.16906013 * c, t + 0.37282401 * c))
    p.addCurve(to: pt(rr, t + 1.52866483 * c), control1: pt(rr, t + 0.86840701 * c), control2: pt(rr, t + 1.08849299 * c))
    p.addLine(to: pt(rr, b - 1.52866471 * c))
    p.addCurve(to: pt(rr - 0.06549569 * c, b - 0.66993493 * c), control1: pt(rr, b - 1.08849323 * c), control2: pt(rr, b - 0.86840689 * c))
    p.addLine(to: pt(rr - 0.07491111 * c, b - 0.63149399 * c))
    p.addCurve(to: pt(rr - 0.63149399 * c, b - 0.07491111 * c), control1: pt(rr - 0.16905883 * c, b - 0.37282392 * c), control2: pt(rr - 0.37282392 * c, b - 0.16905883 * c))
    p.addCurve(to: pt(rr - 1.52866471 * c, b), control1: pt(rr - 0.86840689 * c, b), control2: pt(rr - 1.08849323 * c, b))
    p.addLine(to: pt(l + 1.52866483 * c, b))
    p.addCurve(to: pt(l + 0.66993427 * c, b - 0.06549569 * c), control1: pt(l + 1.08849299 * c, b), control2: pt(l + 0.86840701 * c, b))
    p.addLine(to: pt(l + 0.63149399 * c, b - 0.07491111 * c))
    p.addCurve(to: pt(l + 0.07491100 * c, b - 0.63149399 * c), control1: pt(l + 0.37282401 * c, b - 0.16905883 * c), control2: pt(l + 0.16905899 * c, b - 0.37282392 * c))
    p.addCurve(to: pt(l, b - 1.52866471 * c), control1: pt(l, b - 0.86840689 * c), control2: pt(l, b - 1.08849323 * c))
    p.addLine(to: pt(l, t + 1.52866483 * c))
    p.addCurve(to: pt(l + 0.06549600 * c, t + 0.66993427 * c), control1: pt(l, t + 1.08849299 * c), control2: pt(l, t + 0.86840701 * c))
    p.addLine(to: pt(l + 0.07491100 * c, t + 0.63149399 * c))
    p.addCurve(to: pt(l + 0.63149399 * c, t + 0.07491100 * c), control1: pt(l + 0.16905899 * c, t + 0.37282401 * c), control2: pt(l + 0.37282401 * c, t + 0.16905899 * c))
    p.addCurve(to: pt(l + 1.52866483 * c, t), control1: pt(l + 0.86840701 * c, t), control2: pt(l + 1.08849299 * c, t))
    p.closeSubpath()
    return p
}

let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Work in y-down coordinates.
ctx.translateBy(x: 0, y: S)
ctx.scaleBy(x: 1, y: -1)
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)
ctx.interpolationQuality = .high

func linear(_ g: CGGradient, _ a: CGPoint, _ b: CGPoint) {
    ctx.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
func clip(_ path: CGPath, _ body: () -> Void) {
    ctx.saveGState(); ctx.addPath(path); ctx.clip(); body(); ctx.restoreGState()
}

// ---------- Body ----------
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = continuousRect(body, radius: 185)

// Drop shadow (y-down context, so positive offset height moves shadow up visually; flip sign)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.38))
ctx.addPath(bodyPath); ctx.setFillColor(rgb(30, 30, 80)); ctx.fillPath()
ctx.restoreGState()

clip(bodyPath) {
    // Deep indigo (top) to vivid blue (bottom)
    linear(gradient([(rgb(38, 30, 112), 0), (rgb(40, 52, 168), 0.55), (rgb(28, 110, 222), 1)]),
           CGPoint(x: 512, y: 100), CGPoint(x: 512, y: 924))
    // Soft top-left sheen
    ctx.drawRadialGradient(gradient([(rgb(255, 255, 255, 0.10), 0), (rgb(255, 255, 255, 0), 1)]),
                           startCenter: CGPoint(x: 330, y: 160), startRadius: 0,
                           endCenter: CGPoint(x: 330, y: 160), endRadius: 620, options: [])
    // Warm glow cast from the screen onto the body
    ctx.drawRadialGradient(gradient([(rgb(255, 150, 80, 0.20), 0), (rgb(255, 150, 80, 0), 1)]),
                           startCenter: CGPoint(x: 512, y: 600), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 600), endRadius: 470, options: [])
}
// Inner hairline highlight on the body edge
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
ctx.addPath(bodyPath); ctx.setStrokeColor(rgb(255, 255, 255, 0.14)); ctx.setLineWidth(4); ctx.strokePath()
ctx.restoreGState()

// ---------- Monitor geometry ----------
let screenW: CGFloat = 620, screenH: CGFloat = 418
let neckH: CGFloat = 58, baseH: CGFloat = 30
let groupH = screenH + neckH + baseH
let top = 512 - groupH / 2 - 6
let outer = CGRect(x: 512 - screenW / 2, y: top, width: screenW, height: screenH)
let outerPath = continuousRect(outer, radius: 52)
let bez: CGFloat = 24
let inner = outer.insetBy(dx: bez, dy: bez)
let innerPath = continuousRect(inner, radius: 30)

let silver = gradient([(rgb(252, 253, 255), 0), (rgb(226, 231, 242), 0.6), (rgb(196, 204, 222), 1)])

// Stand: neck + base, drawn under the screen
let neckW: CGFloat = 112
let neck = CGMutablePath()
let nTop = outer.maxY - 10, nBot = outer.maxY + neckH
neck.move(to: CGPoint(x: 512 - neckW / 2, y: nTop))
neck.addLine(to: CGPoint(x: 512 + neckW / 2, y: nTop))
neck.addLine(to: CGPoint(x: 512 + neckW / 2 + 14, y: nBot))
neck.addLine(to: CGPoint(x: 512 - neckW / 2 - 14, y: nBot))
neck.closeSubpath()
let baseW: CGFloat = 300
let baseRect = CGRect(x: 512 - baseW / 2, y: nBot - 2, width: baseW, height: baseH)
let basePath = CGPath(roundedRect: baseRect, cornerWidth: baseH / 2, cornerHeight: baseH / 2, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: rgb(5, 5, 40, 0.45))
ctx.addPath(neck); ctx.addPath(basePath); ctx.setFillColor(rgb(200, 207, 225)); ctx.fillPath()
ctx.restoreGState()
clip(neck) {
    linear(gradient([(rgb(150, 160, 188), 0), (rgb(205, 212, 230), 1)]), CGPoint(x: 512, y: nTop), CGPoint(x: 512, y: nBot))
}
clip(basePath) {
    linear(gradient([(rgb(246, 248, 253), 0), (rgb(190, 198, 218), 1)]), CGPoint(x: 512, y: baseRect.minY), CGPoint(x: 512, y: baseRect.maxY))
}

// Bezel with shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 36, color: rgb(5, 5, 40, 0.5))
ctx.addPath(outerPath); ctx.setFillColor(rgb(230, 234, 245)); ctx.fillPath()
ctx.restoreGState()
clip(outerPath) { linear(silver, CGPoint(x: 512, y: outer.minY), CGPoint(x: 512, y: outer.maxY)) }

// ---------- Screen: sunrise ----------
let horizon = inner.maxY            // sun rises from the bottom edge
let sunC = CGPoint(x: 512, y: horizon + 6)
let sunR: CGFloat = 124

clip(innerPath) {
    // Sky: deep violet at top -> magenta -> orange -> gold near horizon
    linear(gradient([(rgb(40, 30, 118), 0), (rgb(110, 48, 160), 0.30), (rgb(226, 78, 124), 0.64),
                     (rgb(250, 122, 76), 0.88), (rgb(255, 150, 80), 1)]),
           CGPoint(x: 512, y: inner.minY), CGPoint(x: 512, y: inner.maxY))
    // Large halo around the sun
    ctx.drawRadialGradient(gradient([(rgb(255, 226, 150, 0.70), 0), (rgb(255, 180, 100, 0.25), 0.45), (rgb(255, 160, 90, 0), 1)]),
                           startCenter: sunC, startRadius: sunR * 0.95, endCenter: sunC, endRadius: sunR * 2.6, options: [.drawsBeforeStartLocation])

    // Rays: rounded capsules fanned over the upper half
    let rayCount = 5
    let rIn = sunR + 40, rOut = sunR + 114
    ctx.setLineCap(.round)
    ctx.setLineWidth(36)
    for i in 0..<rayCount {
        let a = CGFloat.pi + CGFloat.pi * (CGFloat(i) + 0.5) / CGFloat(rayCount) // 180..360 deg (upwards in y-down)
        let ro = rOut
        let p1 = CGPoint(x: sunC.x + cos(a) * rIn, y: sunC.y + sin(a) * rIn)
        let p2 = CGPoint(x: sunC.x + cos(a) * ro, y: sunC.y + sin(a) * ro)
        ctx.setStrokeColor(rgb(255, 248, 220))
        ctx.move(to: p1); ctx.addLine(to: p2); ctx.strokePath()
    }

    // Sun disc
    let disc = CGPath(ellipseIn: CGRect(x: sunC.x - sunR, y: sunC.y - sunR, width: sunR * 2, height: sunR * 2), transform: nil)
    clip(disc) {
        ctx.drawRadialGradient(gradient([(rgb(255, 255, 248), 0), (rgb(255, 242, 170), 0.5), (rgb(255, 208, 92), 1)]),
                               startCenter: CGPoint(x: sunC.x, y: sunC.y - sunR * 0.35), startRadius: 0,
                               endCenter: sunC, endRadius: sunR, options: [.drawsAfterEndLocation])
    }
    ctx.addPath(disc); ctx.setStrokeColor(rgb(255, 250, 225, 0.9)); ctx.setLineWidth(6); ctx.strokePath()

    // Glass sheen: subtle diagonal highlight on the upper-left of the screen
    let sheen = CGMutablePath()
    sheen.move(to: CGPoint(x: inner.minX, y: inner.minY))
    sheen.addLine(to: CGPoint(x: inner.minX + inner.width * 0.62, y: inner.minY))
    sheen.addLine(to: CGPoint(x: inner.minX + inner.width * 0.30, y: inner.maxY))
    sheen.addLine(to: CGPoint(x: inner.minX, y: inner.maxY))
    sheen.closeSubpath()
    clip(sheen) {
        linear(gradient([(rgb(255, 255, 255, 0.10), 0), (rgb(255, 255, 255, 0.0), 1)]),
               CGPoint(x: inner.minX, y: inner.minY), CGPoint(x: inner.minX + 300, y: inner.maxY))
    }
}
// Inner screen edge (thin dark line for crispness)
ctx.addPath(innerPath); ctx.setStrokeColor(rgb(20, 16, 60, 0.35)); ctx.setLineWidth(3); ctx.strokePath()

// ---------- Export ----------
let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: outPath))

// 64 px downscale
let small = 64
let sctx = CGContext(data: nil, width: small, height: small, bitsPerComponent: 8, bytesPerRow: 0,
                     space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
sctx.interpolationQuality = .high
sctx.draw(img, in: CGRect(x: 0, y: 0, width: small, height: small))
try! NSBitmapImageRep(cgImage: sctx.makeImage()!).representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: smallPath))
print("wrote \(outPath) and \(smallPath)")
