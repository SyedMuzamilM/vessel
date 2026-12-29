import Foundation
import CoreGraphics
import CoreText
import AppKit

// ============================================================================
// VESSEL LAUNCH VIDEO RENDERER v2 — 1920x1080 @ 60fps (25.0s = 1500 frames)
// Aesthetic: blood-lang.org Obsidian (#090909) + Blood Crimson (#E63244/#DC1F3A)
// Visuals:   3D-shaded tapered branching arteries/capillaries, tangent-aligned
//            biconcave red blood cells, heartbeat shockwave rings, animated
//            benchmark counters, full 3-pane Vessel Desktop GUI + live-scanned
//            Vesselfile, micro-camera shake on arterial slash, film vignette.
// Audio:     48kHz stereo mastered trailer score phase-locked to 72/144 BPM:
//            filtered vascular heartbeat, detuned warm brassy supersaw swells,
//            kinetic 144 BPM D-minor pulse arp, bespoke synced SFX (riser,
//            arterial slash, hero sub-drop, telemetry pings, keystrokes),
//            stereo Schroeder cathedral reverb & soft analog bus limiter.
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
    let widthStart: Double
    let widthEnd: Double
    let depth: Double      // 0.30 (far capillary) .. 1.0 (foreground main artery)
    let growStart: Double
    let growDur: Double
    let phase: Double
}

struct BloodCell {
    let splineIdx: Int
    let offset: Double
    let speed: Double
    let radius: Double
    let jitterRatio: Double
    let brightness: Double
    let wobblePhase: Double
}

struct AmbientDroplet {
    let x: Double
    let y: Double
    let vx: Double
    let vy: Double
    let radius: Double
    let alpha: Double
    let phase: Double
    let depth: Double
}

// ============================================================================
// MATH, EASING & HEARTBEAT (72 BPM = 0.833333s period)
// ============================================================================
@inline(__always) func clamp01(_ x: Double) -> Double { min(1.0, max(0.0, x)) }
@inline(__always) func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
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
@inline(__always) func easeInOutCubic(_ t: Double) -> Double {
    let c = clamp01(t)
    return c < 0.5 ? 4.0 * c * c * c : 1.0 - pow(-2.0 * c + 2.0, 3.0) / 2.0
}

let BEAT_PERIOD = 60.0 / 72.0 // 0.8333333s (72 BPM, 144 BPM double-time)

func heartbeatPulse(_ t: Double) -> Double {
    let ph = t.truncatingRemainder(dividingBy: BEAT_PERIOD)
    let lub = exp(-pow((ph - 0.06) / 0.038, 2.0)) * 0.72
    let dub = exp(-pow((ph - 0.23) / 0.058, 2.0)) * 1.00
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

func evalVesselPoint(_ s: VesselSpline, _ u: Double, _ t: Double, _ camDX: Double, _ camDY: Double) -> (Pt, Pt) {
    let base = evalCubic(s, u)
    let tan = evalCubicTangent(s, u)
    let nx = -tan.y
    let ny = tan.x
    // Subtle organic peristaltic wave along normal + depth-based camera parallax
    let wave = sin(u * 7.5 - t * 2.5 + s.phase) * (3.8 * s.depth)
    let px = base.x + nx * wave + camDX * (0.35 + 0.65 * s.depth)
    let py = base.y + ny * wave + camDY * (0.35 + 0.65 * s.depth)
    return (Pt(x: px, y: py), tan)
}

func buildVesselNetwork() -> [VesselSpline] {
    // Anatomically tapered arteries + bifurcated arterioles + fine capillaries
    let topArtery = VesselSpline(
        p0: Pt(x: -90, y: 175), p1: Pt(x: 430, y: 40),
        p2: Pt(x: 1320, y: 210), p3: Pt(x: 2020, y: 105),
        widthStart: 15.0, widthEnd: 9.5, depth: 1.0, growStart: 0.0, growDur: 2.0, phase: 0.0
    )
    let botArtery = VesselSpline(
        p0: Pt(x: -95, y: 920), p1: Pt(x: 540, y: 1040),
        p2: Pt(x: 1370, y: 865), p3: Pt(x: 2025, y: 955),
        widthStart: 16.0, widthEnd: 10.0, depth: 1.0, growStart: 0.12, growDur: 2.1, phase: 1.2
    )
    let leftCarotid = VesselSpline(
        p0: Pt(x: -60, y: 760), p1: Pt(x: 205, y: 605),
        p2: Pt(x: 245, y: 300), p3: Pt(x: 35, y: -70),
        widthStart: 11.5, widthEnd: 7.0, depth: 0.92, growStart: 0.30, growDur: 1.85, phase: 2.3
    )
    let rightCarotid = VesselSpline(
        p0: Pt(x: 2000, y: 245), p1: Pt(x: 1690, y: 415),
        p2: Pt(x: 1660, y: 735), p3: Pt(x: 1955, y: 1150),
        widthStart: 12.0, widthEnd: 7.2, depth: 0.92, growStart: 0.40, growDur: 1.9, phase: 0.7
    )

    // Secondary arterioles bifurcating seamlessly from parent trunks (tapered!)
    let fTop1 = evalCubic(topArtery, 0.24)
    let branchTop1 = VesselSpline(
        p0: fTop1, p1: Pt(x: fTop1.x + 240, y: fTop1.y - 68),
        p2: Pt(x: fTop1.x + 580, y: 38), p3: Pt(x: 1490, y: -55),
        widthStart: 8.2, widthEnd: 3.0, depth: 0.80, growStart: 0.62, growDur: 1.5, phase: 0.5
    )

    let fTop2 = evalCubic(topArtery, 0.61)
    let branchTop2 = VesselSpline(
        p0: fTop2, p1: Pt(x: fTop2.x + 215, y: fTop2.y + 72),
        p2: Pt(x: 1670, y: 305), p3: Pt(x: 2010, y: 430),
        widthStart: 7.4, widthEnd: 2.6, depth: 0.76, growStart: 1.05, growDur: 1.45, phase: 1.8
    )

    let fBot1 = evalCubic(botArtery, 0.28)
    let branchBot1 = VesselSpline(
        p0: fBot1, p1: Pt(x: fBot1.x + 255, y: fBot1.y - 82),
        p2: Pt(x: 1090, y: 1025), p3: Pt(x: 1590, y: 1145),
        widthStart: 8.0, widthEnd: 2.8, depth: 0.78, growStart: 0.80, growDur: 1.6, phase: 2.1
    )

    let fBot2 = evalCubic(botArtery, 0.67)
    let branchBot2 = VesselSpline(
        p0: fBot2, p1: Pt(x: fBot2.x + 175, y: fBot2.y - 115),
        p2: Pt(x: 1750, y: 695), p3: Pt(x: 2020, y: 610),
        widthStart: 6.8, widthEnd: 2.2, depth: 0.72, growStart: 1.20, growDur: 1.35, phase: 3.0
    )

    let fLeft1 = evalCubic(leftCarotid, 0.45)
    let branchLeft1 = VesselSpline(
        p0: fLeft1, p1: Pt(x: fLeft1.x + 165, y: fLeft1.y - 28),
        p2: Pt(x: 410, y: 340), p3: Pt(x: 565, y: 235),
        widthStart: 6.0, widthEnd: 1.5, depth: 0.68, growStart: 0.95, growDur: 1.35, phase: 1.4
    )

    let fLeft2 = evalCubic(leftCarotid, 0.22)
    let branchLeft2 = VesselSpline(
        p0: fLeft2, p1: Pt(x: fLeft2.x + 190, y: fLeft2.y + 82),
        p2: Pt(x: 405, y: 820), p3: Pt(x: 660, y: 870),
        widthStart: 6.2, widthEnd: 1.6, depth: 0.66, growStart: 0.85, growDur: 1.45, phase: 2.7
    )

    let fRight1 = evalCubic(rightCarotid, 0.42)
    let branchRight1 = VesselSpline(
        p0: fRight1, p1: Pt(x: fRight1.x - 190, y: fRight1.y + 32),
        p2: Pt(x: 1465, y: 625), p3: Pt(x: 1335, y: 765),
        widthStart: 6.0, widthEnd: 1.5, depth: 0.65, growStart: 1.15, growDur: 1.35, phase: 0.9
    )

    // Tertiary micro-capillary twigs tapering to razor-fine tips
    let fBTop1 = evalCubic(branchTop1, 0.48)
    let capTop = VesselSpline(
        p0: fBTop1, p1: Pt(x: fBTop1.x + 135, y: fBTop1.y + 88),
        p2: Pt(x: 1125, y: 235), p3: Pt(x: 1370, y: 205),
        widthStart: 3.8, widthEnd: 1.0, depth: 0.50, growStart: 1.38, growDur: 1.25, phase: 2.5
    )

    let fBBot1 = evalCubic(branchBot1, 0.42)
    let capBot = VesselSpline(
        p0: fBBot1, p1: Pt(x: fBBot1.x + 145, y: fBBot1.y - 95),
        p2: Pt(x: 1165, y: 815), p3: Pt(x: 1385, y: 855),
        widthStart: 3.8, widthEnd: 1.0, depth: 0.50, growStart: 1.48, growDur: 1.25, phase: 0.3
    )

    let fLeftTwig = evalCubic(branchLeft1, 0.52)
    let capLeft = VesselSpline(
        p0: fLeftTwig, p1: Pt(x: fLeftTwig.x + 90, y: fLeftTwig.y + 42),
        p2: Pt(x: 525, y: 405), p3: Pt(x: 635, y: 385),
        widthStart: 3.0, widthEnd: 0.9, depth: 0.46, growStart: 1.55, growDur: 1.1, phase: 1.9
    )

    let fRightTwig = evalCubic(branchRight1, 0.48)
    let capRight = VesselSpline(
        p0: fRightTwig, p1: Pt(x: fRightTwig.x - 105, y: fRightTwig.y - 48),
        p2: Pt(x: 1390, y: 545), p3: Pt(x: 1280, y: 560),
        widthStart: 3.0, widthEnd: 0.9, depth: 0.46, growStart: 1.62, growDur: 1.1, phase: 2.6
    )

    // Deep soft out-of-focus atmospheric veins
    let deepUpper = VesselSpline(
        p0: Pt(x: -70, y: 345), p1: Pt(x: 420, y: 225),
        p2: Pt(x: 1490, y: 275), p3: Pt(x: 2000, y: 330),
        widthStart: 5.0, widthEnd: 3.5, depth: 0.34, growStart: 0.25, growDur: 2.3, phase: 1.7
    )
    let deepLower = VesselSpline(
        p0: Pt(x: -70, y: 775), p1: Pt(x: 470, y: 875),
        p2: Pt(x: 1470, y: 805), p3: Pt(x: 2000, y: 745),
        widthStart: 5.0, widthEnd: 3.5, depth: 0.34, growStart: 0.35, growDur: 2.3, phase: 2.9
    )

    return [
        deepUpper, deepLower,
        capTop, capBot, capLeft, capRight,
        branchTop1, branchTop2, branchBot1, branchBot2, branchLeft1, branchLeft2, branchRight1,
        leftCarotid, rightCarotid, topArtery, botArtery,
    ]
}

func buildBloodCells(_ splines: [VesselSpline]) -> [BloodCell] {
    var cells: [BloodCell] = []
    var seed: UInt64 = 0xB100D_DE55E2
    func nextRand() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double((seed >> 33) & 0xFFFF_FFFF) / Double(0xFFFF_FFFF)
    }
    for (idx, sp) in splines.enumerated() {
        let count = sp.depth > 0.85 ? 32 : (sp.depth > 0.6 ? 16 : 9)
        for _ in 0..<count {
            cells.append(BloodCell(
                splineIdx: idx,
                offset: nextRand(),
                speed: 0.052 + nextRand() * 0.095,
                radius: (2.6 + nextRand() * 3.6) * (0.55 + 0.55 * sp.depth),
                jitterRatio: (nextRand() - 0.5) * 0.52,
                brightness: 0.64 + nextRand() * 0.36,
                wobblePhase: nextRand() * 6.28318
            ))
        }
    }
    return cells
}

func buildAmbientDroplets() -> [AmbientDroplet] {
    var drops: [AmbientDroplet] = []
    var seed: UInt64 = 0x5EED_B100D2
    func nextRand() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double((seed >> 33) & 0xFFFF_FFFF) / Double(0xFFFF_FFFF)
    }
    for _ in 0..<70 {
        let d = 0.25 + nextRand() * 0.75
        drops.append(AmbientDroplet(
            x: nextRand() * Double(W),
            y: nextRand() * Double(H),
            vx: (4.0 + nextRand() * 14.0) * d,
            vy: (-5.0 + nextRand() * 10.0) * d,
            radius: (1.4 + nextRand() * 4.2) * d,
            alpha: (0.06 + nextRand() * 0.22) * d,
            phase: nextRand() * 6.28318,
            depth: d
        ))
    }
    return drops
}

// ============================================================================
// COREGRAPHICS PRIMITIVES & TYPOGRAPHY
// ============================================================================
let deviceRGB = CGColorSpaceCreateDeviceRGB()

