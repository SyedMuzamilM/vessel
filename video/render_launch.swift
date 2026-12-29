import Foundation
import CoreGraphics
import CoreText
import AppKit

// ============================================================================
// VESSEL LAUNCH VIDEO RENDERER — 1920x1080 @ 60fps (25.0s = 1500 frames)
// Aesthetic: blood-lang.org Obsidian (#090909) + Blood Crimson (#E63244/#DC1F3A)
//            + Anatomically branching blood vessels + tangent-aligned flowing
//              biconcave erythrocytes + 72 BPM heartbeat & obsidian synth score
//
// Parallelism: Uses multi-process slice workers (each with isolated CoreGraphics
//              rasterizer state — avoiding macOS libRIP multi-thread contention)
//              concatenated seamlessly on exact 250-frame GOP boundaries.
// ============================================================================

let W = 1920
let H = 1080
let FPS = 60
let DURATION: Double = 25.0
let TOTAL_FRAMES = Int(DURATION * Double(FPS))

struct Pt {
    var x: Double
    var y: Double
}

struct VesselSpline {
    let p0: Pt
    let p1: Pt
    let p2: Pt
    let p3: Pt
    let width: Double
    let depth: Double      // 0.35 (deep capillary) .. 1.0 (foreground main artery)
    let growStart: Double  // seconds when vessel starts growing
    let growDur: Double
    let phase: Double
}

struct BloodCell {
    let splineIdx: Int
    let offset: Double
    let speed: Double
    let radius: Double
    let jitterN: Double    // lateral offset along spline normal
    let brightness: Double
}

struct AmbientDroplet {
    let x: Double
    let y: Double
    let vx: Double
    let vy: Double
    let radius: Double
    let alpha: Double
    let phase: Double
}

// Smoothstep & easing helpers
@inline(__always) func clamp01(_ x: Double) -> Double { min(1.0, max(0.0, x)) }
@inline(__always) func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = clamp01((x - a) / (b - a))
    return t * t * (3.0 - 2.0 * t)
}
@inline(__always) func easeOutCubic(_ t: Double) -> Double {
    let u = 1.0 - clamp01(t)
    return 1.0 - u * u * u
}
@inline(__always) func easeOutExpo(_ t: Double) -> Double {
    let c = clamp01(t)
    return c >= 1.0 ? 1.0 : 1.0 - pow(2.0, -10.0 * c)
}

// Heartbeat pulse envelope (lub-DUB at 72 BPM = every 0.833333s, clamped <= 1.0)
func heartbeatPulse(_ t: Double) -> Double {
    let period = 0.833333
    let ph = t.truncatingRemainder(dividingBy: period)
    let lub = exp(-pow((ph - 0.08) / 0.045, 2.0)) * 0.70
    let dub = exp(-pow((ph - 0.25) / 0.065, 2.0)) * 0.98
    return min(1.0, lub + dub)
}

func evalCubic(_ s: VesselSpline, _ u: Double) -> Pt {
    let mu = 1.0 - u
    let b0 = mu * mu * mu
    let b1 = 3.0 * mu * mu * u
    let b2 = 3.0 * mu * u * u
    let b3 = u * u * u
    return Pt(
        x: b0 * s.p0.x + b1 * s.p1.x + b2 * s.p2.x + b3 * s.p3.x,
        y: b0 * s.p0.y + b1 * s.p1.y + b2 * s.p2.y + b3 * s.p3.y
    )
}

func evalCubicTangent(_ s: VesselSpline, _ u: Double) -> Pt {
    let mu = 1.0 - u
    let dx = 3.0 * mu * mu * (s.p1.x - s.p0.x)
           + 6.0 * mu * u * (s.p2.x - s.p1.x)
           + 3.0 * u * u * (s.p3.x - s.p2.x)
    let dy = 3.0 * mu * mu * (s.p1.y - s.p0.y)
           + 6.0 * mu * u * (s.p2.y - s.p1.y)
           + 3.0 * u * u * (s.p3.y - s.p2.y)
    let len = max(1e-6, hypot(dx, dy))
    return Pt(x: dx / len, y: dy / len)
}

func evalVesselPoint(_ s: VesselSpline, _ u: Double, _ t: Double) -> (Pt, Pt) {
    let base = evalCubic(s, u)
    let tan = evalCubicTangent(s, u)
    // Normal vector perpendicular to vessel tangent
    let nx = -tan.y
    let ny = tan.x
    // Subtle peristaltic arterial wave along the normal
    let wave = sin(u * 8.0 - t * 2.6 + s.phase) * (3.6 * s.depth)
    return (Pt(x: base.x + nx * wave, y: base.y + ny * wave), tan)
}

