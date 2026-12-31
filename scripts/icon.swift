import AppKit

// The same four bars as the CPUI header, drawn at every native icon resolution.
let destination = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let n = size * scale
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
            bitsPerPixel: 0)!
        let drawing = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = drawing
        let factor = CGFloat(n) / 1024
        drawing.cgContext.scaleBy(x: factor, y: factor)
        let bg = NSBezierPath(
            roundedRect: NSRect(x: 92, y: 92, width: 840, height: 840), xRadius: 194, yRadius: 194)
        let gradient = NSGradient(
            starting: NSColor(srgbRed: 0.16, green: 0.26, blue: 0.46, alpha: 1),
            ending: NSColor(srgbRed: 0.07, green: 0.09, blue: 0.15, alpha: 1))!
        gradient.draw(in: bg, angle: -90)
        NSColor.white.withAlphaComponent(0.15).setStroke()
        bg.lineWidth = 6
        bg.stroke()
        for (i, h) in [224.0, 450.0, 315.0, 536.0].enumerated() {
            let bar = NSBezierPath(
                roundedRect: NSRect(x: 243 + CGFloat(i) * 145, y: 512 - h / 2, width: 103, height: h),
                xRadius: 50, yRadius: 50)
            let top =
                i == 3
                ? NSColor(srgbRed: 0.54, green: 1, blue: 0.91, alpha: 1)
                : NSColor(srgbRed: 0.52, green: 0.79, blue: 1, alpha: 1)
            let end =
                i == 3
                ? NSColor(srgbRed: 0.15, green: 0.79, blue: 0.67, alpha: 1)
                : NSColor(srgbRed: 0.22, green: 0.48, blue: 0.98, alpha: 1)
            NSGradient(starting: top, ending: end)!.draw(in: bar, angle: -90)
        }
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        let url = destination.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }
}