func rgba(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1.0) -> CGColor {
    let rc = CGFloat(min(1.0, max(0.0, r / 255.0)))
    let gc = CGFloat(min(1.0, max(0.0, g / 255.0)))
    let bc = CGFloat(min(1.0, max(0.0, b / 255.0)))
    let ac = CGFloat(min(1.0, max(0.0, a)))
    return CGColor(colorSpace: deviceRGB, components: [rc, gc, bc, ac])!
}

func loadFont(_ name: String, size: CGFloat, fallbackWeight: NSFont.Weight = .bold) -> CTFont {
    if let f = NSFont(name: name, size: size) { return f as CTFont }
    return NSFont.systemFont(ofSize: size, weight: fallbackWeight) as CTFont
}

let fontDisplayXL = loadFont("SFCompactDisplay-Black", size: 152, fallbackWeight: .black)
let fontDisplayLG = loadFont("SFCompactDisplay-Black", size: 96, fallbackWeight: .black)
let fontDisplayMD = loadFont("SFCompactDisplay-Bold", size: 58, fallbackWeight: .bold)
let fontDisplaySM = loadFont("SFCompactDisplay-Bold", size: 32, fallbackWeight: .bold)
let fontBodyLG    = loadFont("SFCompactDisplay-Medium", size: 28, fallbackWeight: .medium)
let fontBodyMD    = loadFont("SFCompactDisplay-Regular", size: 22, fallbackWeight: .regular)
let fontBodySM    = loadFont("SFCompactDisplay-Medium", size: 16, fallbackWeight: .medium)
let fontMonoLG    = loadFont("Menlo-Bold", size: 26, fallbackWeight: .bold)
let fontMonoMD    = loadFont("Menlo-Regular", size: 19, fallbackWeight: .regular)
let fontMonoSM    = loadFont("Menlo-Bold", size: 15, fallbackWeight: .bold)
let fontMonoXS    = loadFont("Menlo-Regular", size: 13.5, fallbackWeight: .regular)

enum TextAlign { case left, center, right }

func measureText(_ text: String, font: CTFont) -> Double {
    let astr = NSAttributedString(string: text, attributes: [.font: font])
    let line = CTLineCreateWithAttributedString(astr)
    return Double(CTLineGetBoundsWithOptions(line, .useOpticalBounds).width)
}

func drawText(_ ctx: CGContext, _ text: String, x: Double, y: Double, font: CTFont, color: CGColor, align: TextAlign = .left, alpha: Double = 1.0) {
    if alpha <= 0.004 || text.isEmpty { return }
    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)
    let astr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    let line = CTLineCreateWithAttributedString(astr)
    let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
    var drawX = x
    if align == .center { drawX = x - Double(bounds.width) * 0.5 }
    else if align == .right { drawX = x - Double(bounds.width) }
    ctx.textPosition = CGPoint(x: drawX, y: y)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func drawRoundedRect(_ ctx: CGContext, x: Double, y: Double, w: Double, h: Double, r: Double, fill: CGColor?, stroke: CGColor? = nil, lineWidth: Double = 1.0) {
    if w <= 0 || h <= 0 { return }
    let cr = min(r, min(w, h) * 0.5)
    let rect = CGRect(x: x, y: y, width: w, height: h)
    let path = CGPath(roundedRect: rect, cornerWidth: cr, cornerHeight: cr, transform: nil)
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

func drawGlassCard(_ ctx: CGContext, x: Double, y: Double, w: Double, h: Double, r: Double, alpha: Double, accentLeft: Bool = false, shadow: Bool = true) {
    if alpha <= 0.004 { return }
    ctx.saveGState()
    if shadow {
        // Multi-layer soft ambient drop shadow
        drawRoundedRect(ctx, x: x - 4, y: y + 14, w: w + 8, h: h + 8, r: r + 4, fill: rgba(0, 0, 0, 0.35 * alpha))
        drawRoundedRect(ctx, x: x - 1, y: y + 6, w: w + 2, h: h + 2, r: r + 2, fill: rgba(0, 0, 0, 0.45 * alpha))
    }
    // Subtle vertical surface gradient (#171615 -> #0E0E0E)
    let rect = CGRect(x: x, y: y, width: w, height: h)
    let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let bgCols = [rgba(24, 22, 22, 0.95 * alpha), rgba(13, 13, 13, 0.96 * alpha)] as CFArray
    if let g = CGGradient(colorsSpace: deviceRGB, colors: bgCols, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(g, start: CGPoint(x: x, y: y), end: CGPoint(x: x, y: y + h), options: [])
    }
    // Subtle specular top hairline edge highlight
    ctx.setFillColor(rgba(255, 255, 255, 0.06 * alpha))
    ctx.fill(CGRect(x: x, y: y, width: w, height: 1.5))
    ctx.restoreGState()

    // Crisp hairline border
    ctx.addPath(path)
    ctx.setStrokeColor(rgba(52, 48, 46, alpha))
    ctx.setLineWidth(1.25)
    ctx.strokePath()

    if accentLeft {
        drawRoundedRect(ctx, x: x, y: y, w: 4.0, h: h, r: 2.0, fill: rgba(230, 50, 68, alpha))
    }
    ctx.restoreGState()
}

func drawStampBadge(_ ctx: CGContext, _ text: String, cx: Double, y: Double, alpha: Double, redBg: Bool = true) {
    if alpha <= 0.004 { return }
    ctx.saveGState()
    ctx.setAlpha(alpha)
    let tw = measureText(text, font: fontMonoSM)
    let bw = tw + 38.0
    let bh = 32.0
    if redBg {
        // Subtle crimson glow behind stamp
        drawRoundedRect(ctx, x: cx - bw * 0.5 - 3, y: y - 2, w: bw + 6, h: bh + 4, r: 5.0, fill: rgba(230, 50, 68, 0.22))
        drawRoundedRect(ctx, x: cx - bw * 0.5, y: y, w: bw, h: bh, r: 3.0, fill: rgba(230, 50, 68, 1.0))
        drawText(ctx, text, x: cx, y: y + 21.5, font: fontMonoSM, color: rgba(10, 10, 10, 1.0), align: .center)
    } else {
        drawRoundedRect(ctx, x: cx - bw * 0.5, y: y, w: bw, h: bh, r: 3.0, fill: rgba(24, 23, 22, 0.96), stroke: rgba(58, 54, 52, 1.0), lineWidth: 1.2)
        drawText(ctx, text, x: cx, y: y + 21.5, font: fontMonoSM, color: rgba(235, 233, 229, 1.0), align: .center)
    }
    ctx.restoreGState()
}

func drawPulseRing(_ ctx: CGContext, cx: Double, cy: Double, progress: Double, maxRadius: Double, alpha: Double) {
    if progress <= 0.0 || progress >= 1.0 || alpha <= 0.004 { return }
    let r = 35.0 + easeOutCubic(progress) * maxRadius
    let a = (1.0 - progress) * (1.0 - progress) * alpha
    ctx.saveGState()
    ctx.setStrokeColor(rgba(230, 50, 68, a * 0.45))
    ctx.setLineWidth(12.0 * (1.0 - progress * 0.6))
    ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2.0, height: r * 2.0))
    ctx.setStrokeColor(rgba(255, 110, 125, a * 0.85))
    ctx.setLineWidth(2.4 * (1.0 - progress * 0.5))
    ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2.0, height: r * 2.0))
    ctx.restoreGState()
}

// ============================================================================
// ICONIC BLOOD-DROP VESSEL EMBLEM (3D gradient teardrop + ribbed obsidian core)
// ============================================================================
func drawBloodDropLogo(_ ctx: CGContext, cx: Double, cy: Double, scale: Double, pulse: Double, alpha: Double) {
    if alpha <= 0.004 { return }
    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.translateBy(x: cx, y: cy)
    let s = scale * (1.0 + pulse * 0.044)
    ctx.scaleBy(x: s, y: s)

    // Wide arterial volumetric glow behind emblem
    let glowColors = [rgba(230, 50, 68, 0.50 + pulse * 0.28), rgba(147, 0, 11, 0.18), rgba(9, 9, 9, 0.0)] as CFArray
    if let grad = CGGradient(colorsSpace: deviceRGB, colors: glowColors, locations: [0.0, 0.45, 1.0]) {
        ctx.drawRadialGradient(grad, startCenter: CGPoint(x: 0, y: 12), startRadius: 0, endCenter: CGPoint(x: 0, y: 12), endRadius: 190, options: [.drawsBeforeStartLocation])
    }

    // Teardrop path
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 0, y: -68))
    path.addCurve(to: CGPoint(x: -50, y: 18), control1: CGPoint(x: -18, y: -34), control2: CGPoint(x: -50, y: -6))
    path.addArc(center: CGPoint(x: 0, y: 18), radius: 50, startAngle: .pi, endAngle: 0, clockwise: true)
    path.addCurve(to: CGPoint(x: 0, y: -68), control1: CGPoint(x: 50, y: -6), control2: CGPoint(x: 18, y: -34))
    path.closeSubpath()

    // 3D arterial-to-venous gradient fill inside drop
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let dropColors = [rgba(255, 74, 92, 1.0), rgba(226, 32, 54, 1.0), rgba(132, 8, 26, 1.0)] as CFArray
    if let dropGrad = CGGradient(colorsSpace: deviceRGB, colors: dropColors, locations: [0.0, 0.52, 1.0]) {
        ctx.drawLinearGradient(dropGrad, start: CGPoint(x: -26, y: -64), end: CGPoint(x: 32, y: 70), options: [])
    }
    // Subtle bottom subsurface bounce light
    let bounceCols = [rgba(255, 120, 134, 0.35), rgba(255, 120, 134, 0.0)] as CFArray
    if let bGrad = CGGradient(colorsSpace: deviceRGB, colors: bounceCols, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(bGrad, startCenter: CGPoint(x: 12, y: 56), startRadius: 0, endCenter: CGPoint(x: 12, y: 56), endRadius: 36, options: [])
    }
    ctx.restoreGState()

    // Crisp illuminated rim stroke
    ctx.addPath(path)
    ctx.setStrokeColor(rgba(255, 140, 152, 0.52))
    ctx.setLineWidth(1.8)
    ctx.strokePath()

    // Inner obsidian container / vessel core with 3 glowing crimson vertical ribs
    drawRoundedRect(ctx, x: -22, y: 4, w: 44, h: 30, r: 5.0, fill: rgba(10, 10, 10, 0.96), stroke: rgba(255, 136, 137, 0.28), lineWidth: 1.1)
    for rx in [-11.0, 0.0, 11.0] {
        drawRoundedRect(ctx, x: rx - 1.7, y: 10.0, w: 3.4, h: 18.0, r: 1.4, fill: rgba(235, 54, 72, 0.92))
    }

    // Specular wet-glass glint along left shoulder
    let glint = CGMutablePath()
    glint.move(to: CGPoint(x: -27, y: -4))
    glint.addQuadCurve(to: CGPoint(x: -31, y: 28), control: CGPoint(x: -40, y: 13))
    ctx.addPath(glint)
    ctx.setStrokeColor(rgba(255, 210, 214, 0.65))
    ctx.setLineWidth(3.8)
    ctx.setLineCap(.round)
    ctx.strokePath()

    ctx.restoreGState()
}