func buildVesselNetwork() -> [VesselSpline] {
    // Primary arteries gracefully frame the screen edges & corners (leaving the
    // center focal stage unobstructed for crisp typography & UI clarity), with
    // true biological bifurcations sprouting seamlessly from parent trunks.
    let topArtery = VesselSpline(
        p0: Pt(x: -80, y: 190), p1: Pt(x: 420, y: 55),
        p2: Pt(x: 1320, y: 235), p3: Pt(x: 2010, y: 120),
        width: 11.5, depth: 1.0, growStart: 0.0, growDur: 2.1, phase: 0.0
    )
    let botArtery = VesselSpline(
        p0: Pt(x: -90, y: 905), p1: Pt(x: 540, y: 1030),
        p2: Pt(x: 1380, y: 840), p3: Pt(x: 2010, y: 945),
        width: 12.0, depth: 1.0, growStart: 0.15, growDur: 2.2, phase: 1.2
    )
    let leftCarotid = VesselSpline(
        p0: Pt(x: -50, y: 740), p1: Pt(x: 210, y: 600),
        p2: Pt(x: 260, y: 310), p3: Pt(x: 40, y: -60),
        width: 8.6, depth: 0.90, growStart: 0.35, growDur: 1.9, phase: 2.3
    )
    let rightCarotid = VesselSpline(
        p0: Pt(x: 1990, y: 260), p1: Pt(x: 1680, y: 420),
        p2: Pt(x: 1650, y: 720), p3: Pt(x: 1940, y: 1140),
        width: 8.8, depth: 0.90, growStart: 0.45, growDur: 2.0, phase: 0.7
    )

    // True organic bifurcations anchored directly onto points of parent trunks
    let fTop1 = evalCubic(topArtery, 0.24)
    let branchTop1 = VesselSpline(
        p0: fTop1, p1: Pt(x: fTop1.x + 240, y: fTop1.y - 65),
        p2: Pt(x: fTop1.x + 560, y: 45), p3: Pt(x: 1480, y: -50),
        width: 5.8, depth: 0.78, growStart: 0.65, growDur: 1.6, phase: 0.5
    )

    let fTop2 = evalCubic(topArtery, 0.62)
    let branchTop2 = VesselSpline(
        p0: fTop2, p1: Pt(x: fTop2.x + 210, y: fTop2.y + 75),
        p2: Pt(x: 1660, y: 315), p3: Pt(x: 1990, y: 440),
        width: 5.4, depth: 0.74, growStart: 1.10, growDur: 1.5, phase: 1.8
    )

    let fBot1 = evalCubic(botArtery, 0.28)
    let branchBot1 = VesselSpline(
        p0: fBot1, p1: Pt(x: fBot1.x + 260, y: fBot1.y - 80),
        p2: Pt(x: 1080, y: 1020), p3: Pt(x: 1580, y: 1140),
        width: 5.8, depth: 0.76, growStart: 0.85, growDur: 1.7, phase: 2.1
    )

    let fBot2 = evalCubic(botArtery, 0.68)
    let branchBot2 = VesselSpline(
        p0: fBot2, p1: Pt(x: fBot2.x + 170, y: fBot2.y - 110),
        p2: Pt(x: 1740, y: 690), p3: Pt(x: 2010, y: 620),
        width: 4.8, depth: 0.70, growStart: 1.25, growDur: 1.4, phase: 3.0
    )

    let fLeft1 = evalCubic(leftCarotid, 0.45)
    let branchLeft1 = VesselSpline(
        p0: fLeft1, p1: Pt(x: fLeft1.x + 170, y: fLeft1.y - 30),
        p2: Pt(x: 420, y: 355), p3: Pt(x: 590, y: 245),
        width: 4.2, depth: 0.65, growStart: 1.00, growDur: 1.4, phase: 1.4
    )

    let fLeft2 = evalCubic(leftCarotid, 0.22)
    let branchLeft2 = VesselSpline(
        p0: fLeft2, p1: Pt(x: fLeft2.x + 190, y: fLeft2.y + 85),
        p2: Pt(x: 410, y: 815), p3: Pt(x: 680, y: 865),
        width: 4.4, depth: 0.64, growStart: 0.90, growDur: 1.5, phase: 2.7
    )

    let fRight1 = evalCubic(rightCarotid, 0.42)
    let branchRight1 = VesselSpline(
        p0: fRight1, p1: Pt(x: fRight1.x - 190, y: fRight1.y + 30),
        p2: Pt(x: 1460, y: 620), p3: Pt(x: 1320, y: 760),
        width: 4.2, depth: 0.62, growStart: 1.20, growDur: 1.4, phase: 0.9
    )

    // Delicate tertiary capillaries & deep atmospheric vessels (soft depth)
    let fBTop1 = evalCubic(branchTop1, 0.50)
    let capTop = VesselSpline(
        p0: fBTop1, p1: Pt(x: fBTop1.x + 130, y: fBTop1.y + 85),
        p2: Pt(x: 1120, y: 240), p3: Pt(x: 1380, y: 215),
        width: 2.8, depth: 0.48, growStart: 1.45, growDur: 1.3, phase: 2.5
    )

    let fBBot1 = evalCubic(branchBot1, 0.42)
    let capBot = VesselSpline(
        p0: fBBot1, p1: Pt(x: fBBot1.x + 140, y: fBBot1.y - 95),
        p2: Pt(x: 1160, y: 810), p3: Pt(x: 1390, y: 850),
        width: 2.8, depth: 0.48, growStart: 1.55, growDur: 1.3, phase: 0.3
    )

    let deepUpper = VesselSpline(
        p0: Pt(x: -60, y: 360), p1: Pt(x: 420, y: 240),
        p2: Pt(x: 1480, y: 290), p3: Pt(x: 1990, y: 340),
        width: 3.2, depth: 0.36, growStart: 0.30, growDur: 2.4, phase: 1.7
    )
    let deepLower = VesselSpline(
        p0: Pt(x: -60, y: 760), p1: Pt(x: 460, y: 860),
        p2: Pt(x: 1460, y: 790), p3: Pt(x: 1990, y: 730),
        width: 3.2, depth: 0.36, growStart: 0.40, growDur: 2.4, phase: 2.9
    )

    return [
        deepUpper, deepLower,
        capTop, capBot,
        branchTop1, branchTop2, branchBot1, branchBot2, branchLeft1, branchLeft2, branchRight1,
        leftCarotid, rightCarotid, topArtery, botArtery,
    ]
}

func buildBloodCells(_ splines: [VesselSpline]) -> [BloodCell] {
    var cells: [BloodCell] = []
    var seed: UInt64 = 0xB100D_DE55E1
    func nextRand() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double((seed >> 33) & 0xFFFF_FFFF) / Double(0xFFFF_FFFF)
    }
    for (idx, sp) in splines.enumerated() {
        let count = sp.depth > 0.85 ? 28 : (sp.depth > 0.6 ? 16 : 10)
        for _ in 0..<count {
            cells.append(BloodCell(
                splineIdx: idx,
                offset: nextRand(),
                speed: 0.055 + nextRand() * 0.095,
                radius: (2.6 + nextRand() * 3.8) * (0.6 + 0.55 * sp.depth),
                jitterN: (nextRand() - 0.5) * sp.width * 0.72,
                brightness: 0.62 + nextRand() * 0.38
            ))
        }
    }
    return cells
}

func buildAmbientDroplets() -> [AmbientDroplet] {
    var drops: [AmbientDroplet] = []
    var seed: UInt64 = 0x5EED_B100D
    func nextRand() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double((seed >> 33) & 0xFFFF_FFFF) / Double(0xFFFF_FFFF)
    }
    for _ in 0..<55 {
        drops.append(AmbientDroplet(
            x: nextRand() * Double(W),
            y: nextRand() * Double(H),
            vx: 6.0 + nextRand() * 14.0,
            vy: -4.0 + nextRand() * 8.0,
            radius: 1.5 + nextRand() * 4.5,
            alpha: 0.08 + nextRand() * 0.22,
            phase: nextRand() * 6.28318
        ))
    }
    return drops
}

// Drawing helpers (top-left coordinate system!)
let deviceRGB = CGColorSpaceCreateDeviceRGB()

func rgba(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1.0) -> CGColor {
    let rc = CGFloat(min(1.0, max(0.0, r / 255.0)))
    let gc = CGFloat(min(1.0, max(0.0, g / 255.0)))
    let bc = CGFloat(min(1.0, max(0.0, b / 255.0)))
    let ac = CGFloat(min(1.0, max(0.0, a)))
    return CGColor(colorSpace: deviceRGB, components: [rc, gc, bc, ac])!
}

func loadFont(_ name: String, size: CGFloat, fallbackWeight: NSFont.Weight = .bold) -> CTFont {
    if let f = NSFont(name: name, size: size) {
        return f as CTFont
    }
    return NSFont.systemFont(ofSize: size, weight: fallbackWeight) as CTFont
}

let fontDisplayXL = loadFont("SFCompactDisplay-Black", size: 148, fallbackWeight: .black)
let fontDisplayLG = loadFont("SFCompactDisplay-Black", size: 96, fallbackWeight: .black)
let fontDisplayMD = loadFont("SFCompactDisplay-Bold", size: 58, fallbackWeight: .bold)
let fontDisplaySM = loadFont("SFCompactDisplay-Bold", size: 36, fallbackWeight: .bold)
let fontBodyLG    = loadFont("SFCompactDisplay-Medium", size: 28, fallbackWeight: .medium)
let fontBodyMD    = loadFont("SFCompactDisplay-Regular", size: 22, fallbackWeight: .regular)
let fontMonoLG    = loadFont("Menlo-Bold", size: 28, fallbackWeight: .bold)
let fontMonoMD    = loadFont("Menlo-Regular", size: 21, fallbackWeight: .regular)
let fontMonoSM    = loadFont("Menlo-Bold", size: 17, fallbackWeight: .bold)

enum TextAlign { case left, center, right }

func drawText(_ ctx: CGContext, _ text: String, x: Double, y: Double, font: CTFont, color: CGColor, align: TextAlign = .left, alpha: Double = 1.0) {
    if alpha <= 0.004 { return }
    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color,
    ]
    let astr = NSAttributedString(string: text, attributes: attrs)
    let line = CTLineCreateWithAttributedString(astr)
    let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
    var drawX = x
    if align == .center {
        drawX = x - Double(bounds.width) * 0.5
    } else if align == .right {
        drawX = x - Double(bounds.width)
    }
    ctx.textPosition = CGPoint(x: drawX, y: y)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func drawRoundedRect(_ ctx: CGContext, x: Double, y: Double, w: Double, h: Double, r: Double, fill: CGColor?, stroke: CGColor? = nil, lineWidth: Double = 1.0) {
    let rect = CGRect(x: x, y: y, width: w, height: h)
    let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    if let f = fill {
        ctx.addPath(path)
        ctx.setFillColor(f)
        ctx.fillPath()
    }
    if let s = stroke {
        ctx.addPath(path)
        ctx.setStrokeColor(s)
        ctx.setLineWidth(lineWidth)
        ctx.strokePath()
    }
}

