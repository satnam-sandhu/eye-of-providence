// Draws the square Eye of Providence artwork (1024×1024, full bleed).
// `scripts/make_icon.sh` then wraps it into the macOS rounded icon, .icns and
// docs/icon.png.
//
// usage: swift scripts/draw_icon.swift <output.png>

import AppKit
import Foundation

let outputURL = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon-source.png")
let canvas = 1024

func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> NSColor {
    NSColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
}

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: canvas,
    pixelsHigh: canvas,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
), let context = NSGraphicsContext(bitmapImageRep: rep) else {
    fatalError("could not allocate bitmap")
}
rep.size = NSSize(width: canvas, height: canvas)

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.imageInterpolation = .high

let full = NSRect(x: 0, y: 0, width: 1024, height: 1024)
let center = NSPoint(x: 512, y: 520)

// 1. Midnight graphite-navy gradient background.
let background = NSGradient(colors: [
    color(30, 48, 82),
    color(15, 25, 44),
    color(7, 11, 21),
])!
background.draw(in: full, angle: -62)

// 2. Soft central glow behind the eye.
let glow = NSGradient(colors: [
    color(79, 216, 232, 0.22),
    color(79, 216, 232, 0.06),
    color(79, 216, 232, 0.0),
])!
glow.draw(fromCenter: center, radius: 0, toCenter: center, radius: 500, options: [])

// 3. Faint Eye-of-Providence motif: triangle + outer ring.
let triangle = NSBezierPath()
triangle.move(to: NSPoint(x: 512, y: 862))
triangle.line(to: NSPoint(x: 186, y: 228))
triangle.line(to: NSPoint(x: 838, y: 228))
triangle.close()
triangle.lineWidth = 6
triangle.lineJoinStyle = .round
NSColor.white.withAlphaComponent(0.085).setStroke()
triangle.stroke()

let outerRing = NSBezierPath(ovalIn: NSRect(x: 512 - 372, y: 512 - 372, width: 744, height: 744))
outerRing.lineWidth = 4
NSColor.white.withAlphaComponent(0.05).setStroke()
outerRing.stroke()

// 4. Eye outline: luminous silver almond with a soft cyan glow.
let eye = NSBezierPath()
let leftCorner = NSPoint(x: 232, y: 520)
let rightCorner = NSPoint(x: 792, y: 520)
eye.move(to: leftCorner)
eye.curve(to: rightCorner, controlPoint1: NSPoint(x: 372, y: 748), controlPoint2: NSPoint(x: 652, y: 748))
eye.curve(to: leftCorner, controlPoint1: NSPoint(x: 652, y: 292), controlPoint2: NSPoint(x: 372, y: 292))
eye.close()
eye.lineCapStyle = .round
eye.lineJoinStyle = .round

NSGraphicsContext.saveGraphicsState()
let eyeGlow = NSShadow()
eyeGlow.shadowColor = color(110, 214, 236, 0.55)
eyeGlow.shadowBlurRadius = 36
eyeGlow.shadowOffset = .zero
eyeGlow.set()
eye.lineWidth = 30
color(190, 230, 244, 0.6).setStroke()
eye.stroke()
NSGraphicsContext.restoreGraphicsState()

eye.lineWidth = 24
color(240, 246, 252).setStroke()
eye.stroke()

// 5. Iris: teal gauge ring around the pupil.
let irisRadius: CGFloat = 104
let irisRect = NSRect(x: center.x - irisRadius, y: center.y - irisRadius, width: irisRadius * 2, height: irisRadius * 2)

let irisFill = NSGradient(colors: [
    color(79, 216, 232, 0.30),
    color(79, 216, 232, 0.06),
    color(79, 216, 232, 0.0),
])!
irisFill.draw(fromCenter: center, radius: 0, toCenter: center, radius: irisRadius, options: [])

let irisRing = NSBezierPath(ovalIn: irisRect)
irisRing.lineWidth = 18

NSGraphicsContext.saveGraphicsState()
let ringGlow = NSShadow()
ringGlow.shadowColor = color(79, 216, 232, 0.85)
ringGlow.shadowBlurRadius = 38
ringGlow.shadowOffset = .zero
ringGlow.set()
color(79, 216, 232, 0.8).setStroke()
irisRing.stroke()
NSGraphicsContext.restoreGraphicsState()

color(116, 232, 244).setStroke()
irisRing.lineWidth = 16
irisRing.stroke()

// 6. Gauge ticks around the iris (12 positions, stronger every 90°).
for index in 0..<12 {
    let angle = CGFloat(index) * (.pi / 6)
    let major = index % 3 == 0
    let inner = irisRadius + 22
    let outer = irisRadius + (major ? 40 : 30)
    let tick = NSBezierPath()
    tick.move(to: NSPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
    tick.line(to: NSPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
    tick.lineWidth = major ? 7 : 5
    tick.lineCapStyle = .round
    NSColor.white.withAlphaComponent(major ? 0.46 : 0.26).setStroke()
    tick.stroke()
}

// 7. Amber gauge needle + hub (the warm "attention" accent).
let needleAngle: CGFloat = 52 * .pi / 180
let needleLength: CGFloat = 80
let needleTip = NSPoint(
    x: center.x + cos(needleAngle) * needleLength,
    y: center.y + sin(needleAngle) * needleLength
)
let needle = NSBezierPath()
needle.move(to: center)
needle.line(to: needleTip)
needle.lineWidth = 17
needle.lineCapStyle = .round

NSGraphicsContext.saveGraphicsState()
let amberGlow = NSShadow()
amberGlow.shadowColor = color(255, 176, 72, 0.8)
amberGlow.shadowBlurRadius = 26
amberGlow.shadowOffset = .zero
amberGlow.set()
color(255, 172, 68).setStroke()
needle.stroke()
NSGraphicsContext.restoreGraphicsState()

color(255, 186, 88).setStroke()
needle.lineWidth = 15
needle.stroke()

let hub = NSBezierPath(ovalIn: NSRect(x: center.x - 23, y: center.y - 23, width: 46, height: 46))
color(255, 190, 96).setFill()
hub.fill()

let hubHighlight = NSBezierPath(ovalIn: NSRect(x: center.x - 8, y: center.y - 8, width: 16, height: 16))
color(255, 243, 220).setFill()
hubHighlight.fill()

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    fatalError("PNG encoding failed")
}
try png.write(to: outputURL)
print("Wrote \(outputURL.path)")