// ============================================================================
// 3D-SHADED TAPERED BLOOD VESSEL RIBBON BUILDER + FLOWING ERYTHROCYTES
// ============================================================================
func buildTaperedRibbon(pts: [Pt], tans: [Pt], widths: [Double], normalShift: Double = 0.0) -> CGPath {
    let n = pts.count
    let path = CGMutablePath()
    if n < 2 { return path }

    // Left edge forward
    for i in 0..<n {
        let nx = -tans[i].y
        let ny = tans[i].x
        let halfW = widths[i] * 0.5
        let off = halfW + normalShift * widths[i]
        let x = pts[i].x + nx * off
        let y = pts[i].y + ny * off
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
        else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    // Right edge backward
    for i in stride(from: n - 1, through: 0, by: -1) {
        let nx = -tans[i].y
        let ny = tans[i].x
        let halfW = widths[i] * 0.5
        let off = -halfW + normalShift * widths[i]
        let x = pts[i].x + nx * off
        let y = pts[i].y + ny * off
        path.addLine(to: CGPoint(x: x, y: y))
    }
    path.closeSubpath()
    return path
}

func drawBloodVessels(_ ctx: CGContext, t: Double, pulse: Double, intensity: Double, camDX: Double, camDY: Double, splines: [VesselSpline], cells: [BloodCell], droplets: [AmbientDroplet]) {
    if intensity <= 0.005 { return }
    ctx.saveGState()

    // 0. Deep drifting crimson plasma bokeh particles
    for d in droplets {
        let px = (d.x + t * d.vx + camDX * d.depth).truncatingRemainder(dividingBy: Double(W) + 60.0)
        let py = (d.y + t * d.vy + sin(t * 1.1 + d.phase) * 16.0 + camDY * d.depth + Double(H) + 60.0).truncatingRemainder(dividingBy: Double(H) + 60.0) - 30.0
        let drawX = px < -30 ? px + Double(W) + 60.0 : px
        let a = d.alpha * intensity * (0.72 + 0.28 * pulse)
        ctx.setFillColor(rgba(230, 42, 64, a * 0.45))
        ctx.fillEllipse(in: CGRect(x: drawX - d.radius * 2.2, y: py - d.radius * 2.2, width: d.radius * 4.4, height: d.radius * 4.4))
        ctx.setFillColor(rgba(255, 110, 126, a))
        ctx.fillEllipse(in: CGRect(x: drawX - d.radius, y: py - d.radius, width: d.radius * 2.0, height: d.radius * 2.0))
    }

    // 1. 3D-shaded tapered blood vessels (4 organic layers per vessel)
    for sp in splines {
        let grow = easeOutCubic((t - sp.growStart) / sp.growDur)
        if grow <= 0.008 { continue }
        let segs = 68
        let maxSeg = max(2, Int(Double(segs) * grow))
        let wPulse = 1.0 + pulse * 0.19 * sp.depth

        var pts: [Pt] = []
        var tans: [Pt] = []
        var wGlow: [Double] = []
        var wWall: [Double] = []
        var wLumen: [Double] = []
        var wSpec: [Double] = []
        pts.reserveCapacity(maxSeg + 1)
        tans.reserveCapacity(maxSeg + 1)

        for i in 0...maxSeg {
            let u = Double(i) / Double(segs)
            let (p, tan) = evalVesselPoint(sp, u, t, camDX, camDY)
            // Taper smoothly along vessel + organic tip pinch while growing
            let tipPinch = (grow < 0.99 && i >= maxSeg - 3) ? max(0.18, Double(maxSeg - i) / 3.5) : 1.0
            let w = lerp(sp.widthStart, sp.widthEnd, u) * wPulse * tipPinch
            pts.append(p)
            tans.append(tan)
            wGlow.append(w * 3.5)
            wWall.append(w * 1.38)
            wLumen.append(w * 0.74)
            wSpec.append(max(0.8, w * 0.20))
        }

        let baseAlpha = intensity * (0.26 + 0.72 * sp.depth)

        // Layer 1: Wide outer hemoglobin aura
        ctx.addPath(buildTaperedRibbon(pts: pts, tans: tans, widths: wGlow))
        ctx.setFillColor(rgba(185, 12, 34, baseAlpha * (0.16 + pulse * 0.14)))
        ctx.fillPath()

        // Layer 2: Deep shadowed venous outer wall (3D tube depth)
        ctx.addPath(buildTaperedRibbon(pts: pts, tans: tans, widths: wWall))
        ctx.setFillColor(rgba(96, 6, 20, baseAlpha * 0.88))
        ctx.fillPath()

        // Layer 3: Pulsing oxygenated crimson lumen
        let coreR = min(255.0, 220.0 + pulse * 35.0)
        let coreG = min(255.0, 28.0 + pulse * 44.0)
        let coreB = min(255.0, 54.0 + pulse * 34.0)
        ctx.addPath(buildTaperedRibbon(pts: pts, tans: tans, widths: wLumen))
        ctx.setFillColor(rgba(coreR, coreG, coreB, baseAlpha * (0.78 + pulse * 0.22)))
        ctx.fillPath()

        // Layer 4: Offset glossy wet specular ridge along upper-left cylindrical edge
        if sp.depth >= 0.62 {
            ctx.addPath(buildTaperedRibbon(pts: pts, tans: tans, widths: wSpec, normalShift: -0.95))
            ctx.setFillColor(rgba(255, 175, 185, baseAlpha * (0.26 + pulse * 0.22)))
            ctx.fillPath()
        }
    }

    // 2. Tangent-aligned biconcave erythrocytes surging with systolic pulse
    for cell in cells {
        let sp = splines[cell.splineIdx]
        let grow = easeOutCubic((t - sp.growStart) / sp.growDur)
        if grow <= 0.06 { continue }
        let surge = t * cell.speed + sin(t * (2.0 * .pi / BEAT_PERIOD)) * 0.0065
        let u = (cell.offset + surge).truncatingRemainder(dividingBy: 1.0)
        if u > grow * 0.98 { continue }

        let (base, tan) = evalVesselPoint(sp, u, t, camDX, camDY)
        let localW = lerp(sp.widthStart, sp.widthEnd, u)
        let nx = -tan.y
        let ny = tan.x
        let px = base.x + nx * (cell.jitterRatio * localW)
        let py = base.y + ny * (cell.jitterRatio * localW)
        let angle = atan2(tan.y, tan.x)

        let r = min(cell.radius, localW * 0.44) * (1.0 + pulse * 0.16)
        if r < 0.9 { continue }
        let tumble = 0.78 + 0.22 * sin(t * 3.4 + cell.wobblePhase)
        let a = intensity * (0.34 + 0.66 * sp.depth) * cell.brightness

        ctx.saveGState()
        ctx.translateBy(x: px, y: py)
        ctx.rotate(by: angle)

        // Outer crimson bloom
        ctx.setFillColor(rgba(235, 48, 68, a * 0.34))
        ctx.fillEllipse(in: CGRect(x: -r * 2.1, y: -r * 1.5, width: r * 4.2, height: r * 3.0))

        // Erythrocyte disc
        ctx.setFillColor(rgba(255, 76, 94, a * 0.94))
        ctx.fillEllipse(in: CGRect(x: -r * 1.38, y: -r * 0.85 * tumble, width: r * 2.76, height: r * 1.70 * tumble))

        // Recessed darker biconcave center
        ctx.setFillColor(rgba(128, 8, 24, a * 0.68))
        ctx.fillEllipse(in: CGRect(x: -r * 0.65, y: -r * 0.40 * tumble, width: r * 1.30, height: r * 0.80 * tumble))

        // Wet specular glint
        ctx.setFillColor(rgba(255, 216, 220, a * 0.78))
        ctx.fillEllipse(in: CGRect(x: -r * 0.55, y: -r * 0.56 * tumble, width: r * 0.88, height: r * 0.34 * tumble))

        ctx.restoreGState()
    }

    ctx.restoreGState()
}

// ============================================================================
// BACKDROP, VOLUMETRIC AURA, VIGNETTE & TRANSITION LIGHT SWEEPS
// ============================================================================
func drawObsidianBackdrop(_ ctx: CGContext, t: Double, pulse: Double, camDX: Double, camDY: Double) {
    ctx.setFillColor(rgba(9, 9, 9, 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

    // Dual-layer volumetric crimson heart glow (zero inner hole!)
    let glowA = 0.095 + pulse * 0.085
    let colors = [rgba(225, 32, 58, glowA), rgba(95, 6, 20, glowA * 0.42), rgba(9, 9, 9, 0.0)] as CFArray
    if let grad = CGGradient(colorsSpace: deviceRGB, colors: colors, locations: [0.0, 0.46, 1.0]) {
        let cx = Double(W) * 0.5 + camDX * 0.4
        let cy = Double(H) * 0.5 + camDY * 0.4
        ctx.drawRadialGradient(grad, startCenter: CGPoint(x: cx, y: cy), startRadius: 0, endCenter: CGPoint(x: cx, y: cy), endRadius: 960, options: [.drawsBeforeStartLocation])
    }

    // Subtle editorial architectural grid (#24211E) with gentle parallax
    ctx.setStrokeColor(rgba(40, 36, 33, 0.32))
    ctx.setLineWidth(1.0)
    let ox = (camDX * 0.25).truncatingRemainder(dividingBy: 120.0)
    let oy = (camDY * 0.25).truncatingRemainder(dividingBy: 120.0)
    var x = 120.0 + ox
    while x < Double(W) {
        ctx.move(to: CGPoint(x: x, y: 0))
        ctx.addLine(to: CGPoint(x: x, y: Double(H)))
        x += 120.0
    }
    var y = 120.0 + oy
    while y < Double(H) {
        ctx.move(to: CGPoint(x: 0, y: y))
        ctx.addLine(to: CGPoint(x: Double(W), y: y))
        y += 120.0
    }
    ctx.strokePath()
}

func drawCinematicPostFX(_ ctx: CGContext, t: Double, pulse: Double) {
    // 1. Subtle crimson lens-flare flash on major act impact moments
    let hitTimes: [(Double, Double)] = [(5.60, 0.26), (8.00, 0.34), (12.50, 0.22), (17.50, 0.16), (21.50, 0.30)]
    for (ht, strength) in hitTimes {
        let dt = t - ht
        if dt >= 0.0 && dt < 0.65 {
            let f = exp(-dt * 7.5) * strength
            // Horizontal anamorphic crimson flare bar
            let fCols = [rgba(255, 80, 98, f), rgba(230, 50, 68, f * 0.35), rgba(9, 9, 9, 0.0)] as CFArray
            if let g = CGGradient(colorsSpace: deviceRGB, colors: fCols, locations: [0.0, 0.35, 1.0]) {
                ctx.saveGState()
                ctx.translateBy(x: 960, y: 540)
                ctx.scaleBy(x: 2.6, y: 0.42)
                ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 420, options: [])
                ctx.restoreGState()
            }
        }
    }

    // 2. Deep cinema outer vignette framing
    let vigCols = [rgba(0, 0, 0, 0.0), rgba(0, 0, 0, 0.18), rgba(0, 0, 0, 0.62)] as CFArray
    if let vig = CGGradient(colorsSpace: deviceRGB, colors: vigCols, locations: [0.42, 0.78, 1.0]) {
        ctx.drawRadialGradient(vig, startCenter: CGPoint(x: 960, y: 540), startRadius: 0, endCenter: CGPoint(x: 960, y: 540), endRadius: 1180, options: [.drawsAfterEndLocation])
    }

    // 3. Subtle crimson cinema frame top/bottom hairline accents
    ctx.setFillColor(rgba(230, 50, 68, 0.16 + pulse * 0.10))
    ctx.fill(CGRect(x: 0, y: 0, width: Double(W), height: 2.0))
    ctx.fill(CGRect(x: 0, y: Double(H) - 2.0, width: Double(W), height: 2.0))
}

// ============================================================================
// ACT 1 (0.0s - 4.0s): Awakening in Blood + Live ECG Arterial Trace
// ============================================================================
func drawAct1(_ ctx: CGContext, t: Double, pulse: Double) {
    let aIn = smoothstep(0.45, 1.35, t)
    let aOut = 1.0 - smoothstep(3.45, 4.05, t)
    let a = aIn * aOut
    if a <= 0.004 { return }

    // Live arterial ECG pulse line sweeping smoothly across center background
    let ecgReveal = easeOutCubic((t - 0.15) / 1.8)
    if ecgReveal > 0.01 {
        let ecgA = aOut * smoothstep(0.15, 0.7, t) * 0.55
        let xStart = 220.0
        let xEnd = 220.0 + 1480.0 * ecgReveal
        let path = CGMutablePath()
        var x = xStart
        while x <= xEnd {
            let phase = (x - t * 340.0).truncatingRemainder(dividingBy: 360.0)
            let pNorm = phase < 0 ? phase + 360.0 : phase
            var yOff = 0.0
            if pNorm > 140 && pNorm < 158 { yOff = -10.0 * sin((pNorm - 140) / 18.0 * .pi) }
            else if pNorm >= 168 && pNorm < 178 { yOff = 14.0 * sin((pNorm - 168) / 10.0 * .pi) }
            else if pNorm >= 178 && pNorm < 194 { yOff = -58.0 * sin((pNorm - 178) / 16.0 * .pi) }
            else if pNorm >= 194 && pNorm < 208 { yOff = 24.0 * sin((pNorm - 194) / 14.0 * .pi) }
            else if pNorm >= 225 && pNorm < 258 { yOff = -14.0 * sin((pNorm - 225) / 33.0 * .pi) }
            let py = 655.0 + yOff
            if x == xStart { path.move(to: CGPoint(x: x, y: py)) }
            else { path.addLine(to: CGPoint(x: x, y: py)) }
            x += 4.0
        }
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.setStrokeColor(rgba(230, 50, 68, ecgA * 0.35))
        ctx.setLineWidth(9.0)
        ctx.strokePath()
        ctx.addPath(path)
        ctx.setStrokeColor(rgba(255, 86, 102, ecgA))
        ctx.setLineWidth(2.2)
        ctx.strokePath()
        // Glowing ECG head dot
        let headX = xEnd
        ctx.setFillColor(rgba(255, 190, 196, ecgA))
        ctx.fillEllipse(in: CGRect(x: headX - 4, y: 651, width: 8, height: 8))
        ctx.restoreGState()
    }

    let slideY = (1.0 - easeOutCubic((t - 0.55) / 0.85)) * 30.0
    drawStampBadge(ctx, "BUILT IN BLOOD  ·  ZERO GC  ·  PURE NATIVE", cx: 960, y: 365 + slideY, alpha: a, redBg: true)
    drawText(ctx, "CONTAINERS REIMAGINED", x: 960, y: 505 + slideY, font: fontDisplayLG, color: rgba(245, 245, 245, 1.0), align: .center, alpha: a)
    drawText(ctx, "FROM THE KERNEL UP.  ZERO DAEMON.  NATIVE METAL.", x: 960, y: 572 + slideY, font: fontMonoLG, color: rgba(178, 174, 170, 1.0), align: .center, alpha: a * smoothstep(1.05, 1.85, t))
}

// ============================================================================
// ACT 2 (4.0s - 8.0s): Docker Was Too Heavy -> Arterial Slash + Spark Burst
// ============================================================================
func drawAct2(_ ctx: CGContext, t: Double, pulse: Double) {
    let lt = t - 4.0
    let aIn = smoothstep(0.0, 0.45, lt)
    let aOut = 1.0 - smoothstep(3.45, 4.0, lt)
    let a = aIn * aOut
    if a <= 0.004 { return }

    // Micro camera shake on arterial slash impact at lt = 1.6s (t = 5.6s)
    let slash = easeOutExpo((lt - 1.60) / 0.55)
    let shakeEnv = (lt >= 1.60 && lt < 2.15) ? exp(-(lt - 1.60) * 9.0) : 0.0
    let shakeX = sin(lt * 95.0) * 8.0 * shakeEnv
    let shakeY = cos(lt * 112.0) * 5.0 * shakeEnv

    ctx.saveGState()
    ctx.translateBy(x: shakeX, y: shakeY)

    drawStampBadge(ctx, "THE OLD STACK", cx: 960, y: 235, alpha: a, redBg: false)
    drawText(ctx, "DOCKER WAS TOO HEAVY.", x: 960, y: 375, font: fontDisplayLG, color: rgba(245, 245, 245, 1.0), align: .center, alpha: a)

    let pains = [
        ("5-HOP DAEMON", "docker -> dockerd -> containerd -> shim -> runc"),
        ("1.5 GB DESKTOP", "Heavy Electron shell + idle multi-GB Linux VM"),
        ("SLOW GZIP LAYERS", "Sequential tarballs & redundant cache rebuilds"),
    ]
    let dimAfterSlash = 1.0 - smoothstep(1.65, 2.25, lt) * 0.48

    for (i, item) in pains.enumerated() {
        let enter = smoothstep(0.18 + Double(i) * 0.22, 0.58 + Double(i) * 0.22, lt)
        let rowA = a * enter * dimAfterSlash
        let slideX = (1.0 - easeOutCubic((lt - 0.18 - Double(i) * 0.22) / 0.42)) * -26.0
        let ry = 450.0 + Double(i) * 102.0

        drawGlassCard(ctx, x: 440 + slideX, y: ry, w: 1040, h: 78, r: 5.0, alpha: rowA, accentLeft: false, shadow: true)
        // Warning indicator dot
        drawRoundedRect(ctx, x: 472 + slideX, y: ry + 34, w: 10, h: 10, r: 5.0, fill: rgba(230, 50, 68, rowA))
        drawText(ctx, item.0, x: 498 + slideX, y: ry + 48, font: fontMonoLG, color: rgba(255, 136, 137, rowA), align: .left)
        drawText(ctx, item.1, x: 838 + slideX, y: ry + 47, font: fontBodyMD, color: rgba(176, 174, 170, rowA), align: .left)
    }

    // Glowing arterial slash cutting cleanly through the old stack + crimson spark spray
    if slash > 0.01 {
        let x0 = 400.0
        let x1 = 400.0 + 1120.0 * slash
        let y0 = 752.0
        let y1 = 752.0 - 306.0 * slash
        ctx.saveGState()
        ctx.setAlpha(a)
        ctx.setLineCap(.round)
        // Wide crimson aura
        ctx.move(to: CGPoint(x: x0, y: y0))
        ctx.addLine(to: CGPoint(x: x1, y: y1))
        ctx.setStrokeColor(rgba(230, 50, 68, 0.34))
        ctx.setLineWidth(32.0)
        ctx.strokePath()
        // Main arterial blade
        ctx.move(to: CGPoint(x: x0, y: y0))
        ctx.addLine(to: CGPoint(x: x1, y: y1))
        ctx.setStrokeColor(rgba(235, 42, 64, 1.0))
        ctx.setLineWidth(8.5)
        ctx.strokePath()
        // White-hot crimson core
        ctx.move(to: CGPoint(x: x0, y: y0))
        ctx.addLine(to: CGPoint(x: x1, y: y1))
        ctx.setStrokeColor(rgba(255, 210, 216, 0.92))
        ctx.setLineWidth(2.6)
        ctx.strokePath()

        // Crimson droplet burst along slash trajectory
        let burstT = max(0.0, lt - 1.60)
        if burstT > 0.0 && burstT < 1.3 {
            let bAlpha = (1.0 - burstT / 1.3) * a
            for k in 0..<22 {
                let frac = Double(k) / 21.0
                if frac > slash { continue }
                let bx = lerp(x0, 1520.0, frac)
                let by = lerp(y0, 446.0, frac)
                let ang = Double(k) * 2.39996
                let spd = 55.0 + Double((k * 37) % 120)
                let sx = bx + cos(ang) * spd * burstT
                let sy = by + sin(ang) * spd * burstT + 42.0 * burstT * burstT
                let sr = 2.0 + Double(k % 4)
                ctx.setFillColor(rgba(255, 90, 108, bAlpha))
                ctx.fillEllipse(in: CGRect(x: sx - sr, y: sy - sr, width: sr * 2.0, height: sr * 2.0))
            }
        }
        ctx.restoreGState()
    }

    ctx.restoreGState()
}

// ============================================================================
// ACT 3 (8.0s - 12.5s): Hero VESSEL Reveal + Expanding Heartbeat Shockwaves
// ============================================================================
func drawAct3(_ ctx: CGContext, t: Double, pulse: Double) {
    let lt = t - 8.0
    let aIn = smoothstep(0.0, 0.55, lt)
    let aOut = 1.0 - smoothstep(3.85, 4.5, lt)
    let a = aIn * aOut
    if a <= 0.004 { return }

    // Expanding concentric heartbeat shockwave rings behind emblem
    drawPulseRing(ctx, cx: 960, cy: 355, progress: lt / 1.65, maxRadius: 460, alpha: a * 0.72)
    drawPulseRing(ctx, cx: 960, cy: 355, progress: (lt - 0.35) / 1.85, maxRadius: 560, alpha: a * 0.45)
    drawPulseRing(ctx, cx: 960, cy: 355, progress: (lt - 1.66) / 1.65, maxRadius: 480, alpha: a * 0.42)

    let pop = 0.70 + 0.30 * easeOutExpo(lt / 0.80)
    drawBloodDropLogo(ctx, cx: 960, cy: 355, scale: 1.62 * pop, pulse: pulse, alpha: a)

    let slideY = (1.0 - easeOutCubic((lt - 0.18) / 0.65)) * 30.0
    drawText(ctx, "VESSEL", x: 960, y: 610 + slideY, font: fontDisplayXL, color: rgba(248, 248, 248, 1.0), align: .center, alpha: a)

    let ruleW = 580.0 * easeOutExpo((lt - 0.38) / 0.65)
    drawRoundedRect(ctx, x: 960 - ruleW * 0.5, y: 644, w: ruleW, h: 4.0, r: 2.0, fill: rgba(230, 50, 68, a))

    drawStampBadge(ctx, "2.2 MiB CLI + TUI   ·   2.2 MiB NATIVE GUI   ·   100% BLOOD", cx: 960, y: 678, alpha: a * smoothstep(0.55, 1.15, lt), redBg: true)

    // Sleek 3-pill capability strip below subtitle
    let subA = a * smoothstep(0.85, 1.45, lt)
    drawText(ctx, "OCI Container Engine, DAG Builder, Compose & Micro-VM", x: 960, y: 765, font: fontBodyLG, color: rgba(227, 225, 221, 1.0), align: .center, alpha: subA)

    let pills = ["ZERO DAEMON", "ZSTD + BLAKE3", "NATIVE METAL UI"]
    let pillA = a * smoothstep(1.25, 1.85, lt)
    for (idx, label) in pills.enumerated() {
        let px = 960.0 + Double(idx - 1) * 226.0
        drawRoundedRect(ctx, x: px - 98, y: 798, w: 196, h: 32, r: 4.0, fill: rgba(22, 16, 17, 0.92 * pillA), stroke: rgba(230, 50, 68, 0.45 * pillA), lineWidth: 1.2)
        drawText(ctx, label, x: px, y: 819, font: fontMonoSM, color: rgba(255, 150, 158, pillA), align: .center)
    }
}

// ============================================================================
// ACT 4 (12.5s - 17.5s): Animated Counting Benchmarks + Crimson Glow Bars
// ============================================================================
func formatIntWithComma(_ n: Int) -> String {
    if n >= 1000 {
        return String(format: "%d,%03d", n / 1000, n % 1000)
    }
    return "\(n)"
}

func drawAct4(_ ctx: CGContext, t: Double, pulse: Double) {
    let lt = t - 12.5
    let aIn = smoothstep(0.0, 0.45, lt)
    let aOut = 1.0 - smoothstep(4.35, 5.0, lt)
    let a = aIn * aOut
    if a <= 0.004 { return }

    drawStampBadge(ctx, "MEASURED ON APPLE SILICON  ·  LLVM -O3 RELEASE", cx: 960, y: 112, alpha: a, redBg: true)
    drawText(ctx, "STUPIDLY FAST BY DESIGN.", x: 960, y: 235, font: fontDisplayLG, color: rgba(245, 245, 245, 1.0), align: .center, alpha: a)

    struct BenchCard {
        let tag: String
        let targetVal: Double
        let isFloat: Bool
        let suffix: String
        let desc: String
        let vesselStat: String
        let dockerStat: String
        let barFrac: Double
    }

    let cards: [BenchCard] = [
        BenchCard(tag: "STAT-INDEXED BLAKE3", targetVal: 1061, isFloat: false, suffix: "× FASTER", desc: "Warm Rebuild (199.4 MiB / 1,028 files)", vesselStat: "VESSEL  7.4 ms", dockerStat: "DOCKER  7,853 ms", barFrac: 0.08),
        BenchCard(tag: "1 LAYER VS 3 LAYERS", targetVal: 20.3, isFloat: true, suffix: "× SMALLER", desc: "Express / PG Backend (Zstd + Squash)", vesselStat: "VESSEL  464 KiB", dockerStat: "DOCKER  9.2 MiB", barFrac: 0.11),
        BenchCard(tag: "288 MiB/s PEAK", targetVal: 298, isFloat: false, suffix: "× FASTER", desc: "Direct Non-Fsync Rootfs Unpack", vesselStat: "VESSEL  37.8 ms", dockerStat: "DOCKER  11,252 ms", barFrac: 0.09),
        BenchCard(tag: "BLOOD PKG/UI", targetVal: 698, isFloat: false, suffix: "× SMALLER UI", desc: "Native Metal Desktop App vs Electron", vesselStat: "VESSEL  2.2 MiB", dockerStat: "DOCKER  1.5 GB", barFrac: 0.07),
    ]

    for (i, c) in cards.enumerated() {
        let col = i % 2
        let row = i / 2
        let cx = 190.0 + Double(col) * 790.0
        let cy = 308.0 + Double(row) * 320.0
        let cw = 750.0
        let ch = 282.0
        let delay = 0.10 + Double(i) * 0.22
        let cA = a * smoothstep(delay, delay + 0.40, lt)
        let countP = easeOutExpo((lt - delay) / 1.15)
        let barP = easeOutExpo((lt - delay - 0.08) / 0.95)
        let rise = (1.0 - easeOutCubic((lt - delay) / 0.48)) * 26.0

        drawGlassCard(ctx, x: cx, y: cy + rise, w: cw, h: ch, r: 7.0, alpha: cA, accentLeft: true, shadow: true)

        drawText(ctx, c.tag, x: cx + 32, y: cy + rise + 38, font: fontMonoSM, color: rgba(255, 136, 137, cA), align: .left)

        // Live rolling counter number!
        let curVal = c.targetVal * countP
        let numStr = c.isFloat ? String(format: "%.1f", curVal) : formatIntWithComma(Int(curVal.rounded()))
        drawText(ctx, numStr + c.suffix, x: cx + 32, y: cy + rise + 104, font: fontDisplayMD, color: rgba(248, 248, 248, cA), align: .left)
        drawText(ctx, c.desc, x: cx + 32, y: cy + rise + 142, font: fontBodyMD, color: rgba(172, 170, 166, cA), align: .left)

        let maxW = cw - 64.0
        let vW = max(24.0, maxW * c.barFrac * 2.2 * barP)

        // Vessel glowing crimson bar + bright leading edge cap
        drawRoundedRect(ctx, x: cx + 32, y: cy + rise + 172, w: vW, h: 20.0, r: 3.0, fill: rgba(230, 50, 68, 0.26 * cA))
        drawRoundedRect(ctx, x: cx + 32, y: cy + rise + 174, w: vW, h: 16.0, r: 2.5, fill: rgba(230, 50, 68, cA))
        drawRoundedRect(ctx, x: cx + 32 + max(0.0, vW - 5.0), y: cy + rise + 174, w: 5.0, h: 16.0, r: 2.0, fill: rgba(255, 170, 178, cA))
        drawText(ctx, c.vesselStat, x: cx + 46 + vW, y: cy + rise + 188, font: fontMonoSM, color: rgba(248, 248, 248, cA), align: .left)

        // Classic Docker muted rival bar + right-aligned stat
        let dW = maxW * barP
        drawRoundedRect(ctx, x: cx + 32, y: cy + rise + 210, w: dW, h: 14.0, r: 2.5, fill: rgba(54, 52, 50, cA))
        drawText(ctx, c.dockerStat, x: cx + 32, y: cy + rise + 248, font: fontMonoSM, color: rgba(124, 122, 118, cA), align: .left)
    }
}

// ============================================================================
// ACT 5 (17.5s - 21.5s): Museum-Grade Vessel Desktop 3-Pane GUI + Vesselfile
// ============================================================================
func drawAct5(_ ctx: CGContext, t: Double, pulse: Double) {
    let lt = t - 17.5
    let aIn = smoothstep(0.0, 0.50, lt)
    let aOut = 1.0 - smoothstep(3.35, 4.0, lt)
    let a = aIn * aOut
    if a <= 0.004 { return }

    let rise = (1.0 - easeOutCubic(lt / 0.65)) * 32.0
    let floatY = sin(lt * 1.6) * 3.5

    drawText(ctx, "VESSEL DESKTOP  ·  VESSELFILE", x: 960, y: 110 + rise, font: fontDisplayMD, color: rgba(248, 248, 248, 1.0), align: .center, alpha: a)
    drawText(ctx, "Native GPU desktop app  +  drop-in Dockerfile & Compose compatibility", x: 960, y: 150 + rise, font: fontBodyMD, color: rgba(172, 170, 166, 1.0), align: .center, alpha: a)

    // ------------------------------------------------------------------------
    // LEFT WINDOW: Rich 3-Pane Master-Detail Vessel Desktop App (1070 x 740)
    // ------------------------------------------------------------------------
    let wx = 105.0
    let wy = 192.0 + rise + floatY
    let ww = 1085.0
    let wh = 752.0

    // Deep floating drop shadow + crimson top ambient rim
    drawRoundedRect(ctx, x: wx - 8, y: wy + 22, w: ww + 16, h: wh + 14, r: 16.0, fill: rgba(0, 0, 0, 0.58 * a))
    drawRoundedRect(ctx, x: wx, y: wy, w: ww, h: wh, r: 11.0, fill: rgba(18, 18, 18, 0.98 * a), stroke: rgba(62, 58, 54, a), lineWidth: 1.8)
    // Subtle crimson accent top sheen
    drawRoundedRect(ctx, x: wx + 24, y: wy, w: ww - 48, h: 1.5, r: 0.7, fill: rgba(230, 50, 68, 0.55 * a))

    // macOS titlebar
    drawRoundedRect(ctx, x: wx + 1, y: wy + 1, w: ww - 2, h: 42, r: 10.0, fill: rgba(24, 23, 22, a))
    drawRoundedRect(ctx, x: wx + 18, y: wy + 16, w: 11, h: 11, r: 5.5, fill: rgba(230, 50, 68, a))
    drawRoundedRect(ctx, x: wx + 36, y: wy + 16, w: 11, h: 11, r: 5.5, fill: rgba(234, 179, 8, 0.72 * a))
    drawRoundedRect(ctx, x: wx + 54, y: wy + 16, w: 11, h: 11, r: 5.5, fill: rgba(34, 197, 94, 0.72 * a))
    drawText(ctx, "Vessel Desktop — Containers & Compose Stacks", x: wx + ww * 0.5, y: wy + 26, font: fontMonoSM, color: rgba(170, 168, 164, a), align: .center)
    drawRoundedRect(ctx, x: wx, y: wy + 43, w: ww, h: 1.2, r: 0, fill: rgba(44, 42, 40, a))

    // PANE 1: Left Navigation Rail (205px)
    let railW = 205.0
    drawRoundedRect(ctx, x: wx + 1, y: wy + 44, w: railW, h: wh - 45, r: 0, fill: rgba(13, 13, 13, a))
    drawRoundedRect(ctx, x: wx + railW + 1, y: wy + 44, w: 1.2, h: wh - 45, r: 0, fill: rgba(44, 42, 40, a))

    // Mini crimson blood-drop + VESSEL wordmark in rail header
    drawBloodDropLogo(ctx, cx: wx + 34, cy: wy + 78, scale: 0.24, pulse: pulse, alpha: a)
    drawText(ctx, "VESSEL", x: wx + 58, y: wy + 88, font: fontDisplaySM, color: rgba(248, 248, 248, a), align: .left)

    let navItems: [(String, String, Bool)] = [
        ("Containers", "5", true),
        ("Compose Stacks", "2", false),
        ("Images & Disk", "4", false),
        ("Build Cache", "12M", false),
        ("Benchmarks", "", false),
        ("Engine Limits", "", false),
    ]
    for (ni, nav) in navItems.enumerated() {
        let ny = wy + 114.0 + Double(ni) * 42.0
        if nav.2 {
            drawRoundedRect(ctx, x: wx + 12, y: ny, w: railW - 24, h: 36, r: 4.0, fill: rgba(42, 20, 24, a))
            drawRoundedRect(ctx, x: wx + 12, y: ny, w: 3.0, h: 36, r: 1.5, fill: rgba(230, 50, 68, a))
        }
        drawText(ctx, nav.0, x: wx + 26, y: ny + 23, font: fontBodySM, color: nav.2 ? rgba(248, 248, 248, a) : rgba(154, 152, 148, a), align: .left)
        if !nav.1.isEmpty {
            let pillCol = nav.2 ? rgba(230, 50, 68, a) : rgba(34, 33, 32, a)
            let txtCol = nav.2 ? rgba(10, 10, 10, a) : rgba(168, 166, 162, a)
            drawRoundedRect(ctx, x: wx + railW - 52, y: ny + 8, w: 34, h: 20, r: 3.0, fill: pillCol)
            drawText(ctx, nav.1, x: wx + railW - 35, y: ny + 22, font: fontMonoXS, color: txtCol, align: .center)
        }
    }

    // Engine status footer card in left rail
    let efY = wy + wh - 102
    drawRoundedRect(ctx, x: wx + 14, y: efY, w: railW - 28, h: 82, r: 5.0, fill: rgba(20, 19, 19, a), stroke: rgba(44, 42, 40, a))
    drawRoundedRect(ctx, x: wx + 26, y: efY + 18, w: 8, h: 8, r: 4.0, fill: rgba(34, 197, 94, a))
    drawText(ctx, "Engine Ready", x: wx + 42, y: efY + 26, font: fontMonoSM, color: rgba(240, 240, 240, a), align: .left)
    drawText(ctx, "Native Blood 0.0.19", x: wx + 26, y: efY + 48, font: fontMonoXS, color: rgba(145, 143, 140, a), align: .left)
    drawText(ctx, "0 daemons · 2.2 MiB", x: wx + 26, y: efY + 67, font: fontMonoXS, color: rgba(255, 136, 137, a), align: .left)

    // PANE 2: Middle Master Pane — Search bar + 2 Rich Compose Stack Cards (505px)
    let mx = wx + railW + 20
    let mw = 492.0
    let my = wy + 62

    // Search pill + crimson "+ Run" button
    drawRoundedRect(ctx, x: mx, y: my, w: 360, h: 34, r: 5.0, fill: rgba(12, 12, 12, a), stroke: rgba(46, 44, 42, a))
    drawText(ctx, "Search containers, stacks, images...", x: mx + 14, y: my + 22, font: fontMonoXS, color: rgba(112, 110, 108, a), align: .left)
    drawRoundedRect(ctx, x: mx + 372, y: my, w: 120, h: 34, r: 4.0, fill: rgba(230, 50, 68, a))
    drawText(ctx, "+ RUN STACK", x: mx + 432, y: my + 22, font: fontMonoSM, color: rgba(10, 10, 10, a), align: .center)

    // Stack Card 1: acme-api-stack (3/3 HEALTHY)
    let s1Y = my + 50
    drawRoundedRect(ctx, x: mx, y: s1Y, w: mw, h: 274, r: 6.0, fill: rgba(13, 13, 13, a), stroke: rgba(48, 45, 43, a))
    drawRoundedRect(ctx, x: mx + 1, y: s1Y + 1, w: mw - 2, h: 42, r: 5.0, fill: rgba(24, 23, 22, a))
    drawText(ctx, "acme-api-stack", x: mx + 16, y: s1Y + 27, font: fontMonoMD, color: rgba(248, 248, 248, a), align: .left)
    drawRoundedRect(ctx, x: mx + 205, y: s1Y + 10, w: 112, h: 22, r: 3.0, fill: rgba(230, 50, 68, a))
    drawText(ctx, "3/3 HEALTHY", x: mx + 261, y: s1Y + 25, font: fontMonoXS, color: rgba(10, 10, 10, a), align: .center)
    drawText(ctx, "UP 4h 12m", x: mx + mw - 16, y: s1Y + 26, font: fontMonoXS, color: rgba(145, 143, 140, a), align: .right)

    let stack1Rows: [(String, String, Double, String, Bool)] = [
        ("api-gateway", ":3000", 0.52, "1.8%  248 MB", true),
        ("postgres-16", ":5432", 0.28, "0.9%  312 MB", false),
        ("redis-cache", ":6379", 0.12, "0.2%   48 MB", false),
    ]
    for (ri, r) in stack1Rows.enumerated() {
        let ry = s1Y + 46 + Double(ri) * 74.0
        if r.4 {
            drawRoundedRect(ctx, x: mx + 1, y: ry, w: mw - 2, h: 72, r: 0, fill: rgba(42, 20, 24, a))
            drawRoundedRect(ctx, x: mx + 1, y: ry, w: 3.5, h: 72, r: 0, fill: rgba(230, 50, 68, a))
        } else if ri > 0 {
            drawRoundedRect(ctx, x: mx + 14, y: ry, w: mw - 28, h: 1.0, r: 0, fill: rgba(32, 30, 29, a))
        }
        drawRoundedRect(ctx, x: mx + 16, y: ry + 29, w: 9, h: 9, r: 4.5, fill: rgba(34, 197, 94, a))
        drawText(ctx, r.0, x: mx + 34, y: ry + 33, font: fontMonoMD, color: rgba(248, 248, 248, a), align: .left)
        // Mini CPU bar under container name
        drawRoundedRect(ctx, x: mx + 34, y: ry + 45, w: 120, h: 4.5, r: 2.0, fill: rgba(34, 33, 32, a))
        let dynBar = r.2 * (0.85 + 0.25 * sin(t * 3.0 + Double(ri)))
        drawRoundedRect(ctx, x: mx + 34, y: ry + 45, w: 120 * dynBar, h: 4.5, r: 2.0, fill: r.4 ? rgba(230, 50, 68, a) : rgba(34, 197, 94, 0.85 * a))

        // Port badge
        drawRoundedRect(ctx, x: mx + 204, y: ry + 23, w: 72, h: 24, r: 3.0, fill: rgba(28, 20, 22, a), stroke: rgba(230, 50, 68, 0.35 * a))
        drawText(ctx, r.1, x: mx + 240, y: ry + 39, font: fontMonoXS, color: rgba(255, 142, 146, a), align: .center)
        drawText(ctx, r.3, x: mx + mw - 16, y: ry + 39, font: fontMonoSM, color: rgba(176, 174, 170, a), align: .right)
    }

    // Stack Card 2: edge-workers (2/2 HEALTHY) — fills master pane cleanly!
    let s2Y = s1Y + 294
    drawRoundedRect(ctx, x: mx, y: s2Y, w: mw, h: 204, r: 6.0, fill: rgba(13, 13, 13, a), stroke: rgba(48, 45, 43, a))
    drawRoundedRect(ctx, x: mx + 1, y: s2Y + 1, w: mw - 2, h: 42, r: 5.0, fill: rgba(24, 23, 22, a))
    drawText(ctx, "edge-workers", x: mx + 16, y: s2Y + 27, font: fontMonoMD, color: rgba(248, 248, 248, a), align: .left)
    drawRoundedRect(ctx, x: mx + 186, y: s2Y + 10, w: 112, h: 22, r: 3.0, fill: rgba(22, 46, 30, a), stroke: rgba(34, 197, 94, 0.55 * a))
    drawText(ctx, "2/2 HEALTHY", x: mx + 242, y: s2Y + 25, font: fontMonoXS, color: rgba(74, 222, 128, a), align: .center)
    drawText(ctx, "ZSTD CACHE", x: mx + mw - 16, y: s2Y + 26, font: fontMonoXS, color: rgba(145, 143, 140, a), align: .right)

    let stack2Rows: [(String, String, String)] = [
        ("zstd-builder", "vm:micro", "0.4%   64 MB"),
        ("otel-collector", ":4317", "0.3%   42 MB"),
    ]
    for (ri, r) in stack2Rows.enumerated() {
        let ry = s2Y + 46 + Double(ri) * 74.0
        if ri > 0 { drawRoundedRect(ctx, x: mx + 14, y: ry, w: mw - 28, h: 1.0, r: 0, fill: rgba(32, 30, 29, a)) }
        drawRoundedRect(ctx, x: mx + 16, y: ry + 29, w: 9, h: 9, r: 4.5, fill: rgba(34, 197, 94, a))
        drawText(ctx, r.0, x: mx + 34, y: ry + 39, font: fontMonoMD, color: rgba(232, 230, 226, a), align: .left)
        drawRoundedRect(ctx, x: mx + 204, y: ry + 23, w: 82, h: 24, r: 3.0, fill: rgba(26, 26, 26, a), stroke: rgba(54, 52, 50, a))
        drawText(ctx, r.1, x: mx + 245, y: ry + 39, font: fontMonoXS, color: rgba(176, 174, 170, a), align: .center)
        drawText(ctx, r.2, x: mx + mw - 16, y: ry + 39, font: fontMonoSM, color: rgba(164, 162, 158, a), align: .right)
    }

    // Bottom disk/cache savings strip inside master pane
    let footY = s2Y + 220
    drawRoundedRect(ctx, x: mx, y: footY, w: mw, h: 52, r: 5.0, fill: rgba(20, 14, 15, a), stroke: rgba(230, 50, 68, 0.35 * a))
    drawText(ctx, "OCI STORE", x: mx + 16, y: footY + 31, font: fontMonoSM, color: rgba(230, 50, 68, a), align: .left)
    drawText(ctx, "4 images · 18.4 MiB total · 94% Zstd deduped", x: mx + 114, y: footY + 31, font: fontMonoXS, color: rgba(226, 224, 220, a), align: .left)

    // PANE 3: Right Inspector Drawer (348px)
    let ix = mx + mw + 20
    let iw = wx + ww - ix - 16
    drawRoundedRect(ctx, x: ix - 12, y: wy + 44, w: 1.2, h: wh - 45, r: 0, fill: rgba(44, 42, 40, a))

    drawText(ctx, "api-gateway", x: ix + 4, y: my + 22, font: fontDisplaySM, color: rgba(248, 248, 248, a), align: .left)
    // Action pills (Restart / Shell)
    drawRoundedRect(ctx, x: ix + iw - 134, y: my + 2, w: 66, h: 26, r: 4.0, fill: rgba(28, 27, 26, a), stroke: rgba(56, 54, 52, a))
    drawText(ctx, "Shell", x: ix + iw - 101, y: my + 19, font: fontMonoXS, color: rgba(232, 230, 226, a), align: .center)
    drawRoundedRect(ctx, x: ix + iw - 62, y: my + 2, w: 62, h: 26, r: 4.0, fill: rgba(42, 20, 24, a), stroke: rgba(230, 50, 68, 0.65 * a))
    drawText(ctx, "Stop", x: ix + iw - 31, y: my + 19, font: fontMonoXS, color: rgba(255, 136, 137, a), align: .center)

    // Tab bar
    drawText(ctx, "OVERVIEW", x: ix + 4, y: my + 58, font: fontMonoSM, color: rgba(248, 248, 248, a), align: .left)
    drawText(ctx, "LIVE LOGS", x: ix + 104, y: my + 58, font: fontMonoSM, color: rgba(132, 130, 126, a), align: .left)
    drawText(ctx, "ENV", x: ix + 214, y: my + 58, font: fontMonoSM, color: rgba(132, 130, 126, a), align: .left)
    drawRoundedRect(ctx, x: ix + 4, y: my + 67, w: 78, h: 2.5, r: 1.0, fill: rgba(230, 50, 68, a))
    drawRoundedRect(ctx, x: ix + 4, y: my + 69, w: iw - 4, h: 1.0, r: 0, fill: rgba(44, 42, 40, a))

    // 2-column KPI stat tiles
    let kpiY = my + 84
    let tileW = (iw - 14) * 0.5
    drawRoundedRect(ctx, x: ix + 4, y: kpiY, w: tileW, h: 72, r: 5.0, fill: rgba(22, 21, 20, a), stroke: rgba(44, 42, 40, a))
    drawText(ctx, "CPU LOAD", x: ix + 16, y: kpiY + 24, font: fontMonoXS, color: rgba(145, 143, 140, a), align: .left)
    drawText(ctx, String(format: "%.1f%%", 1.7 + 0.3 * sin(t * 2.5)), x: ix + 16, y: kpiY + 54, font: fontMonoLG, color: rgba(248, 248, 248, a), align: .left)

    drawRoundedRect(ctx, x: ix + 14 + tileW, y: kpiY, w: tileW, h: 72, r: 5.0, fill: rgba(22, 21, 20, a), stroke: rgba(44, 42, 40, a))
    drawText(ctx, "MEMORY", x: ix + 26 + tileW, y: kpiY + 24, font: fontMonoXS, color: rgba(145, 143, 140, a), align: .left)
    drawText(ctx, "248 MB", x: ix + 26 + tileW, y: kpiY + 54, font: fontMonoLG, color: rgba(255, 136, 137, a), align: .left)

    // Filled Area-Gradient Crimson Telemetry Chart!
    let chY = kpiY + 88
    let chH = 196.0
    drawRoundedRect(ctx, x: ix + 4, y: chY, w: iw - 4, h: chH, r: 6.0, fill: rgba(14, 14, 14, a), stroke: rgba(46, 44, 42, a))
    drawText(ctx, "LIVE TELEMETRY  ·  60 FPS", x: ix + 18, y: chY + 26, font: fontMonoXS, color: rgba(182, 180, 176, a), align: .left)
    // Horizontal grid lines inside chart
    for gi in 1...3 {
        let gy = chY + 42.0 + Double(gi) * 38.0
        drawRoundedRect(ctx, x: ix + 16, y: gy, w: iw - 28, h: 1.0, r: 0, fill: rgba(34, 32, 31, a))
    }

    let chartLeft = ix + 18.0
    let chartW = iw - 34.0
    let chartBot = chY + chH - 18.0
    let spLine = CGMutablePath()
    let spFill = CGMutablePath()
    var lastPX = chartLeft
    var lastPY = chartBot
    let nPts = 24
    for si in 0..<nPts {
        let f = Double(si) / Double(nPts - 1)
        let px = chartLeft + f * chartW
        let py = chY + 112.0 + sin(f * 10.5 - t * 4.2) * 20.0 + cos(f * 5.0 - t * 2.1) * 10.0 - pulse * 14.0
        if si == 0 {
            spLine.move(to: CGPoint(x: px, y: py))
            spFill.move(to: CGPoint(x: px, y: chartBot))
            spFill.addLine(to: CGPoint(x: px, y: py))
        } else {
            spLine.addLine(to: CGPoint(x: px, y: py))
            spFill.addLine(to: CGPoint(x: px, y: py))
        }
        lastPX = px
        lastPY = py
    }
    spFill.addLine(to: CGPoint(x: lastPX, y: chartBot))
    spFill.closeSubpath()

    // Gradient area under telemetry spline
    ctx.saveGState()
    ctx.addPath(spFill)
    ctx.clip()
    let areaCols = [rgba(230, 50, 68, 0.42 * a), rgba(230, 50, 68, 0.02 * a)] as CFArray
    if let ag = CGGradient(colorsSpace: deviceRGB, colors: areaCols, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(ag, start: CGPoint(x: chartLeft, y: chY + 60), end: CGPoint(x: chartLeft, y: chartBot), options: [])
    }
    ctx.restoreGState()

    // Glowing telemetry polyline + pulsing tip beacon
    ctx.saveGState()
    ctx.setAlpha(a)
    ctx.addPath(spLine)
    ctx.setStrokeColor(rgba(230, 50, 68, 0.35))
    ctx.setLineWidth(8.0)
    ctx.strokePath()
    ctx.addPath(spLine)
    ctx.setStrokeColor(rgba(255, 76, 94, 1.0))
    ctx.setLineWidth(2.6)
    ctx.strokePath()
    ctx.setFillColor(rgba(230, 50, 68, 0.45))
    ctx.fillEllipse(in: CGRect(x: lastPX - 9, y: lastPY - 9, width: 18, height: 18))
    ctx.setFillColor(rgba(255, 220, 224, 1.0))
    ctx.fillEllipse(in: CGRect(x: lastPX - 3.5, y: lastPY - 3.5, width: 7, height: 7))
    ctx.restoreGState()

    // Live Log Stream Terminal Box filling bottom of inspector drawer
    let logY = chY + chH + 16
    let logH = wy + wh - logY - 18
    drawRoundedRect(ctx, x: ix + 4, y: logY, w: iw - 4, h: logH, r: 6.0, fill: rgba(10, 10, 10, a), stroke: rgba(44, 42, 40, a))
    drawRoundedRect(ctx, x: ix + 5, y: logY + 1, w: iw - 6, h: 30, r: 5.0, fill: rgba(22, 21, 20, a))
    drawText(ctx, "LIVE LOGS  ·  STDOUT", x: ix + 16, y: logY + 20, font: fontMonoXS, color: rgba(168, 166, 162, a), align: .left)

    let logs: [(String, String, CGColor)] = [
        ("19:42:01", "INFO  Mounted rootfs 37ms", rgba(74, 222, 128, a)),
        ("19:42:01", "INFO  Listening on :3000", rgba(74, 222, 128, a)),
        ("19:42:02", "INFO  DB pool ready (16)", rgba(74, 222, 128, a)),
        ("19:42:03", "PERF  BLAKE3 hit 7.4 ms", rgba(255, 136, 137, a)),
        ("19:42:04", "WARN  Slow query 142ms", rgba(250, 204, 21, a)),
        ("19:42:05", "INFO  200 OK /v1/health", rgba(74, 222, 128, a)),
    ]
    for (li, lg) in logs.enumerated() {
        let lAlpha = smoothstep(0.15 + Double(li) * 0.14, 0.35 + Double(li) * 0.14, lt)
        let ly = logY + 52 + Double(li) * 32.0
        drawText(ctx, lg.0, x: ix + 14, y: ly, font: fontMonoXS, color: rgba(104, 102, 100, a * lAlpha), align: .left)
        drawText(ctx, lg.1, x: ix + 88, y: ly, font: fontMonoXS, color: lg.2, align: .left, alpha: lAlpha)
    }
    // Blinking crimson log cursor
    if Int(t * 4.0) % 2 == 0 {
        drawRoundedRect(ctx, x: ix + 16, y: logY + 236, w: 8, h: 15, r: 1.0, fill: rgba(230, 50, 68, a))
    }

    // ------------------------------------------------------------------------
    // RIGHT WINDOW: Vesselfile Editorial Code Editor with Live Build Footer
    // ------------------------------------------------------------------------
    let vx = 1222.0
    let vy = 192.0 + rise - floatY * 0.7
    let vw = 592.0
    let vh = 752.0

    drawRoundedRect(ctx, x: vx - 8, y: vy + 22, w: vw + 16, h: vh + 14, r: 14.0, fill: rgba(0, 0, 0, 0.56 * a))
    drawRoundedRect(ctx, x: vx, y: vy, w: vw, h: vh, r: 10.0, fill: rgba(12, 12, 12, 0.98 * a), stroke: rgba(58, 54, 50, a), lineWidth: 1.6)
    drawRoundedRect(ctx, x: vx + 20, y: vy, w: vw - 40, h: 1.5, r: 0.7, fill: rgba(230, 50, 68, 0.55 * a))

    // Editor tab header
    drawRoundedRect(ctx, x: vx + 1, y: vy + 1, w: vw - 2, h: 42, r: 9.0, fill: rgba(22, 21, 20, a))
    drawRoundedRect(ctx, x: vx + 16, y: vy + 10, w: 132, h: 33, r: 5.0, fill: rgba(12, 12, 12, a))
    drawRoundedRect(ctx, x: vx + 16, y: vy + 10, w: 132, h: 2.0, r: 1.0, fill: rgba(230, 50, 68, a))
    drawText(ctx, "Vesselfile", x: vx + 82, y: vy + 31, font: fontMonoSM, color: rgba(248, 248, 248, a), align: .center)
    drawText(ctx, "ZSTD · SQUASH · MICRO-VM", x: vx + vw - 18, y: vy + 27, font: fontMonoXS, color: rgba(154, 152, 148, a), align: .right)
    drawRoundedRect(ctx, x: vx, y: vy + 43, w: vw, h: 1.2, r: 0, fill: rgba(44, 42, 40, a))

    // Line-number gutter background
    drawRoundedRect(ctx, x: vx + 1, y: vy + 44, w: 50, h: vh - 102, r: 0, fill: rgba(16, 15, 15, a))
    drawRoundedRect(ctx, x: vx + 51, y: vy + 44, w: 1.0, h: vh - 102, r: 0, fill: rgba(34, 32, 31, a))

    let codeLines: [(String, CGColor)] = [
        ("vessel \"1\"", rgba(230, 50, 68, a)),
        ("compress zstd", rgba(255, 136, 137, a)),
        ("squash true", rgba(255, 136, 137, a)),
        ("isolate vm", rgba(255, 136, 137, a)),
        ("limits memory=256m cpu=1.0", rgba(74, 222, 128, a)),
        ("", rgba(245, 245, 245, a)),
        ("stage builder {", rgba(248, 248, 248, a)),
        ("  from \"node:22-alpine\"", rgba(227, 225, 221, a)),
        ("  cache \"/pnpm/store\"", rgba(255, 136, 137, a)),
        ("  copy \".\" \"/app\"", rgba(227, 225, 221, a)),
        ("  run \"pnpm build\"", rgba(227, 225, 221, a)),
        ("}", rgba(248, 248, 248, a)),
        ("", rgba(245, 245, 245, a)),
        ("stage runner {", rgba(248, 248, 248, a)),
        ("  from \"scratch\"", rgba(227, 225, 221, a)),
        ("  copy --from=builder \"/app\"", rgba(227, 225, 221, a)),
        ("  user \"65532:65532\"", rgba(74, 222, 128, a)),
        ("  cmd [\"/app/server\"]", rgba(227, 225, 221, a)),
        ("}", rgba(248, 248, 248, a)),
    ]

    // Active crimson scanline smoothly traversing the code
    let activeLineIdx = min(codeLines.count - 1, max(0, Int((lt - 0.1) / 0.14)))
    let scanY = vy + 64.0 + Double(activeLineIdx) * 32.0
    drawRoundedRect(ctx, x: vx + 52, y: scanY - 21, w: vw - 54, h: 30, r: 0, fill: rgba(230, 50, 68, 0.10 * a))
    drawRoundedRect(ctx, x: vx + 52, y: scanY - 21, w: 3.0, h: 30, r: 0, fill: rgba(230, 50, 68, 0.90 * a))

    for (ci, cl) in codeLines.enumerated() {
        let lineA = smoothstep(0.08 + Double(ci) * 0.065, 0.26 + Double(ci) * 0.065, lt)
        let ly = vy + 82.0 + Double(ci) * 32.0
        drawText(ctx, String(format: "%02d", ci + 1), x: vx + 38, y: ly, font: fontMonoXS, color: rgba(88, 86, 84, a * lineA), align: .right)
        drawText(ctx, cl.0, x: vx + 68, y: ly, font: fontMonoMD, color: cl.1, align: .left, alpha: lineA)
    }

    // Live Build Result Footer Bar inside Vesselfile window
    let bfY = vy + vh - 58
    let bfA = a * smoothstep(1.35, 1.85, lt)
    drawRoundedRect(ctx, x: vx + 1, y: bfY, w: vw - 2, h: 57, r: 8.0, fill: rgba(16, 26, 20, 0.96 * bfA))
    drawRoundedRect(ctx, x: vx + 1, y: bfY, w: vw - 2, h: 1.5, r: 0, fill: rgba(34, 197, 94, 0.55 * bfA))
    drawRoundedRect(ctx, x: vx + 18, y: bfY + 23, w: 10, h: 10, r: 5.0, fill: rgba(34, 197, 94, bfA))
    drawText(ctx, "BUILT IN 7.4 ms  ·  464 KiB  ·  1 SQUASHED LAYER  ·  BLAKE3", x: vx + 38, y: bfY + 33, font: fontMonoXS, color: rgba(134, 239, 172, bfA), align: .left)
}

// ============================================================================
// ACT 6 (21.5s - 25.0s): Grand Finale Lockup + Live Typing Terminal CTA
// ============================================================================
func drawAct6(_ ctx: CGContext, t: Double, pulse: Double) {
    let lt = t - 21.5
    let aIn = smoothstep(0.0, 0.55, lt)
    let aOut = 1.0 - smoothstep(2.90, 3.50, lt)
    let a = aIn * aOut
    if a <= 0.004 { return }

    // Hero shockwave rings behind finale Blood-Drop
    drawPulseRing(ctx, cx: 960, cy: 328, progress: lt / 1.75, maxRadius: 500, alpha: a * 0.72)
    drawPulseRing(ctx, cx: 960, cy: 328, progress: (lt - 0.83) / 1.75, maxRadius: 460, alpha: a * 0.45)

    drawBloodDropLogo(ctx, cx: 960, cy: 328, scale: 1.78, pulse: pulse, alpha: a)
    drawText(ctx, "VESSEL", x: 960, y: 582, font: fontDisplayXL, color: rgba(248, 248, 248, 1.0), align: .center, alpha: a)
    drawStampBadge(ctx, "OPEN SOURCE  ·  WRITTEN IN BLOOD  ·  v0.2", cx: 960, y: 628, alpha: a, redBg: true)

    // Live-typing terminal CTA bar
    let cmdA = a * smoothstep(0.30, 0.75, lt)
    let fullCmd = "$  blood build vessel.main -o ./vessel  &&  ./vessel gui"
    let typeFrac = clamp01((lt - 0.42) / 1.25)
    let charCount = max(1, Int(Double(fullCmd.count) * typeFrac))
    let typed = String(fullCmd.prefix(charCount))

    drawGlassCard(ctx, x: 420, y: 704, w: 1080, h: 72, r: 7.0, alpha: cmdA, accentLeft: true, shadow: true)
    drawRoundedRect(ctx, x: 420, y: 704, w: 1080, h: 72, r: 7.0, fill: nil, stroke: rgba(230, 50, 68, 0.65 * cmdA), lineWidth: 1.5)

    let totalW = measureText(fullCmd, font: fontMonoLG)
    let startX = 960.0 - totalW * 0.5
    drawText(ctx, typed, x: startX, y: 749, font: fontMonoLG, color: rgba(248, 248, 248, cmdA), align: .left)

    // Blinking crimson block cursor at live typing head
    let typedW = measureText(typed, font: fontMonoLG)
    if typeFrac < 1.0 || Int(t * 3.5) % 2 == 0 {
        drawRoundedRect(ctx, x: startX + typedW + 8.0, y: 725, w: 13.0, h: 28.0, r: 2.0, fill: rgba(230, 50, 68, cmdA))
    }
}

// ============================================================================
// MASTERED 48kHz STEREO CINEMATIC SOUNDTRACK + BESPOKE SFX + SCHROEDER REVERB
// Phase-locked to 72 BPM heartbeat / 144 BPM kinetic pulse (D minor: D-F-A-C-E)
// ============================================================================
struct SVFilter {
    var ic1eq: Double = 0.0
    var ic2eq: Double = 0.0

    mutating func process(_ x: Double, cutoffHz: Double, q: Double, sr: Double) -> (lp: Double, bp: Double, hp: Double) {
        let fc = min(sr * 0.42, max(20.0, cutoffHz))
        let g = tan(.pi * fc / sr)
        let k = 1.0 / max(0.5, q)
        let a1 = 1.0 / (1.0 + g * (g + k))
        let a2 = g * a1
        let a3 = g * a2
        let v3 = x - ic2eq
        let v1 = a1 * ic1eq + a2 * v3
        let v2 = ic2eq + a2 * ic1eq + a3 * v3
        ic1eq = 2.0 * v1 - ic1eq
        ic2eq = 2.0 * v2 - ic2eq
        let lp = v2
        let bp = v1
        let hp = x - k * v1 - v2
        return (lp, bp, hp)
    }
}

struct CombFilter {
    var buf: [Double]
    var idx: Int = 0
    let feedback: Double
    var dampState: Double = 0.0
    let damp: Double

    init(delaySamples: Int, feedback: Double, damp: Double = 0.28) {
        self.buf = [Double](repeating: 0.0, count: delaySamples)
        self.feedback = feedback
        self.damp = damp
    }

    mutating func process(_ x: Double) -> Double {
        let out = buf[idx]
        dampState = out * (1.0 - damp) + dampState * damp
        buf[idx] = x + dampState * feedback
        idx += 1
        if idx >= buf.count { idx = 0 }
        return out
    }
}

struct AllpassFilter {
    var buf: [Double]
    var idx: Int = 0
    let gain: Double

    init(delaySamples: Int, gain: Double = 0.5) {
        self.buf = [Double](repeating: 0.0, count: delaySamples)
        self.gain = gain
    }

    mutating func process(_ x: Double) -> Double {
        let delayed = buf[idx]
        let out = -x + delayed
        buf[idx] = x + delayed * gain
        idx += 1
        if idx >= buf.count { idx = 0 }
        return out
    }
}

@inline(__always) func sawWave(_ phase: Double) -> Double {
    let p = phase - floor(phase)
    return 2.0 * p - 1.0
}

func generateSoundtrack(toPath path: String) {
    let sr = 48000.0
    let sampleRate = 48000
    let totalSamples = Int(DURATION * sr)

    var outL = [Double](repeating: 0.0, count: totalSamples)
    var outR = [Double](repeating: 0.0, count: totalSamples)

    // Filter bank for clean, warm analog timbre
    var padFltL = SVFilter()
    var padFltR = SVFilter()
    var arpFltL = SVFilter()
    var arpFltR = SVFilter()
    var rushFlt = SVFilter()
    var slashFlt = SVFilter()
    var hatFlt = SVFilter()
    var dcFltL = SVFilter()
    var dcFltR = SVFilter()

    // Lush stereo Schroeder cathedral reverb (prime delay lengths, offset L/R)
    var combsL = [
        CombFilter(delaySamples: 1559, feedback: 0.80, damp: 0.30),
        CombFilter(delaySamples: 1747, feedback: 0.78, damp: 0.32),
        CombFilter(delaySamples: 1933, feedback: 0.76, damp: 0.35),
        CombFilter(delaySamples: 2111, feedback: 0.75, damp: 0.36),
    ]
    var combsR = [
        CombFilter(delaySamples: 1583, feedback: 0.80, damp: 0.30),
        CombFilter(delaySamples: 1777, feedback: 0.78, damp: 0.32),
        CombFilter(delaySamples: 1951, feedback: 0.76, damp: 0.35),
        CombFilter(delaySamples: 2137, feedback: 0.75, damp: 0.36),
    ]
    var apL1 = AllpassFilter(delaySamples: 347), apL2 = AllpassFilter(delaySamples: 113)
    var apR1 = AllpassFilter(delaySamples: 359), apR2 = AllpassFilter(delaySamples: 127)

    // D-minor9 harmonic chord frequencies: D2, A2, D3, F3, A3, C4, E4
    let padFreqs: [Double] = [73.42, 110.00, 146.83, 174.61, 220.00, 261.63, 329.63]
    let padDetuneL: [Double] = [0.997, 1.003, 0.996, 1.004, 0.998, 1.005, 0.995]
    let padDetuneR: [Double] = [1.003, 0.997, 1.004, 0.996, 1.002, 0.995, 1.005]
    var padPhL = [Double](repeating: 0.0, count: padFreqs.count)
    var padPhR = [Double](repeating: 0.0, count: padFreqs.count)

    // 16th-note kinetic D-minor bass/arp pattern synced to 144 BPM (step = 0.1041667s)
    let sixteenth = BEAT_PERIOD / 8.0 // 72 BPM * 8 = 16ths of 144 BPM!
    let arpNotes: [Double] = [73.42, 73.42, 146.83, 110.0, 174.61, 146.83, 110.0, 130.81,
                              73.42, 73.42, 146.83, 110.0, 196.00, 174.61, 146.83, 130.81]
    var arpPh = 0.0

    var noiseSeed: UInt64 = 0x51A54_B100D
    func randWhite() -> Double {
        noiseSeed = noiseSeed &* 6364136223846793005 &+ 1442695040888963407
        return (Double((noiseSeed >> 33) & 0xFFFF) / 32768.0) - 1.0
    }

    for i in 0..<totalSamples {
        let t = Double(i) / sr
        let ph = t.truncatingRemainder(dividingBy: BEAT_PERIOD)
        let w = randWhite()

        // --------------------------------------------------------------------
        // 1. ORGANIC CHEST-RESONANT HEARTBEAT (lub-DUB at 72 BPM)
        //    Strongest in Acts 1, 2, 3, and Finale; subtle under Act 4-5 groove
        // --------------------------------------------------------------------
        let hbMix = (t >= 12.5 && t < 21.3) ? 0.42 : (t >= 23.6 ? 0.25 : 0.95)
        let lubEnv = (ph < 0.16) ? exp(-ph * 28.0) * smoothstep(0.0, 0.008, ph) : 0.0
        let lubF = 40.0 + 54.0 * exp(-ph * 36.0)
        let lub = sin(2.0 * .pi * lubF * ph) * lubEnv * 0.56

        let ph2 = max(0.0, ph - 0.17)
        let dubEnv = (ph >= 0.17 && ph < 0.44) ? exp(-ph2 * 19.0) * smoothstep(0.0, 0.008, ph2) : 0.0
        let dubF = 34.0 + 46.0 * exp(-ph2 * 26.0)
        let dub = sin(2.0 * .pi * dubF * ph2) * dubEnv * 0.72
        let heartbeat = (lub + dub) * hbMix

        // Filtered warm vascular whoosh (bandpass 180-480 Hz, never harsh hiss!)
        let rush = rushFlt.process(w, cutoffHz: 240.0 + heartbeatPulse(t) * 260.0, q: 1.8, sr: sr).bp * (0.04 + 0.09 * heartbeatPulse(t)) * hbMix

        // --------------------------------------------------------------------
        // 2. WARM ANALOG SUPERSAW PAD / BRASSY SWELL (Dynamic multi-act filter!)
        // --------------------------------------------------------------------
        var rawPadL = 0.0
        var rawPadR = 0.0
        for k in 0..<padFreqs.count {
            padPhL[k] += (padFreqs[k] * padDetuneL[k]) / sr
            padPhR[k] += (padFreqs[k] * padDetuneR[k]) / sr
            let weight = k < 2 ? 0.24 : (k < 5 ? 0.14 : 0.08)
            rawPadL += sawWave(padPhL[k]) * weight
            rawPadR += sawWave(padPhR[k]) * weight
        }
        // Dynamic cutoff trajectory across the 6 acts
        var padCut = 260.0
        var padGain = 0.30
        if t < 4.0 {
            padCut = 200.0 + smoothstep(0.0, 4.0, t) * 520.0
            padGain = 0.22 + smoothstep(0.0, 3.0, t) * 0.16
        } else if t < 8.0 {
            padCut = 420.0 + smoothstep(4.5, 5.6, t) * 750.0 - smoothstep(5.6, 7.6, t) * 450.0
            padGain = 0.28
        } else if t < 12.5 {
            // Massive warm hero reveal swell!
            let swell = smoothstep(8.0, 8.6, t) * (1.0 - 0.3 * smoothstep(10.5, 12.5, t))
            padCut = 380.0 + swell * 1850.0
            padGain = 0.32 + swell * 0.26
        } else if t < 17.5 {
            padCut = 980.0 + sin(t * 2.4) * 240.0
            padGain = 0.34
        } else if t < 21.5 {
            padCut = 640.0 + sin(t * 1.4) * 140.0
            padGain = 0.28
        } else {
            // Grand finale cathedral chord
            let fin = smoothstep(21.5, 22.0, t) * (1.0 - smoothstep(23.5, 25.0, t))
            padCut = 340.0 + fin * 1650.0
            padGain = 0.26 + fin * 0.28
        }
        let padL = padFltL.process(rawPadL, cutoffHz: padCut, q: 1.35, sr: sr).lp * padGain
        let padR = padFltR.process(rawPadR, cutoffHz: padCut * 1.04, q: 1.35, sr: sr).lp * padGain

        // --------------------------------------------------------------------
        // 3. KINETIC 144 BPM TRAILER PULSE & PERCUSSION (Acts 3–5!)
        // --------------------------------------------------------------------
        let grooveEnv = smoothstep(8.0, 8.5, t) * (1.0 - smoothstep(21.1, 21.6, t))
        var arpL = 0.0
        var arpR = 0.0
        var perc = 0.0
        if grooveEnv > 0.001 {
            let stepIdx = Int(floor(t / sixteenth))
            let stepT = t.truncatingRemainder(dividingBy: sixteenth)
            let note = arpNotes[stepIdx % arpNotes.count]
            arpPh += note / sr
            let aEnv = exp(-stepT * 26.0) * smoothstep(0.0, 0.004, stepT)
            let arpCut = (t >= 12.5 && t < 17.5) ? (520.0 + aEnv * 2200.0) : (380.0 + aEnv * 1100.0)
            let rawArp = (sawWave(arpPh) * 0.65 + sin(2.0 * .pi * note * t) * 0.55) * aEnv * 0.34 * grooveEnv
            let pan = (stepIdx % 2 == 0) ? 0.62 : 0.38
            arpL = arpFltL.process(rawArp * pan * 1.4, cutoffHz: arpCut, q: 1.9, sr: sr).lp
            arpR = arpFltR.process(rawArp * (1.0 - pan) * 1.4, cutoffHz: arpCut, q: 1.9, sr: sr).lp

            // Tight electronic sub-kick on every 4th 16th (quarter notes of 144 BPM)
            let kickPeriod = sixteenth * 4.0
            let kt = t.truncatingRemainder(dividingBy: kickPeriod)
            let kEnv = exp(-kt * 24.0) * smoothstep(0.0, 0.003, kt)
            let kFreq = 42.0 + 115.0 * exp(-kt * 48.0)
            let kickAmt = (t >= 12.5 && t < 17.5) ? 0.44 : 0.28
            let kick = sin(2.0 * .pi * kFreq * kt) * kEnv * kickAmt * grooveEnv

            // Crisp filtered 16th hi-hat tick (extra crisp in benchmark Act 4)
            let hatAmt = (t >= 12.5 && t < 17.5) ? 0.14 : 0.06
            let hatDecay = (stepIdx % 2 == 1) ? 45.0 : 85.0
            let hat = hatFlt.process(w, cutoffHz: 7800.0, q: 2.2, sr: sr).hp * exp(-stepT * hatDecay) * hatAmt * grooveEnv

            perc = kick + hat
        }

        // --------------------------------------------------------------------
        // 4. BESPOKE SYNCED TRAILER SFX (Riser, Arterial Slash, Sub-Drops, Pings, Keys)
        // --------------------------------------------------------------------
        var sfxL = 0.0
        var sfxR = 0.0

        // 4a. Tension pitch riser (4.95s -> 5.60s) right before arterial slash
        if t >= 4.95 && t < 5.60 {
            let rp = (t - 4.95) / 0.65
            let rf = 140.0 * pow(8.0, rp * rp)
            let riser = (sin(2.0 * .pi * rf * (t - 4.95)) * 0.20 + w * 0.14) * rp * rp
            let fltR = slashFlt.process(riser, cutoffHz: 350.0 + rp * 3800.0, q: 2.8, sr: sr).bp
            sfxL += fltR * 0.65
            sfxR += fltR * 0.65
        }

        // 4b. VISCERAL ARTERIAL SLASH at t = 5.60s!
        if t >= 5.60 && t < 6.45 {
            let dt = t - 5.60
            let slashSweep = slashFlt.process(w, cutoffHz: 4200.0 * exp(-dt * 5.2) + 220.0, q: 2.4, sr: sr).bp * exp(-dt * 7.5) * 0.72
            let metalPing = sin(2.0 * .pi * 1320.0 * dt) * exp(-dt * 18.0) * 0.14
            let slashSub = sin(2.0 * .pi * (32.0 + 110.0 * exp(-dt * 16.0)) * dt) * exp(-dt * 4.8) * 0.56
            sfxL += slashSweep * 0.95 + metalPing * 0.8 + slashSub
            sfxR += slashSweep * 0.75 + metalPing * 1.1 + slashSub
        }

        // 4c. Cinematic sub-bass impact drops on major Act hits (8.0, 12.5, 17.5, 21.5)
        for (hitT, gain) in [(8.00, 0.64), (12.50, 0.48), (17.50, 0.36), (21.50, 0.62)] {
            let dt = t - hitT
            if dt >= 0.0 && dt < 1.25 {
                let f = 29.0 + 105.0 * exp(-dt * 13.0)
                let boom = sin(2.0 * .pi * f * dt) * exp(-dt * 3.6) * gain
                // Crystalline upper harmonic shimmer on hero reveals
                let shim = (hitT == 8.00 || hitT == 21.50) ? (sin(2.0 * .pi * 587.33 * dt) * 0.08 + sin(2.0 * .pi * 880.0 * dt) * 0.06) * exp(-dt * 2.8) : 0.0
                sfxL += boom + shim
                sfxR += boom + shim * 0.92
            }
        }

        // 4d. Act 2 muted dark lock clicks (4.18, 4.40, 4.62)
        for ct in [4.18, 4.40, 4.62] {
            let dt = t - ct
            if dt >= 0.0 && dt < 0.09 {
                let clk = sin(2.0 * .pi * 240.0 * dt) * exp(-dt * 55.0) * 0.22
                sfxL += clk; sfxR += clk
            }
        }

        // 4e. Act 4 rising telemetry glass pings synced to the 4 benchmark cards!
        let benchPings: [(Double, Double)] = [(12.60, 587.33), (12.82, 659.25), (13.04, 783.99), (13.26, 880.00)]
        for (idx, bp) in benchPings.enumerated() {
            let dt = t - bp.0
            if dt >= 0.0 && dt < 0.45 {
                let ping = (sin(2.0 * .pi * bp.1 * dt) + 0.35 * sin(2.0 * .pi * bp.1 * 2.0 * dt)) * exp(-dt * 11.0) * 0.14
                let pan = (idx % 2 == 0) ? 0.72 : 0.28
                sfxL += ping * pan * 1.4
                sfxR += ping * (1.0 - pan) * 1.4
            }
        }

        // 4f. Subtle crisp mechanical micro-clicks during Vesselfile cascade (Act 5) & CTA typing (Act 6)
        if t >= 17.58 && t < 18.88 {
            let local = (t - 17.58).truncatingRemainder(dividingBy: 0.065)
            if local < 0.015 {
                let tap = (w * 0.25 + sin(2.0 * .pi * 1950.0 * local)) * exp(-local * 260.0) * 0.065
                sfxL += tap * 0.6; sfxR += tap * 1.2
            }
        }
        if t >= 21.92 && t < 23.17 {
            let local = (t - 21.92).truncatingRemainder(dividingBy: 0.042)
            if local < 0.014 {
                let tap = (w * 0.20 + sin(2.0 * .pi * 2200.0 * local)) * exp(-local * 290.0) * 0.075
                sfxL += tap; sfxR += tap
            }
        }

        // --------------------------------------------------------------------
        // 5. STEREO REVERB SEND + MASTER BUS GLUE
        // --------------------------------------------------------------------
        let sendL = padL * 0.48 + arpL * 0.24 + sfxL * 0.38
        let sendR = padR * 0.48 + arpR * 0.24 + sfxR * 0.38

        var revL = 0.0
        var revR = 0.0
        for c in 0..<4 {
            revL += combsL[c].process(sendL)
            revR += combsR[c].process(sendR)
        }
        revL = apL2.process(apL1.process(revL * 0.25))
        revR = apR2.process(apR1.process(revR * 0.25))

        // Master fade-in (0.55s) and long smooth cathedral fade-out (1.75s)
        let masterEnv = smoothstep(0.0, 0.55, t) * (1.0 - smoothstep(DURATION - 1.75, DURATION, t))
        let dryL = heartbeat + rush + padL + arpL + perc + sfxL
        let dryR = heartbeat + rush + padR + arpR + perc + sfxR

        // Gentle 26 Hz high-pass to eliminate sub-sonic DC buildup
        let mixL = dcFltL.process((dryL + revL * 0.44) * masterEnv, cutoffHz: 26.0, q: 0.707, sr: sr).hp
        let mixR = dcFltR.process((dryR + revR * 0.44) * masterEnv, cutoffHz: 26.0, q: 0.707, sr: sr).hp

        outL[i] = tanh(mixL * 1.12)
        outR[i] = tanh(mixR * 1.12)
    }

    // Peak-normalize to -0.8 dBFS (0.91) for clean, punchy loudness
    var peak = 1e-6
    for i in 0..<totalSamples {
        peak = max(peak, max(abs(outL[i]), abs(outR[i])))
    }
    let norm = 0.91 / peak

    var pcm = Data(capacity: 44 + totalSamples * 4)
    func putU32(_ v: UInt32) { var le = v.littleEndian; pcm.append(Data(bytes: &le, count: 4)) }
    func putU16(_ v: UInt16) { var le = v.littleEndian; pcm.append(Data(bytes: &le, count: 2)) }
    pcm.append("RIFF".data(using: .ascii)!)
    putU32(UInt32(36 + totalSamples * 4))
    pcm.append("WAVEfmt ".data(using: .ascii)!)
    putU32(16); putU16(1); putU16(2)
    putU32(UInt32(sampleRate)); putU32(UInt32(sampleRate * 4)); putU16(4); putU16(16)
    pcm.append("data".data(using: .ascii)!)
    putU32(UInt32(totalSamples * 4))

    var samples = [Int16](repeating: 0, count: totalSamples * 2)
    for i in 0..<totalSamples {
        samples[i * 2]     = Int16(max(-32767.0, min(32767.0, outL[i] * norm * 32767.0)))
        samples[i * 2 + 1] = Int16(max(-32767.0, min(32767.0, outR[i] * norm * 32767.0)))
    }
    samples.withUnsafeBufferPointer { buf in
        pcm.append(UnsafeBufferPointer(start: UnsafeRawPointer(buf.baseAddress!).assumingMemoryBound(to: UInt8.self), count: buf.count * 2))
    }
    try! pcm.write(to: URL(fileURLWithPath: path))
}

// ============================================================================
// WORKER MODE: Isolated single-threaded slice renderer -> crisp H.264 clip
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
        "-vf", "noise=alls=2:allf=t",
        "-c:v", "libx264",
        "-preset", "medium",
        "-crf", "19",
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

        // Subtle organic camera drift for cinematic parallax depth
        let camDX = sin(t * 0.42) * 14.0
        let camDY = cos(t * 0.31) * 9.0

        drawObsidianBackdrop(ctx, t: t, pulse: pulse, camDX: camDX, camDY: camDY)
        let vesselIntensity: Double = (t >= 12.5 && t < 21.5) ? 0.50 : 0.98
        drawBloodVessels(ctx, t: t, pulse: pulse, intensity: vesselIntensity, camDX: camDX, camDY: camDY, splines: splines, cells: cells, droplets: droplets)

        if t < 4.2 { drawAct1(ctx, t: t, pulse: pulse) }
        if t >= 3.8 && t < 8.2 { drawAct2(ctx, t: t, pulse: pulse) }
        if t >= 7.8 && t < 12.7 { drawAct3(ctx, t: t, pulse: pulse) }
        if t >= 12.3 && t < 17.7 { drawAct4(ctx, t: t, pulse: pulse) }
        if t >= 17.3 && t < 21.7 { drawAct5(ctx, t: t, pulse: pulse) }
        if t >= 21.3 { drawAct6(ctx, t: t, pulse: pulse) }

        drawCinematicPostFX(ctx, t: t, pulse: pulse)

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
// MAIN COORDINATOR: Spawns 6 isolated worker processes + muxes mastered audio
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

fputs("Synthesizing & mastering 48kHz stereo trailer score + SFX + cathedral reverb...\n", stderr)
generateSoundtrack(toPath: outAudio)

let numWorkers = 6
let sliceFrames = TOTAL_FRAMES / numWorkers // 250 frames each = exact GOP boundary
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

fputs("Concatenating slices and muxing mastered stereo AAC soundtrack -> \(outVideo)...\n", stderr)
let mux = Process()
mux.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
mux.arguments = [
    "-nostdin", "-y", "-v", "error",
    "-f", "concat", "-safe", "0", "-i", listPath,
    "-i", outAudio,
    "-c:v", "copy",
    "-c:a", "aac", "-b:a", "256k",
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