func drawStampBadge(_ ctx: CGContext, _ text: String, cx: Double, y: Double, alpha: Double, redBg: Bool = true) {
    if alpha <= 0.004 { return }
    ctx.saveGState()
    ctx.setAlpha(alpha)
    let attrs: [NSAttributedString.Key: Any] = [.font: fontMonoSM]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    let tw = Double(CTLineGetBoundsWithOptions(line, .useOpticalBounds).width)
    let bw = tw + 38.0
    let bh = 34.0
    let fill = redBg ? rgba(230, 50, 68, 1.0) : rgba(26, 26, 26, 1.0)
    let stroke: CGColor? = redBg ? nil : rgba(44, 44, 44, 1.0)
    let fg = redBg ? rgba(10, 10, 10, 1.0) : rgba(245, 245, 245, 1.0)
    drawRoundedRect(ctx, x: cx - bw * 0.5, y: y, w: bw, h: bh, r: 3.0, fill: fill, stroke: stroke, lineWidth: 1.5)
    drawText(ctx, text, x: cx, y: y + 23.0, font: fontMonoSM, color: fg, align: .center, alpha: 1.0)
    ctx.restoreGState()
}

// Iconic Blood-Drop Vessel Emblem (gradient arterial drop + ribbed obsidian container core)
func drawBloodDropLogo(_ ctx: CGContext, cx: Double, cy: Double, scale: Double, pulse: Double, alpha: Double) {
    if alpha <= 0.004 { return }
    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.translateBy(x: cx, y: cy)
    let s = scale * (1.0 + pulse * 0.042)
    ctx.scaleBy(x: s, y: s)

    // Radial crimson heartbeat glow halo behind drop
    let glowColors = [rgba(230, 50, 68, 0.44 + pulse * 0.26), rgba(147, 0, 11, 0.16), rgba(9, 9, 9, 0.0)] as CFArray
    if let grad = CGGradient(colorsSpace: deviceRGB, colors: glowColors, locations: [0.0, 0.48, 1.0]) {
        ctx.drawRadialGradient(grad, startCenter: CGPoint(x: 0, y: 12), startRadius: 0, endCenter: CGPoint(x: 0, y: 12), endRadius: 175, options: [.drawsBeforeStartLocation])
    }

    // Teardrop silhouette
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 0, y: -66))
    path.addCurve(to: CGPoint(x: -49, y: 18), control1: CGPoint(x: -18, y: -33), control2: CGPoint(x: -49, y: -6))
    path.addArc(center: CGPoint(x: 0, y: 18), radius: 49, startAngle: .pi, endAngle: 0, clockwise: true)
    path.addCurve(to: CGPoint(x: 0, y: -66), control1: CGPoint(x: 49, y: -6), control2: CGPoint(x: 18, y: -33))
    path.closeSubpath()

    // Rich arterial-to-venous crimson gradient fill inside the drop
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let dropColors = [rgba(255, 68, 86, 1.0), rgba(226, 36, 56, 1.0), rgba(154, 12, 32, 1.0)] as CFArray
    if let dropGrad = CGGradient(colorsSpace: deviceRGB, colors: dropColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(dropGrad, start: CGPoint(x: -24, y: -62), end: CGPoint(x: 28, y: 68), options: [])
    }
    ctx.restoreGState()

    // Subtle bright crimson rim stroke
    ctx.addPath(path)
    ctx.setStrokeColor(rgba(255, 120, 134, 0.45))
    ctx.setLineWidth(1.8)
    ctx.strokePath()

    // Inner obsidian container / vessel core with 3 subtle crimson container ribs
    drawRoundedRect(ctx, x: -21, y: 5, w: 42, h: 28, r: 4.5, fill: rgba(10, 10, 10, 0.96), stroke: rgba(255, 136, 137, 0.25), lineWidth: 1.0)
    for rx in [-10.5, 0.0, 10.5] {
        drawRoundedRect(ctx, x: rx - 1.5, y: 10.5, w: 3.0, h: 17.0, r: 1.2, fill: rgba(230, 50, 68, 0.85))
    }

    // Specular crimson-glass glint along left shoulder
    let glint = CGMutablePath()
    glint.move(to: CGPoint(x: -27, y: -2))
    glint.addQuadCurve(to: CGPoint(x: -31, y: 28), control: CGPoint(x: -39, y: 14))
    ctx.addPath(glint)
    ctx.setStrokeColor(rgba(255, 195, 200, 0.58))
    ctx.setLineWidth(3.8)
    ctx.setLineCap(.round)
    ctx.strokePath()

    ctx.restoreGState()
}

