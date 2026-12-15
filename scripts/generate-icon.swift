#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

/// Procedurally renders the VolKey macOS App Icon:
/// Anodized silver-titanium chassis + recessed precision slot + tactile matte graphite keycap
/// + crisp geometric white speaker + razor-sharp Signal Vermilion acoustic arcs (zero neon blur).
func renderIcon(size: Int) -> NSImage {
    let s = CGFloat(size)
    let image = NSImage(size: NSSize(width: s, height: s))
    image.lockFocus()

    guard let ctx = NSGraphicsContext.current?.cgContext else {
        image.unlockFocus()
        return image
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let colorSpace = CGColorSpaceCreateDeviceRGB()

    // macOS icon safe canvas (~9.8% margin, 22.5% corner radius)
    let inset = s * 0.098
    let baseRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let baseRadius = baseRect.width * 0.225
    let basePath = CGPath(roundedRect: baseRect, cornerWidth: baseRadius, cornerHeight: baseRadius, transform: nil)

    // 1. Soft macOS outer drop shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.022),
        blur: s * 0.042,
        color: NSColor(calibratedRed: 0.06, green: 0.08, blue: 0.14, alpha: 0.30).cgColor
    )
    ctx.addPath(basePath)
    ctx.setFillColor(NSColor(calibratedRed: 0.92, green: 0.93, blue: 0.95, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Machined Satin Anodized Titanium-Silver Chassis
    ctx.saveGState()
    ctx.addPath(basePath)
    ctx.clip()

    let chassisColors = [
        NSColor(calibratedRed: 0.975, green: 0.978, blue: 0.985, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.915, green: 0.924, blue: 0.942, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.845, green: 0.858, blue: 0.885, alpha: 1.0).cgColor
    ] as CFArray
    if let chassisGrad = CGGradient(colorsSpace: colorSpace, colors: chassisColors, locations: [0.0, 0.58, 1.0]) {
        ctx.drawLinearGradient(
            chassisGrad,
            start: CGPoint(x: s * 0.5, y: baseRect.maxY),
            end: CGPoint(x: s * 0.5, y: baseRect.minY),
            options: []
        )
    }

    // Subtle top-down studio light band (clean linear, zero radial spot artifact)
    let sheenColors = [
        NSColor(calibratedWhite: 1.0, alpha: 0.42).cgColor,
        NSColor(calibratedWhite: 1.0, alpha: 0.0).cgColor
    ] as CFArray
    if let sheenGrad = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            sheenGrad,
            start: CGPoint(x: s * 0.5, y: baseRect.maxY),
            end: CGPoint(x: s * 0.5, y: baseRect.maxY - baseRect.height * 0.32),
            options: []
        )
    }

    // Crisp outer specular rim & subtle bottom shade
    ctx.addPath(basePath)
    ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.88).cgColor)
    ctx.setLineWidth(max(1.2, s * 0.012))
    ctx.strokePath()
    ctx.restoreGState()

    // Outer micro-hairline edge for definition on light wallpapers
    ctx.saveGState()
    ctx.addPath(basePath)
    ctx.setStrokeColor(NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.13).cgColor)
    ctx.setLineWidth(max(0.8, s * 0.004))
    ctx.strokePath()
    ctx.restoreGState()

    // 3. Recessed CNC Keycap Socket Well (exact concentric radius r = R - p)
    let wellMargin = baseRect.width * 0.145
    let wellRect = baseRect.insetBy(dx: wellMargin, dy: wellMargin)
    let wellRadius = max(4.0, baseRadius - wellMargin)
    let wellPath = CGPath(roundedRect: wellRect, cornerWidth: wellRadius, cornerHeight: wellRadius, transform: nil)

    ctx.saveGState()
    ctx.addPath(wellPath)
    ctx.clip()
    let wellColors = [
        NSColor(calibratedRed: 0.74, green: 0.76, blue: 0.80, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.87, green: 0.89, blue: 0.92, alpha: 1.0).cgColor
    ] as CFArray
    if let wellGrad = CGGradient(colorsSpace: colorSpace, colors: wellColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            wellGrad,
            start: CGPoint(x: wellRect.midX, y: wellRect.maxY),
            end: CGPoint(x: wellRect.midX, y: wellRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // Crisp rim catch around the recessed socket
    ctx.saveGState()
    ctx.addPath(wellPath)
    ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.65).cgColor)
    ctx.setLineWidth(max(0.8, s * 0.005))
    ctx.strokePath()
    ctx.restoreGState()

    // 4. Sculpted Tactile Matte Graphite Keycap (Skirt + Top Face strictly concentric)
    let skirtInset = s * 0.016
    let skirtRect = wellRect.insetBy(dx: skirtInset, dy: skirtInset)
    let skirtRadius = max(4.0, wellRadius - skirtInset)
    let skirtPath = CGPath(roundedRect: skirtRect, cornerWidth: skirtRadius, cornerHeight: skirtRadius, transform: nil)

    // Keycap contact + soft drop shadow into the aluminum well
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.022),
        blur: s * 0.032,
        color: NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.12, alpha: 0.45).cgColor
    )
    ctx.addPath(skirtPath)
    ctx.setFillColor(NSColor(calibratedRed: 0.098, green: 0.114, blue: 0.150, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Elevated keycap top face strictly inside the skirt (visible machined bottom lip, crisp top chamfer)
    let bottomLip = s * 0.030
    let topEdgeInset = s * 0.008
    let sideInset = s * 0.011
    let capRect = CGRect(
        x: skirtRect.minX + sideInset,
        y: skirtRect.minY + bottomLip,
        width: skirtRect.width - sideInset * 2,
        height: skirtRect.height - bottomLip - topEdgeInset
    )
    let capRadius = max(4.0, skirtRadius - sideInset)
    let capPath = CGPath(roundedRect: capRect, cornerWidth: capRadius, cornerHeight: capRadius, transform: nil)

    ctx.saveGState()
    ctx.addPath(capPath)
    ctx.clip()

    // 001 Tactile Slate Face (#3E4656 -> #222836)
    let capColors = [
        NSColor(calibratedRed: 0.255, green: 0.285, blue: 0.348, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.145, green: 0.168, blue: 0.220, alpha: 1.0).cgColor
    ] as CFArray
    if let capGrad = CGGradient(colorsSpace: colorSpace, colors: capColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            capGrad,
            start: CGPoint(x: capRect.midX, y: capRect.maxY),
            end: CGPoint(x: capRect.midX, y: capRect.minY),
            options: []
        )
    }

    // Overhead keycap chamfer highlight stroke
    ctx.addPath(capPath)
    ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.20).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.007))
    ctx.strokePath()
    ctx.restoreGState()

    // 5. Crisp Soft-Cornered Geometric White Speaker + Signal Vermilion Acoustic Waves
    let cx = capRect.midX
    let cy = capRect.midY
    let unit = capRect.width

    let bodyLeft = cx - unit * 0.275
    let bodyRight = cx - unit * 0.140
    let bodyHalfH = unit * 0.090
    let coneRight = cx - unit * 0.010
    let coneHalfH = unit * 0.202
    let cornerR = unit * 0.022

    let pts = [
        CGPoint(x: bodyLeft, y: cy - bodyHalfH),
        CGPoint(x: bodyRight, y: cy - bodyHalfH),
        CGPoint(x: coneRight, y: cy - coneHalfH),
        CGPoint(x: coneRight, y: cy + coneHalfH),
        CGPoint(x: bodyRight, y: cy + bodyHalfH),
        CGPoint(x: bodyLeft, y: cy + bodyHalfH)
    ]

    let speakerPath = CGMutablePath()
    let midStart = CGPoint(x: (pts[5].x + pts[0].x) / 2, y: (pts[5].y + pts[0].y) / 2)
    speakerPath.move(to: midStart)
    for i in 0..<pts.count {
        let current = pts[i]
        let next = pts[(i + 1) % pts.count]
        speakerPath.addArc(tangent1End: current, tangent2End: next, radius: cornerR)
    }
    speakerPath.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.005),
        blur: s * 0.009,
        color: NSColor(calibratedWhite: 0.0, alpha: 0.26).cgColor
    )
    ctx.addPath(speakerPath)
    ctx.setFillColor(NSColor(calibratedRed: 0.968, green: 0.972, blue: 0.982, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Two clean concentric Matcha Botanical Sage acoustic waves (calm, refined, zero neon blur)
    let waveOrigin = CGPoint(x: cx + unit * 0.014, y: cy)
    let waveSpecs: [(radius: CGFloat, color: NSColor)] = [
        (unit * 0.128, NSColor(calibratedRed: 0.420, green: 0.690, blue: 0.451, alpha: 1.0)),
        (unit * 0.236, NSColor(calibratedRed: 0.420, green: 0.690, blue: 0.451, alpha: 0.80))
    ]

    for spec in waveSpecs {
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -s * 0.004),
            blur: s * 0.008,
            color: NSColor(calibratedWhite: 0.0, alpha: 0.24).cgColor
        )
        ctx.setStrokeColor(spec.color.cgColor)
        ctx.setLineWidth(max(1.5, unit * 0.068))
        ctx.setLineCap(.round)
        ctx.addArc(
            center: waveOrigin,
            radius: spec.radius,
            startAngle: -CGFloat.pi * 0.31,
            endAngle: CGFloat.pi * 0.31,
            clockwise: false
        )
        ctx.strokePath()
        ctx.restoreGState()
    }

    image.unlockFocus()
    return image
}

