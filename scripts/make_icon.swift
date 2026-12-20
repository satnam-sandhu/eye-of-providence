// Turns a square icon artwork into a macOS-style app icon:
// 824×824 rounded body centred on a 1024×1024 transparent canvas with a soft
// baked-in drop shadow and a subtle inner highlight.
//
// usage: swift scripts/make_icon.swift <input-image> <output-master.png>

import AppKit
import Foundation

guard CommandLine.arguments.count >= 3 else {
    FileHandle.standardError.write(Data("usage: make_icon.swift <input-image> <output-master.png>\n".utf8))
    exit(1)
}

let inputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputURL = URL(fileURLWithPath: CommandLine.arguments[2])

guard let source = NSImage(contentsOf: inputURL) else {
    FileHandle.standardError.write(Data("error: could not load \(inputURL.path)\n".utf8))
    exit(1)
}

let canvas: CGFloat = 1024
let inset: CGFloat = 100
let bodyRect = NSRect(x: inset, y: inset, width: canvas - inset * 2, height: canvas - inset * 2)
// Apple-style continuous corner proportions (~22.4% of the body width).
let radius = bodyRect.width * 0.2237

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(canvas),
    pixelsHigh: Int(canvas),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fatalError("could not allocate bitmap")
}
rep.size = NSSize(width: canvas, height: canvas)

guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
    fatalError("could not create graphics context")
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.imageInterpolation = .high

NSColor.clear.setFill()
NSRect(x: 0, y: 0, width: canvas, height: canvas).fill()

let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: radius, yRadius: radius)

// Soft drop shadow beneath the rounded body.
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
shadow.shadowBlurRadius = 28
shadow.shadowOffset = NSSize(width: 0, height: -14)
shadow.set()
NSColor.black.setFill()
bodyPath.fill()
NSGraphicsContext.restoreGraphicsState()

// Draw the artwork aspect-filled inside the rounded body.
NSGraphicsContext.saveGraphicsState()
bodyPath.addClip()
let sourceSize = source.size
let scale = max(bodyRect.width / sourceSize.width, bodyRect.height / sourceSize.height)
let drawSize = NSSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
let drawRect = NSRect(
    x: bodyRect.midX - drawSize.width / 2,
    y: bodyRect.midY - drawSize.height / 2,
    width: drawSize.width,
    height: drawSize.height
)
source.draw(
    in: drawRect,
    from: .zero,
    operation: .sourceOver,
    fraction: 1.0,
    respectFlipped: false,
    hints: [.interpolation: NSImageInterpolation.high.rawValue]
)
NSGraphicsContext.restoreGraphicsState()

// Hairline inner highlight so the icon reads as a native squircle.
bodyPath.lineWidth = 2.5
NSColor.white.withAlphaComponent(0.10).setStroke()
bodyPath.stroke()

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    fatalError("PNG encoding failed")
}
try png.write(to: outputURL)
print("Wrote \(outputURL.path)")
