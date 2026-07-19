#!/usr/bin/env swift
// Generates AppIcon.icns: a film strip cut on a diagonal, the two halves
// offset — a splice about to be joined. Run: swift make-icon.swift

import AppKit
import Foundation

let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = here.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

let navyTop = NSColor(red: 0.15, green: 0.20, blue: 0.40, alpha: 1)
let navyBottom = NSColor(red: 0.05, green: 0.07, blue: 0.19, alpha: 1)
let holeColor = NSColor(red: 0.07, green: 0.10, blue: 0.24, alpha: 1)
let stripColor = NSColor(red: 0.96, green: 0.96, blue: 0.93, alpha: 1)
let frameColor = NSColor(red: 0.32, green: 0.72, blue: 0.70, alpha: 1)
let amber = NSColor(red: 1.00, green: 0.72, blue: 0.18, alpha: 1)

func makePNG(size px: Int) -> Data? {
    let pf = CGFloat(px)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)
    else { return nil }
    rep.size = NSSize(width: pf, height: pf)

    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.current = ctx

    // Squircle background with a deep navy gradient.
    let radius = pf * 0.225
    let squircle = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: pf, height: pf),
                                xRadius: radius, yRadius: radius)
    squircle.addClip()
    NSGradient(colors: [navyTop, navyBottom])!
        .draw(in: NSRect(x: 0, y: 0, width: pf, height: pf), angle: -90)

    // Rotate the whole strip slightly around the center.
    let rotate = NSAffineTransform()
    rotate.translateX(by: pf / 2, yBy: pf / 2)
    rotate.rotate(byDegrees: -12)
    rotate.concat()

    let stripH = pf * 0.36
    let halfGap = pf * 0.045       // half the width of the cut gap
    let cutSlope = pf * 0.13       // horizontal lean of the diagonal cut
    let lift = pf * 0.045          // vertical offset of the two halves
    let outer = pf * 0.85
    let y0 = -stripH / 2
    let y1 = stripH / 2

    func drawHalf(left: Bool) {
        let sign: CGFloat = left ? -1 : 1
        NSGraphicsContext.saveGraphicsState()
        let shift = NSAffineTransform()
        shift.translateX(by: 0, yBy: left ? lift : -lift)
        shift.concat()

        // Parallelogram half with a slanted inner (cut) edge.
        let xOuter = sign * outer
        // Inner (cut) edge leans: top point left of the bottom point.
        let innerTop = sign * halfGap - cutSlope / 2
        let innerBottom = sign * halfGap + cutSlope / 2

        let p = NSBezierPath()
        p.move(to: NSPoint(x: xOuter, y: y0))
        p.line(to: NSPoint(x: innerBottom, y: y0))
        p.line(to: NSPoint(x: innerTop, y: y1))
        p.line(to: NSPoint(x: xOuter, y: y1))
        p.close()
        stripColor.setFill()
        p.fill()

        // Sprocket holes along top and bottom edges.
        p.addClip()
        let holeW = pf * 0.055
        let holeSpacing = pf * 0.115
        let holeInsetY = pf * 0.022
        holeColor.setFill()
        var hx = sign * (outer - pf * 0.06)
        while abs(hx) > halfGap + cutSlope / 2 + holeW * 0.4 {
            for hy in [y1 - holeInsetY - holeW, y0 + holeInsetY] {
                let hole = NSBezierPath(roundedRect: NSRect(x: hx - holeW / 2, y: hy, width: holeW, height: holeW),
                                        xRadius: holeW * 0.25, yRadius: holeW * 0.25)
                hole.fill()
            }
            hx -= sign * holeSpacing
        }

        // Frame windows in the middle band.
        let frameH = stripH - 2 * (holeInsetY * 2 + holeW)
        let frameW = pf * 0.16
        let frameY = -frameH / 2
        frameColor.setFill()
        var fx = sign * (outer - pf * 0.05)
        while abs(fx) > halfGap + cutSlope / 2 + frameW * 0.3 {
            let rect = NSRect(x: min(fx, fx - sign * frameW), y: frameY, width: frameW, height: frameH)
            let frame = NSBezierPath(roundedRect: rect, xRadius: pf * 0.012, yRadius: pf * 0.012)
            frame.fill()
            fx -= sign * (frameW + pf * 0.035)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    drawHalf(left: true)
    drawHalf(left: false)

    // The amber cut line running through the gap.
    let cut = NSBezierPath()
    cut.move(to: NSPoint(x: cutSlope / 2 + pf * 0.02, y: -pf * 0.34))
    cut.line(to: NSPoint(x: -cutSlope / 2 - pf * 0.02, y: pf * 0.34))
    cut.lineWidth = max(1.5, pf * 0.035)
    cut.lineCapStyle = .round
    amber.setStroke()
    cut.stroke()

    return rep.representation(using: .png, properties: [:])
}

for (name, px) in sizes {
    guard let data = makePNG(size: px) else { continue }
    try data.write(to: iconset.appendingPathComponent("\(name).png"))
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconset.path, "-o", here.appendingPathComponent("AppIcon.icns").path]
try proc.run()
proc.waitUntilExit()
print("Wrote AppIcon.icns")