// Render silk-smooth organic branching blood vessels & tangent-aligned flowing erythrocytes
func drawBloodVessels(_ ctx: CGContext, t: Double, pulse: Double, intensity: Double, splines: [VesselSpline], cells: [BloodCell], droplets: [AmbientDroplet]) {
    if intensity <= 0.005 { return }
    ctx.saveGState()

    // 0. Subtle deep crimson plasma droplets drifting in obsidian background
    for d in droplets {
        let px = (d.x + t * d.vx).truncatingRemainder(dividingBy: Double(W) + 40.0) - 20.0
        let py = (d.y + t * d.vy + sin(t * 1.2 + d.phase) * 14.0 + Double(H) + 40.0).truncatingRemainder(dividingBy: Double(H) + 40.0) - 20.0
        let a = d.alpha * intensity * (0.7 + 0.3 * pulse)
        ctx.setFillColor(rgba(220, 31, 58, a))
        ctx.fillEllipse(in: CGRect(x: px - d.radius, y: py - d.radius, width: d.radius * 2.0, height: d.radius * 2.0))
    }

    // 1. Draw each vessel spline with 4 smooth continuous passes:
    //    outer hemoglobin halo -> deep arterial wall -> vibrant pulsing lumen -> specular filament
    for sp in splines {
        let grow = easeOutCubic((t - sp.growStart) / sp.growDur)
        if grow <= 0.005 { continue }
        let segs = 72
        let maxSeg = max(2, Int(Double(segs) * grow))
        let wPulse = 1.0 + pulse * 0.20 * sp.depth

        let path = CGMutablePath()
        for i in 0...maxSeg {
            let u = Double(i) / Double(segs)
            let (p, _) = evalVesselPoint(sp, u, t)
            if i == 0 { path.move(to: CGPoint(x: p.x, y: p.y)) }
            else { path.addLine(to: CGPoint(x: p.x, y: p.y)) }
        }

        let baseAlpha = intensity * (0.28 + 0.68 * sp.depth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // Pass 1: Soft wide crimson hemoglobin aura
        ctx.addPath(path)
        ctx.setStrokeColor(rgba(180, 12, 34, baseAlpha * (0.18 + pulse * 0.14)))
        ctx.setLineWidth(sp.width * 3.6 * wPulse)
        ctx.strokePath()

        // Pass 2: Deep arterial vessel wall (#8C0A1D)
        ctx.addPath(path)
        ctx.setStrokeColor(rgba(142, 10, 29, baseAlpha * 0.80))
        ctx.setLineWidth(sp.width * 1.48 * wPulse)
        ctx.strokePath()

        // Pass 3: Pulsing oxygenated blood lumen (#E63244 -> #FF5A6E on systolic peak)
        let coreR = min(255.0, 224.0 + pulse * 31.0)
        let coreG = min(255.0, 32.0 + pulse * 44.0)
        let coreB = min(255.0, 58.0 + pulse * 34.0)
        ctx.addPath(path)
        ctx.setStrokeColor(rgba(coreR, coreG, coreB, baseAlpha * (0.74 + pulse * 0.24)))
        ctx.setLineWidth(max(1.2, sp.width * 0.62 * wPulse))
        ctx.strokePath()

        // Pass 4: Fine inner arterial highlight sheen on foreground trunks
        if sp.depth >= 0.72 {
            ctx.addPath(path)
            ctx.setStrokeColor(rgba(255, 165, 175, baseAlpha * (0.22 + pulse * 0.20)))
            ctx.setLineWidth(max(0.8, sp.width * 0.18 * wPulse))
            ctx.strokePath()
        }
    }

    // 2. Draw flowing tangent-aligned biconcave erythrocytes surging inside vessels
    for cell in cells {
        let sp = splines[cell.splineIdx]
        let grow = easeOutCubic((t - sp.growStart) / sp.growDur)
        if grow <= 0.05 { continue }
        // Systolic surge synced to 72 BPM heartbeat
        let surge = t * cell.speed + sin(t * 7.5398) * 0.007
        let u = (cell.offset + surge).truncatingRemainder(dividingBy: 1.0)
        if u > grow { continue }
        let (base, tan) = evalVesselPoint(sp, u, t)
        let nx = -tan.y
        let ny = tan.x
        let px = base.x + nx * cell.jitterN
        let py = base.y + ny * cell.jitterN
        let angle = atan2(tan.y, tan.x)

        let r = cell.radius * (1.0 + pulse * 0.16)
        let a = intensity * (0.35 + 0.65 * sp.depth) * cell.brightness

        ctx.saveGState()
        ctx.translateBy(x: px, y: py)
        ctx.rotate(by: angle)

        // Soft outer blood cell glow
        ctx.setFillColor(rgba(230, 50, 68, a * 0.34))
        ctx.fillEllipse(in: CGRect(x: -r * 2.1, y: -r * 1.6, width: r * 4.2, height: r * 3.2))

        // Biconcave crimson erythrocyte disc elongated along flow tangent
        ctx.setFillColor(rgba(255, 74, 92, a * 0.94))
        ctx.fillEllipse(in: CGRect(x: -r * 1.35, y: -r * 0.85, width: r * 2.7, height: r * 1.7))

        // Subtle recessed darker biconcave center dimple
        ctx.setFillColor(rgba(135, 10, 26, a * 0.65))
        ctx.fillEllipse(in: CGRect(x: -r * 0.65, y: -r * 0.40, width: r * 1.3, height: r * 0.8))

        // Crisp plasma specular edge glint
        ctx.setFillColor(rgba(255, 210, 214, a * 0.72))
        ctx.fillEllipse(in: CGRect(x: -r * 0.55, y: -r * 0.58, width: r * 0.9, height: r * 0.36))

        ctx.restoreGState()
    }

    ctx.restoreGState()
}

// Render subtle editorial grid & obsidian crimson heart vignette
func drawObsidianBackdrop(_ ctx: CGContext, t: Double, pulse: Double) {
    ctx.setFillColor(rgba(9, 9, 9, 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

    // Ambient crimson heart aura breathing from center
    let glowA = 0.085 + pulse * 0.075
    let colors = [rgba(220, 31, 58, glowA), rgba(90, 6, 18, glowA * 0.4), rgba(9, 9, 9, 0.0)] as CFArray
    if let grad = CGGradient(colorsSpace: deviceRGB, colors: colors, locations: [0.0, 0.45, 1.0]) {
        ctx.drawRadialGradient(grad, startCenter: CGPoint(x: Double(W) * 0.5, y: Double(H) * 0.5), startRadius: 0, endCenter: CGPoint(x: Double(W) * 0.5, y: Double(H) * 0.5), endRadius: 940, options: [.drawsBeforeStartLocation])
    }

    // Subtle editorial hairline grid (#23211e at low alpha)
    ctx.setStrokeColor(rgba(38, 35, 32, 0.34))
    ctx.setLineWidth(1.0)
    var x = 120.0
    while x < Double(W) {
        ctx.move(to: CGPoint(x: x, y: 0))
        ctx.addLine(to: CGPoint(x: x, y: Double(H)))
        x += 120.0
    }
    var y = 120.0
    while y < Double(H) {
        ctx.move(to: CGPoint(x: 0, y: y))
        ctx.addLine(to: CGPoint(x: Double(W), y: y))
        y += 120.0
    }
    ctx.strokePath()
}

// ============================================================================
// ACT 1 (0.0s - 4.0s): Awakening in Blood
// ============================================================================
func drawAct1(_ ctx: CGContext, t: Double, pulse: Double) {
    let aIn = smoothstep(0.6, 1.5, t)
    let aOut = 1.0 - smoothstep(3.4, 4.0, t)
    let a = aIn * aOut
    if a <= 0.004 { return }

    let slideY = (1.0 - easeOutCubic((t - 0.6) / 0.9)) * 28.0
    drawStampBadge(ctx, "BUILT IN BLOOD  ·  ZERO GC  ·  PURE NATIVE", cx: 960, y: 380 + slideY, alpha: a, redBg: true)
    drawText(ctx, "CONTAINERS REIMAGINED", x: 960, y: 520 + slideY, font: fontDisplayLG, color: rgba(245, 245, 245, 1.0), align: .center, alpha: a)
    drawText(ctx, "FROM THE KERNEL UP.  ZERO DAEMON.  NATIVE METAL.", x: 960, y: 585 + slideY, font: fontMonoLG, color: rgba(163, 163, 163, 1.0), align: .center, alpha: a * smoothstep(1.2, 2.0, t))
}

// ============================================================================
// ACT 2 (4.0s - 8.0s): Docker Was Too Heavy -> Arterial Crimson Slash
// ============================================================================
func drawAct2(_ ctx: CGContext, t: Double, pulse: Double) {
    let lt = t - 4.0
    let aIn = smoothstep(0.0, 0.5, lt)
    let aOut = 1.0 - smoothstep(3.4, 4.0, lt)
    let a = aIn * aOut
    if a <= 0.004 { return }

    drawStampBadge(ctx, "THE OLD STACK", cx: 960, y: 245, alpha: a, redBg: false)
    drawText(ctx, "DOCKER WAS TOO HEAVY.", x: 960, y: 385, font: fontDisplayLG, color: rgba(245, 245, 245, 1.0), align: .center, alpha: a)

    let pains = [
        ("5-HOP DAEMON", "docker -> dockerd -> containerd -> shim -> runc"),
        ("1.5 GB DESKTOP", "Heavy Electron shell + idle GB Linux VM"),
        ("SLOW GZIP LAYERS", "Sequential tarballs & redundant rebuilds"),
    ]
    let slash = easeOutExpo((lt - 1.6) / 0.7)

    for (i, item) in pains.enumerated() {
        let rowA = a * smoothstep(0.2 + Double(i) * 0.22, 0.65 + Double(i) * 0.22, lt)
        let ry = 460.0 + Double(i) * 98.0
        drawRoundedRect(ctx, x: 460, y: ry, w: 1000, h: 74, r: 4.0, fill: rgba(18, 17, 16, 0.92 * rowA), stroke: rgba(44, 44, 44, rowA), lineWidth: 1.5)
        drawText(ctx, item.0, x: 500, y: ry + 46, font: fontMonoLG, color: rgba(255, 136, 137, rowA), align: .left)
        drawText(ctx, item.1, x: 850, y: ry + 45, font: fontBodyMD, color: rgba(163, 163, 163, rowA), align: .left)
    }

    // Crimson arterial slash cutting across the old stack
    if slash > 0.01 {
        let x0 = 420.0
        let x1 = 420.0 + 1080.0 * slash
        let y0 = 740.0
        let y1 = 740.0 - 290.0 * slash
        ctx.saveGState()
        ctx.setAlpha(a)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: x0, y: y0))
        ctx.addLine(to: CGPoint(x: x1, y: y1))
        ctx.setStrokeColor(rgba(230, 50, 68, 0.36))
        ctx.setLineWidth(24.0)
        ctx.strokePath()
        ctx.move(to: CGPoint(x: x0, y: y0))
        ctx.addLine(to: CGPoint(x: x1, y: y1))
        ctx.setStrokeColor(rgba(230, 50, 68, 1.0))
        ctx.setLineWidth(7.0)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

// ============================================================================
// ACT 3 (8.0s - 12.5s): Introducing VESSEL
// ============================================================================
func drawAct3(_ ctx: CGContext, t: Double, pulse: Double) {
    let lt = t - 8.0
    let aIn = smoothstep(0.0, 0.65, lt)
    let aOut = 1.0 - smoothstep(3.8, 4.5, lt)
    let a = aIn * aOut
    if a <= 0.004 { return }

    let pop = 0.72 + 0.28 * easeOutExpo(lt / 0.85)
    drawBloodDropLogo(ctx, cx: 960, cy: 365, scale: 1.58 * pop, pulse: pulse, alpha: a)

    let slideY = (1.0 - easeOutCubic((lt - 0.25) / 0.7)) * 32.0
    drawText(ctx, "VESSEL", x: 960, y: 615 + slideY, font: fontDisplayXL, color: rgba(245, 245, 245, 1.0), align: .center, alpha: a)

    let ruleW = 540.0 * easeOutExpo((lt - 0.45) / 0.7)
    drawRoundedRect(ctx, x: 960 - ruleW * 0.5, y: 650, w: ruleW, h: 4.0, r: 2.0, fill: rgba(230, 50, 68, a))

    drawStampBadge(ctx, "2.2 MiB CLI + TUI   ·   2.2 MiB NATIVE GUI   ·   100% BLOOD", cx: 960, y: 685, alpha: a * smoothstep(0.7, 1.3, lt), redBg: true)
    drawText(ctx, "OCI Container Engine, Build DAG, Compose & Micro-VM", x: 960, y: 775, font: fontBodyLG, color: rgba(227, 225, 221, 1.0), align: .center, alpha: a * smoothstep(1.0, 1.7, lt))
}

// ============================================================================
// ACT 4 (12.5s - 17.5s): Real Measured Benchmarks (blood-lang.org Crimson Bars)
// ============================================================================
func drawAct4(_ ctx: CGContext, t: Double, pulse: Double) {
    let lt = t - 12.5
    let aIn = smoothstep(0.0, 0.5, lt)
    let aOut = 1.0 - smoothstep(4.3, 5.0, lt)
    let a = aIn * aOut
    if a <= 0.004 { return }

    drawStampBadge(ctx, "MEASURED ON APPLE SILICON  ·  LLVM -O3 RELEASE", cx: 960, y: 120, alpha: a, redBg: true)
    drawText(ctx, "STUPIDLY FAST BY DESIGN.", x: 960, y: 245, font: fontDisplayLG, color: rgba(245, 245, 245, 1.0), align: .center, alpha: a)

    let cards: [(String, String, String, Double, String)] = [
        ("1,061× FASTER", "Warm Rebuild (199.4 MiB / 1,028 files)", "7.4 ms vs 7,853 ms", 0.06, "STAT-INDEXED BLAKE3"),
        ("20.3× SMALLER", "Express / PG Backend (Zstd + Squash)", "464 KiB vs 9.2 MiB", 0.08, "1 LAYER VS 3 LAYERS"),
        ("298× FASTER", "Direct Non-Fsync Rootfs Unpack", "37.8 ms vs 11,252 ms", 0.07, "288 MiB/s PEAK"),
        ("698× SMALLER UI", "Native Metal Desktop App vs Electron", "2.2 MiB vs 1.5 GB", 0.05, "BLOOD PKG/UI"),
    ]

    for (i, c) in cards.enumerated() {
        let col = i % 2
        let row = i / 2
        let cx = 200.0 + Double(col) * 780.0
        let cy = 320.0 + Double(row) * 310.0
        let cw = 740.0
        let ch = 270.0
        let delay = Double(i) * 0.22
        let cA = a * smoothstep(delay, delay + 0.45, lt)
        let barP = easeOutExpo((lt - delay - 0.15) / 0.95)
        let rise = (1.0 - easeOutCubic((lt - delay) / 0.5)) * 22.0

        drawRoundedRect(ctx, x: cx, y: cy + rise, w: cw, h: ch, r: 6.0, fill: rgba(14, 14, 14, 0.94 * cA), stroke: rgba(44, 44, 44, cA), lineWidth: 1.5)
        drawRoundedRect(ctx, x: cx, y: cy + rise, w: 4.0, h: ch, r: 2.0, fill: rgba(230, 50, 68, cA))

        drawText(ctx, c.4, x: cx + 32, y: cy + rise + 40, font: fontMonoSM, color: rgba(255, 136, 137, cA), align: .left)
        drawText(ctx, c.0, x: cx + 32, y: cy + rise + 104, font: fontDisplayMD, color: rgba(245, 245, 245, cA), align: .left)
        drawText(ctx, c.1, x: cx + 32, y: cy + rise + 144, font: fontBodyMD, color: rgba(163, 163, 163, cA), align: .left)

        let maxW = cw - 64.0
        let vW = max(42.0, maxW * c.3 * 3.2 * barP)
        drawRoundedRect(ctx, x: cx + 32, y: cy + rise + 172, w: vW, h: 16.0, r: 2.0, fill: rgba(230, 50, 68, cA))
        drawText(ctx, "VESSEL  " + c.2, x: cx + 44 + vW, y: cy + rise + 186, font: fontMonoSM, color: rgba(245, 245, 245, cA), align: .left)

        drawRoundedRect(ctx, x: cx + 32, y: cy + rise + 206, w: maxW * barP, h: 14.0, r: 2.0, fill: rgba(50, 50, 50, cA))
        drawText(ctx, "CLASSIC DOCKER BASELINE", x: cx + 32, y: cy + rise + 244, font: fontMonoSM, color: rgba(115, 115, 115, cA), align: .left)
    }
}

// ============================================================================
// ACT 5 (17.5s - 21.5s): Native Vessel Desktop GUI + Vesselfile Showcase
// ============================================================================
func drawAct5(_ ctx: CGContext, t: Double, pulse: Double) {
    let lt = t - 17.5
    let aIn = smoothstep(0.0, 0.55, lt)
    let aOut = 1.0 - smoothstep(3.3, 4.0, lt)
    let a = aIn * aOut
    if a <= 0.004 { return }

    let rise = (1.0 - easeOutCubic(lt / 0.7)) * 34.0
    drawText(ctx, "VESSEL DESKTOP  ·  VESSELFILE", x: 960, y: 122 + rise, font: fontDisplayMD, color: rgba(245, 245, 245, 1.0), align: .center, alpha: a)
    drawText(ctx, "Native GPU desktop app + drop-in Dockerfile & Compose compatibility", x: 960, y: 164 + rise, font: fontBodyMD, color: rgba(163, 163, 163, 1.0), align: .center, alpha: a)

    // Left: Crisp 3-Pane Vessel Desktop Window Mockup
    let wx = 130.0
    let wy = 215.0 + rise
    let ww = 1040.0
    let wh = 710.0

    drawRoundedRect(ctx, x: wx, y: wy, w: ww, h: wh, r: 10.0, fill: rgba(19, 19, 19, 0.96 * a), stroke: rgba(56, 53, 49, a), lineWidth: 2.0)
    drawRoundedRect(ctx, x: wx + 18, y: wy + 16, w: 11, h: 11, r: 5.5, fill: rgba(230, 50, 68, a))
    drawRoundedRect(ctx, x: wx + 36, y: wy + 16, w: 11, h: 11, r: 5.5, fill: rgba(70, 70, 70, a))
    drawRoundedRect(ctx, x: wx + 54, y: wy + 16, w: 11, h: 11, r: 5.5, fill: rgba(70, 70, 70, a))
    drawText(ctx, "Vessel — Containers & Compose Overview", x: wx + ww * 0.5, y: wy + 27, font: fontMonoSM, color: rgba(163, 163, 163, a), align: .center)
    drawRoundedRect(ctx, x: wx, y: wy + 42, w: ww, h: 1.5, r: 0, fill: rgba(44, 44, 44, a))

    // Left navigation rail
    drawRoundedRect(ctx, x: wx + 1, y: wy + 44, w: 196, h: wh - 45, r: 0, fill: rgba(14, 14, 14, a))
    drawRoundedRect(ctx, x: wx + 197, y: wy + 44, w: 1.5, h: wh - 45, r: 0, fill: rgba(44, 44, 44, a))
    drawText(ctx, "VESSEL", x: wx + 24, y: wy + 86, font: fontDisplaySM, color: rgba(230, 50, 68, a), align: .left)
    drawRoundedRect(ctx, x: wx + 14, y: wy + 112, w: 170, h: 38, r: 3.0, fill: rgba(38, 22, 24, a))
    drawRoundedRect(ctx, x: wx + 14, y: wy + 112, w: 3, h: 38, r: 1.0, fill: rgba(230, 50, 68, a))
    drawText(ctx, "Containers   6", x: wx + 28, y: wy + 137, font: fontMonoSM, color: rgba(245, 245, 245, a), align: .left)
    drawText(ctx, "Logs & shell", x: wx + 28, y: wy + 180, font: fontMonoSM, color: rgba(163, 163, 163, a), align: .left)
    drawText(ctx, "Images & disk", x: wx + 28, y: wy + 216, font: fontMonoSM, color: rgba(163, 163, 163, a), align: .left)
    drawText(ctx, "Engine & limits", x: wx + 28, y: wy + 252, font: fontMonoSM, color: rgba(163, 163, 163, a), align: .left)
    drawText(ctx, "Benchmarks", x: wx + 28, y: wy + 288, font: fontMonoSM, color: rgba(163, 163, 163, a), align: .left)

    // Middle compose stack card
    let mx = wx + 218
    let my = wy + 68
    drawText(ctx, "CONTAINERS & COMPOSE STACKS", x: mx, y: my + 24, font: fontMonoMD, color: rgba(245, 245, 245, a), align: .left)
    drawRoundedRect(ctx, x: mx, y: my + 48, w: 480, h: 310, r: 4.0, fill: rgba(14, 14, 14, a), stroke: rgba(44, 44, 44, a))
    drawRoundedRect(ctx, x: mx, y: my + 48, w: 480, h: 48, r: 0, fill: rgba(26, 26, 26, a))
    drawText(ctx, "acme-api-stack", x: mx + 16, y: my + 78, font: fontMonoMD, color: rgba(245, 245, 245, a), align: .left)
    drawRoundedRect(ctx, x: mx + 225, y: my + 60, w: 120, h: 24, r: 2.0, fill: rgba(230, 50, 68, a))
    drawText(ctx, "3/3 HEALTHY", x: mx + 285, y: my + 77, font: fontMonoSM, color: rgba(10, 10, 10, a), align: .center)

    let mockRows = [
        ("api-gateway", ":3000", "1.8%  248 MB", true),
        ("postgres-16", ":5432", "0.9%  312 MB", false),
        ("redis-cache", ":6379", "0.2%   48 MB", false),
    ]
    for (ri, r) in mockRows.enumerated() {
        let ry = my + 106 + Double(ri) * 76.0
        if r.3 {
            drawRoundedRect(ctx, x: mx + 1, y: ry, w: 478, h: 72, r: 0, fill: rgba(38, 22, 24, a))
            drawRoundedRect(ctx, x: mx + 1, y: ry, w: 3, h: 72, r: 0, fill: rgba(230, 50, 68, a))
        }
        drawRoundedRect(ctx, x: mx + 16, y: ry + 30, w: 10, h: 10, r: 5.0, fill: rgba(34, 197, 94, a))
        drawText(ctx, r.0, x: mx + 36, y: ry + 41, font: fontMonoMD, color: rgba(245, 245, 245, a), align: .left)
        drawText(ctx, r.1, x: mx + 225, y: ry + 41, font: fontMonoSM, color: rgba(255, 136, 137, a), align: .left)
        drawText(ctx, r.2, x: mx + 320, y: ry + 41, font: fontMonoSM, color: rgba(163, 163, 163, a), align: .left)
    }

    // Right inspector drawer with live crimson telemetry sparkline
    let ix = wx + 722
    drawRoundedRect(ctx, x: ix - 12, y: wy + 44, w: 1.5, h: wh - 45, r: 0, fill: rgba(44, 44, 44, a))
    drawText(ctx, "api-gateway", x: ix + 8, y: my + 24, font: fontMonoMD, color: rgba(245, 245, 245, a), align: .left)
    drawText(ctx, "OVERVIEW    LIVE LOGS    ENV", x: ix + 8, y: my + 62, font: fontMonoSM, color: rgba(163, 163, 163, a), align: .left)
    drawRoundedRect(ctx, x: ix + 8, y: my + 72, w: 86, h: 2.5, r: 1.0, fill: rgba(230, 50, 68, a))
    drawRoundedRect(ctx, x: ix + 8, y: my + 92, w: 295, h: 155, r: 4.0, fill: rgba(26, 26, 26, a), stroke: rgba(44, 44, 44, a))
    drawText(ctx, "Resource telemetry", x: ix + 22, y: my + 120, font: fontMonoSM, color: rgba(245, 245, 245, a), align: .left)

    ctx.saveGState()
    ctx.setAlpha(a)
    let spPath = CGMutablePath()
    for si in 0..<12 {
        let px = ix + 22.0 + Double(si) * 24.0
        let py = my + 178.0 + sin(Double(si) * 0.9 - t * 4.5) * 16.0 - pulse * 10.0
        if si == 0 { spPath.move(to: CGPoint(x: px, y: py)) }
        else { spPath.addLine(to: CGPoint(x: px, y: py)) }
    }
    ctx.addPath(spPath)
    ctx.setStrokeColor(rgba(230, 50, 68, 1.0))
    ctx.setLineWidth(2.6)
    ctx.strokePath()
    ctx.restoreGState()

    drawText(ctx, "INFO  Listening on :3000", x: ix + 14, y: my + 292, font: fontMonoSM, color: rgba(34, 197, 94, a), align: .left)
    drawText(ctx, "INFO  Connected postgres-16", x: ix + 14, y: my + 322, font: fontMonoSM, color: rgba(34, 197, 94, a), align: .left)
    drawText(ctx, "WARN  Slow query 142ms", x: ix + 14, y: my + 352, font: fontMonoSM, color: rgba(255, 136, 137, a), align: .left)

    // Right: Vesselfile Editorial Code Sheet
    let vx = 1210.0
    let vy = 215.0 + rise
    let vw = 580.0
    let vh = 710.0
    drawRoundedRect(ctx, x: vx, y: vy, w: vw, h: vh, r: 8.0, fill: rgba(12, 12, 12, 0.96 * a), stroke: rgba(44, 44, 44, a), lineWidth: 1.5)
    drawRoundedRect(ctx, x: vx, y: vy, w: vw, h: 44, r: 0, fill: rgba(20, 20, 20, a))
    drawText(ctx, "Vesselfile", x: vx + 20, y: vy + 28, font: fontMonoMD, color: rgba(230, 50, 68, a), align: .left)
    drawText(ctx, "ZSTD · SQUASH · LIMITS", x: vx + vw - 20, y: vy + 28, font: fontMonoSM, color: rgba(163, 163, 163, a), align: .right)

    let codeLines: [(String, CGColor)] = [
        ("vessel \"1\"", rgba(230, 50, 68, a)),
        ("compress zstd", rgba(255, 136, 137, a)),
        ("squash true", rgba(255, 136, 137, a)),
        ("isolate vm", rgba(255, 136, 137, a)),
        ("limits memory=256m cpu=1.0", rgba(34, 197, 94, a)),
        ("", rgba(245, 245, 245, a)),
        ("stage builder {", rgba(245, 245, 245, a)),
        ("  from \"node:22-alpine\"", rgba(227, 225, 221, a)),
        ("  cache \"/pnpm/store\"", rgba(255, 136, 137, a)),
        ("  copy \".\" \"/app\"", rgba(227, 225, 221, a)),
        ("  run \"pnpm build\"", rgba(227, 225, 221, a)),
        ("}", rgba(245, 245, 245, a)),
        ("", rgba(245, 245, 245, a)),
        ("stage runner {", rgba(245, 245, 245, a)),
        ("  from \"scratch\"", rgba(227, 225, 221, a)),
        ("  copy --from=builder \"/app\"", rgba(227, 225, 221, a)),
        ("  user \"65532:65532\"", rgba(34, 197, 94, a)),
        ("  cmd [\"/app/server\"]", rgba(227, 225, 221, a)),
        ("}", rgba(245, 245, 245, a)),
    ]
    for (ci, cl) in codeLines.enumerated() {
        let lineA = smoothstep(0.15 + Double(ci) * 0.06, 0.35 + Double(ci) * 0.06, lt)
        drawText(ctx, cl.0, x: vx + 26, y: vy + 82 + Double(ci) * 31.0, font: fontMonoMD, color: cl.1, align: .left, alpha: lineA)
    }
}

// ============================================================================
// ACT 6 (21.5s - 25.0s): Finale Lockup & Terminal CTA
// ============================================================================
func drawAct6(_ ctx: CGContext, t: Double, pulse: Double) {
    let lt = t - 21.5
    let aIn = smoothstep(0.0, 0.6, lt)
    let aOut = 1.0 - smoothstep(2.9, 3.5, lt)
    let a = aIn * aOut
    if a <= 0.004 { return }

    drawBloodDropLogo(ctx, cx: 960, cy: 335, scale: 1.74, pulse: pulse, alpha: a)
    drawText(ctx, "VESSEL", x: 960, y: 585, font: fontDisplayXL, color: rgba(245, 245, 245, 1.0), align: .center, alpha: a)
    drawStampBadge(ctx, "OPEN SOURCE  ·  WRITTEN IN BLOOD  ·  v0.2", cx: 960, y: 632, alpha: a, redBg: true)

    // Terminal install / run command bar with generous horizontal breathing room
    let cmdA = a * smoothstep(0.45, 1.0, lt)
    drawRoundedRect(ctx, x: 430, y: 710, w: 1060, h: 68, r: 5.0, fill: rgba(14, 14, 14, 0.94 * cmdA), stroke: rgba(230, 50, 68, 0.72 * cmdA), lineWidth: 1.5)
    drawText(ctx, "$  blood build vessel.main -o ./vessel  &&  ./vessel gui", x: 960, y: 753, font: fontMonoLG, color: rgba(245, 245, 245, cmdA), align: .center)
}

// ============================================================================
// CINEMATIC HEARTBEAT + DARK OBSIDIAN SYNTH SOUNDTRACK GENERATOR (48kHz Stereo WAV)
// ============================================================================
func generateSoundtrack(toPath path: String) {
    let sampleRate = 48000
    let totalSamples = Int(DURATION * Double(sampleRate))
    var pcm = Data(capacity: 44 + totalSamples * 4)

    func putU32(_ v: UInt32) {
        var le = v.littleEndian
        pcm.append(Data(bytes: &le, count: 4))
    }
    func putU16(_ v: UInt16) {
        var le = v.littleEndian
        pcm.append(Data(bytes: &le, count: 2))
    }
    pcm.append("RIFF".data(using: .ascii)!)
    putU32(UInt32(36 + totalSamples * 4))
    pcm.append("WAVEfmt ".data(using: .ascii)!)
    putU32(16)
    putU16(1) // PCM
    putU16(2) // Stereo
    putU32(UInt32(sampleRate))
    putU32(UInt32(sampleRate * 4))
    putU16(4)
    putU16(16)
    pcm.append("data".data(using: .ascii)!)
    putU32(UInt32(totalSamples * 4))

    var noiseSeed: UInt64 = 0x123456789ABCDEF
    let period = 0.833333

    var samples = [Int16](repeating: 0, count: totalSamples * 2)
    for i in 0..<totalSamples {
        let t = Double(i) / Double(sampleRate)
        let ph = t.truncatingRemainder(dividingBy: period)

        // 1. Deep organic lub-DUB heartbeat thump
        let lubEnv = exp(-ph * 26.0) * (ph < 0.18 ? 1.0 : 0.0)
        let lubFreq = 44.0 + 48.0 * exp(-ph * 32.0)
        let lub = sin(2.0 * .pi * lubFreq * ph) * lubEnv * 0.48

        let ph2 = max(0.0, ph - 0.18)
        let dubEnv = (ph >= 0.18 && ph < 0.45) ? exp(-ph2 * 18.0) : 0.0
        let dubFreq = 36.0 + 42.0 * exp(-ph2 * 24.0)
        let dub = sin(2.0 * .pi * dubFreq * ph2) * dubEnv * 0.62

        // 2. Dark obsidian ambient bass drone (D minor chord harmonics)
        let swell = 0.55 + 0.45 * sin(t * 0.42)
        let droneL = (sin(2.0 * .pi * 36.71 * t) * 0.22 +
                      sin(2.0 * .pi * 55.00 * t + 0.3) * 0.14 +
                      sin(2.0 * .pi * 73.42 * t) * 0.09 +
                      sin(2.0 * .pi * 110.0 * t) * 0.05 * swell) * 0.55
        let droneR = (sin(2.0 * .pi * 36.71 * t + 0.15) * 0.22 +
                      sin(2.0 * .pi * 55.08 * t) * 0.14 +
                      sin(2.0 * .pi * 87.31 * t) * 0.07 * swell +
                      sin(2.0 * .pi * 110.2 * t) * 0.05 * swell) * 0.55

        // 3. Arterial blood-flow pulse shimmer
        noiseSeed = noiseSeed &* 6364136223846793005 &+ 1
        let white = (Double((noiseSeed >> 33) & 0xFFFF) / 32768.0) - 1.0
        let whoosh = white * 0.026 * (0.2 + heartbeatPulse(t))

        // 4. Act transition sub-bass impact hits
        var impact = 0.0
        for hitT in [5.6, 8.0, 12.5, 17.5, 21.5] {
            let dt = t - hitT
            if dt >= 0.0 && dt < 1.1 {
                let f = 28.0 + 95.0 * exp(-dt * 12.0)
                impact += sin(2.0 * .pi * f * dt) * exp(-dt * 4.2) * 0.45
            }
        }

        let masterEnv = smoothstep(0.0, 0.8, t) * (1.0 - smoothstep(DURATION - 1.6, DURATION, t))
        let l = tanh((lub + dub + droneL + whoosh + impact) * masterEnv)
        let r = tanh((lub + dub + droneR + whoosh + impact) * masterEnv)

        samples[i * 2]     = Int16(max(-32767.0, min(32767.0, l * 30000.0)))
        samples[i * 2 + 1] = Int16(max(-32767.0, min(32767.0, r * 30000.0)))
    }

    samples.withUnsafeBufferPointer { buf in
        pcm.append(UnsafeBufferPointer(start: UnsafeRawPointer(buf.baseAddress!).assumingMemoryBound(to: UInt8.self), count: buf.count * 2))
    }
    try! pcm.write(to: URL(fileURLWithPath: path))
}

// ============================================================================
// WORKER MODE: Renders [startFrame, endFrame) single-threaded -> clean H.264 clip
// ============================================================================
func runWorker(startFrame: Int, endFrame: Int, outClip: String, previewDir: String) {
    let splines = buildVesselNetwork()
    let cells = buildBloodCells(splines)
    let droplets = buildAmbientDroplets()
    let previewFrames: Set<Int> = [150, 360, 620, 900, 1170, 1380]

    let bytesPerFrame = W * H * 4
    let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: bytesPerFrame, alignment: 64)
    defer { rawPtr.deallocate() }

    let ff = Process()
    ff.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
    ff.arguments = [
        "-nostdin", "-y", "-v", "error",
        "-f", "rawvideo",
        "-pix_fmt", "bgra",
        "-s", "\(W)x\(H)",
        "-r", "\(FPS)",
        "-i", "pipe:0",
        "-c:v", "libx264",
        "-preset", "medium",
        "-crf", "20",
        "-g", "250",
        "-keyint_min", "250",
        "-sc_threshold", "0",
        "-pix_fmt", "yuv420p",
        outClip
    ]
    let pipe = Pipe()
    ff.standardInput = pipe
    try! ff.run()

    guard let ctx = CGContext(
        data: rawPtr,
        width: W,
        height: H,
        bitsPerComponent: 8,
        bytesPerRow: W * 4,
        space: deviceRGB,
        bitmapInfo: bitmapInfo
    ) else {
        fputs("Failed to create CGContext\n", stderr)
        exit(1)
    }
    ctx.translateBy(x: 0, y: CGFloat(H))
    ctx.scaleBy(x: 1.0, y: -1.0)

    for frame in startFrame..<endFrame {
        let t = Double(frame) / Double(FPS)
        let pulse = heartbeatPulse(t)

        drawObsidianBackdrop(ctx, t: t, pulse: pulse)
        let vesselIntensity: Double = (t >= 12.5 && t < 21.5) ? 0.56 : 0.98
        drawBloodVessels(ctx, t: t, pulse: pulse, intensity: vesselIntensity, splines: splines, cells: cells, droplets: droplets)

        if t < 4.2 { drawAct1(ctx, t: t, pulse: pulse) }
        if t >= 3.8 && t < 8.2 { drawAct2(ctx, t: t, pulse: pulse) }
        if t >= 7.8 && t < 12.7 { drawAct3(ctx, t: t, pulse: pulse) }
        if t >= 12.3 && t < 17.7 { drawAct4(ctx, t: t, pulse: pulse) }
        if t >= 17.3 && t < 21.7 { drawAct5(ctx, t: t, pulse: pulse) }
        if t >= 21.3 { drawAct6(ctx, t: t, pulse: pulse) }

        if previewFrames.contains(frame), let img = ctx.makeImage() {
            let rep = NSBitmapImageRep(cgImage: img)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: "\(previewDir)/frame_\(frame).png"))
            }
        }

        pipe.fileHandleForWriting.write(Data(bytesNoCopy: rawPtr, count: bytesPerFrame, deallocator: .none))
    }

    pipe.fileHandleForWriting.closeFile()
    ff.waitUntilExit()
    if ff.terminationStatus != 0 { exit(ff.terminationStatus) }
}

