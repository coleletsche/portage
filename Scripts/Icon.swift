import AppKit

let output = URL(fileURLWithPath: ".build/Portage.iconset")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
    NSColor(srgbRed: r/255, green: g/255, blue: b/255, alpha: 1)
}
func rounded(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = points * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let factor = CGFloat(px)/1024
        NSGraphicsContext.current!.cgContext.scaleBy(x: factor, y: factor)
        let tile = rounded(80, 80, 864, 864, 204)
        NSGradient(starting: color(0, 79, 92), ending: color(27, 205, 176))!.draw(in: tile, angle: 74)
        color(3, 79, 80).setFill()
        rounded(211, 210, 602, 203, 78).fill()
        NSGradient(starting: color(178, 233, 225), ending: .white)!.draw(in: rounded(211, 240, 602, 181, 72), angle: 90)
        color(8, 106, 110).setFill()
        rounded(294, 311, 214, 39, 20).fill()
        rounded(663, 301, 59, 59, 30).fill()
        let arrow = NSBezierPath()
        arrow.move(to: CGPoint(x: 512, y: 770))
        arrow.line(to: CGPoint(x: 512, y: 513))
        arrow.move(to: CGPoint(x: 369, y: 646))
        arrow.line(to: CGPoint(x: 512, y: 503))
        arrow.line(to: CGPoint(x: 655, y: 646))
        arrow.lineWidth = 84
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        NSColor.white.setStroke()
        arrow.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)" + (scale == 1 ? "" : "@2x") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}
