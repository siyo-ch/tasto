import AppKit

let canvas = NSSize(width: 640, height: 440)

func color(_ hex: Int, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func gradient(_ start: NSColor, _ end: NSColor) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
               colors: [start.cgColor, end.cgColor] as CFArray, locations: nil)!
}

func drawSurface(in context: CGContext) {
    context.drawLinearGradient(gradient(color(0xF3F4F1), color(0xE7EAE4)),
                               start: .zero, end: CGPoint(x: 0, y: canvas.height), options: [])

    func glow(_ tint: NSColor, center: CGPoint, radius: CGFloat) {
        context.drawRadialGradient(gradient(tint, tint.withAlphaComponent(0)),
                                   startCenter: center, startRadius: 0,
                                   endCenter: center, endRadius: radius, options: [])
    }
    glow(color(0xFFFFFF, alpha: 0.48), center: CGPoint(x: 320, y: 125), radius: 340)
    glow(color(0x5B9A62, alpha: 0.035), center: CGPoint(x: 320, y: 440), radius: 320)
}

func stepColor(_ index: Int) -> NSColor {
    let start = color(index < 4 ? 0xB5BEB4 : 0x8BB38F)
    let end = color(index < 4 ? 0x8BB38F : 0x4A8651)
    let t = index < 4 ? CGFloat(index) / 4 : CGFloat(index - 4) / 3
    func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
    return NSColor(srgbRed: mix(start.redComponent, end.redComponent),
                   green: mix(start.greenComponent, end.greenComponent),
                   blue: mix(start.blueComponent, end.blueComponent), alpha: 1)
}

func drawVolumeTrack(in context: CGContext) {
    // All track details use the centerline as their vertical origin.
    context.saveGState()
    defer { context.restoreGState() }
    context.translateBy(x: 0, y: 234)

    let groove = CGRect(x: 243, y: -18, width: 154, height: 36)
    let pill = NSBezierPath(roundedRect: groove, xRadius: 18, yRadius: 18)
    let offsetPill = NSBezierPath(roundedRect: groove.offsetBy(dx: 0, dy: 1),
                                  xRadius: 18, yRadius: 18)

    // The same one-point offset exposes the lower lip and shades the inside top edge.
    color(0xFFFFFF, alpha: 0.85).setFill()
    offsetPill.fill()
    pill.addClip()
    context.drawLinearGradient(gradient(color(0xDCE1DA), color(0xE7EBE5)),
                               start: CGPoint(x: 0, y: groove.minY),
                               end: CGPoint(x: 0, y: groove.maxY), options: [])
    let rim = NSBezierPath(rect: groove)
    rim.append(offsetPill)
    rim.windingRule = .evenOdd
    color(0x1D241E, alpha: 0.08).setFill()
    rim.fill()

    let heights: [CGFloat] = [6, 7.5, 9, 10.5, 12, 13.5, 15, 16.5]
    let width: CGFloat = 5.5
    let gap: CGFloat = 5
    let baseline: CGFloat = 8.5
    for (index, height) in heights.enumerated() {
        let rect = CGRect(x: 261 + CGFloat(index) * (width + gap), y: baseline - height,
                          width: width, height: height)
        let radius = min(width, height) / 2
        stepColor(index).setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    let arrow = NSBezierPath()
    let tip = NSPoint(x: 376, y: 0)
    arrow.move(to: NSPoint(x: 353, y: 0))
    arrow.line(to: tip)
    arrow.move(to: NSPoint(x: 369, y: -7))
    arrow.line(to: tip)
    arrow.line(to: NSPoint(x: 369, y: 7))
    arrow.lineWidth = 2.1
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    color(0x3D6B42).setStroke()
    arrow.stroke()
}

// The system font selects SF Pro's optical size for each point size.
func centeredText(_ string: String, size: CGFloat, weight: NSFont.Weight,
                  ink: Int, tracking: CGFloat = 0, y: CGFloat) {
    let line = NSMutableAttributedString(string: string, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: color(ink)
    ])
    // Exclude trailing tracking when centering the line.
    line.addAttribute(.kern, value: tracking, range: NSRange(location: 0, length: line.length - 1))
    line.draw(at: NSPoint(x: (canvas.width - line.size().width) / 2, y: y))
}

func drawBackground(in context: CGContext) {
    drawSurface(in: context)
    centeredText("TASTO", size: 11.5, weight: .semibold, ink: 0x507F56, tracking: 3.4, y: 50)
    centeredText("Slide to Applications.", size: 28, weight: .bold, ink: 0x1E231F,
                 tracking: -0.65, y: 74)
    drawVolumeTrack(in: context)
    centeredText("Then launch Tasto from Applications", size: 13, weight: .regular,
                 ink: 0x626A64, y: 386)
}

func render(scale: Int, path: String) throws {
    let width = Int(canvas.width) * scale
    let height = Int(canvas.height) * scale
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width,
        pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
        let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw CocoaError(.coderInvalidValue)
    }
    let context = graphics.cgContext
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    drawBackground(in: context)
    NSGraphicsContext.restoreGraphicsState()

    bitmap.size = canvas
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    try png.write(to: URL(fileURLWithPath: path), options: .atomic)
}

guard CommandLine.arguments.count == 3 else {
    fputs("Usage: swift scripts/generate-dmg-bg.swift <out-1x.png> <out-2x.png>\n", stderr)
    exit(2)
}
try render(scale: 1, path: CommandLine.arguments[1])
try render(scale: 2, path: CommandLine.arguments[2])