// ============================================================================
// MAIN COORDINATOR: Spawns 6 isolated worker processes + muxes soundtrack
// ============================================================================
let args = CommandLine.arguments
if args.count >= 6 && args[1] == "--worker" {
    let s = Int(args[2])!
    let e = Int(args[3])!
    runWorker(startFrame: s, endFrame: e, outClip: args[4], previewDir: args[5])
    exit(0)
}

let outVideo = args.count > 1 ? args[1] : "media/vessel-launch.mp4"
let workDir = "/tmp/vessel-launch-work"
let previewDir = "/tmp/vessel-launch-previews"
let outAudio = "\(workDir)/soundtrack.wav"
try? FileManager.default.createDirectory(atPath: (outVideo as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
try? FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true)
try? FileManager.default.createDirectory(atPath: previewDir, withIntermediateDirectories: true)

fputs("Generating 48kHz stereo heartbeat & obsidian synth soundtrack...\n", stderr)
generateSoundtrack(toPath: outAudio)

let numWorkers = 6
let sliceFrames = TOTAL_FRAMES / numWorkers // 250 frames each -> exact GOP boundary!
let selfExec = args[0]
var workers: [Process] = []
var clipPaths: [String] = []

fputs("Rendering \(TOTAL_FRAMES) frames (1920x1080 @ 60fps) across \(numWorkers) isolated processes...\n", stderr)
for i in 0..<numWorkers {
    let s = i * sliceFrames
    let e = (i == numWorkers - 1) ? TOTAL_FRAMES : (i + 1) * sliceFrames
    let clip = "\(workDir)/part_\(i).mp4"
    clipPaths.append(clip)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: selfExec)
    p.arguments = ["--worker", "\(s)", "\(e)", clip, previewDir]
    try! p.run()
    workers.append(p)
}

for (i, p) in workers.enumerated() {
    p.waitUntilExit()
    if p.terminationStatus != 0 {
        fputs("Worker \(i) failed with status \(p.terminationStatus)\n", stderr)
        exit(1)
    }
}

let listPath = "\(workDir)/concat.txt"
let listContent = clipPaths.map { "file '\($0)'" }.joined(separator: "\n") + "\n"
try! listContent.write(toFile: listPath, atomically: true, encoding: .utf8)

fputs("Concatenating slices and muxing stereo AAC soundtrack -> \(outVideo)...\n", stderr)
let mux = Process()
mux.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
mux.arguments = [
    "-nostdin", "-y", "-v", "error",
    "-f", "concat", "-safe", "0", "-i", listPath,
    "-i", outAudio,
    "-c:v", "copy",
    "-c:a", "aac", "-b:a", "192k",
    "-movflags", "+faststart",
    "-shortest",
    outVideo
]
try! mux.run()
mux.waitUntilExit()

try? FileManager.default.removeItem(atPath: workDir)

if mux.terminationStatus == 0 {
    fputs("DONE -> \(outVideo)\n", stderr)
} else {
    fputs("ffmpeg mux exited with status \(mux.terminationStatus)\n", stderr)
    exit(1)
}