func savePNG(_ image: NSImage, to url: URL, pixelSize: Int) throws {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "IconGen", code: 1)
    }

    rep.size = NSSize(width: pixelSize, height: pixelSize)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 2)
    }
    try pngData.write(to: url)
}

let rootDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let resourcesDir = rootDir.appendingPathComponent("Resources")
let iconsetDir = FileManager.default.temporaryDirectory.appendingPathComponent("VolKeyAppIcon.iconset")
try? FileManager.default.removeItem(at: iconsetDir)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

let variants: [(name: String, px: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for variant in variants {
    let img = renderIcon(size: variant.px)
    try savePNG(img, to: iconsetDir.appendingPathComponent(variant.name), pixelSize: variant.px)
}

// Also export a preview PNG if --preview <path> is supplied
if let idx = CommandLine.arguments.firstIndex(of: "--preview"), idx + 1 < CommandLine.arguments.count {
    let previewURL = URL(fileURLWithPath: CommandLine.arguments[idx + 1])
    let img512 = renderIcon(size: 512)
    try savePNG(img512, to: previewURL, pixelSize: 512)
}

let icnsURL = resourcesDir.appendingPathComponent("AppIcon.icns")
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsURL.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
try? FileManager.default.removeItem(at: iconsetDir)
print("Generated \(icnsURL.path)")
