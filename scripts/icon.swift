// Draws the app icon: dark rounded square, a photo card with a play badge.
import AppKit
let out = CommandLine.arguments[1]
for px in [16, 32, 64, 128, 256, 512] {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 0.1, r = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let bg = NSBezierPath(roundedRect: r, xRadius: r.width * 0.225, yRadius: r.width * 0.225)
    NSGradient(starting: NSColor(red: 0.16, green: 0.18, blue: 0.26, alpha: 1),
               ending: NSColor(red: 0.05, green: 0.06, blue: 0.10, alpha: 1))!.draw(in: bg, angle: -90)
    // photo card
    let card = NSRect(x: r.minX + r.width * 0.16, y: r.minY + r.height * 0.24, width: r.width * 0.68, height: r.height * 0.52)
    let cardPath = NSBezierPath(roundedRect: card, xRadius: card.width * 0.08, yRadius: card.width * 0.08)
    NSGradient(starting: NSColor(red: 0.35, green: 0.72, blue: 1.0, alpha: 1),
               ending: NSColor(red: 0.98, green: 0.62, blue: 0.35, alpha: 1))!.draw(in: cardPath, angle: -60)
    // hills
    NSGraphicsContext.current?.saveGraphicsState(); cardPath.addClip()
    let hill = NSBezierPath()
    hill.move(to: NSPoint(x: card.minX, y: card.minY))
    hill.line(to: NSPoint(x: card.minX, y: card.minY + card.height * 0.35))
    hill.curve(to: NSPoint(x: card.maxX, y: card.minY + card.height * 0.25),
               controlPoint1: NSPoint(x: card.minX + card.width * 0.35, y: card.minY + card.height * 0.75),
               controlPoint2: NSPoint(x: card.minX + card.width * 0.6, y: card.minY + card.height * 0.05))
    hill.line(to: NSPoint(x: card.maxX, y: card.minY)); hill.close()
    NSColor(red: 0.12, green: 0.45, blue: 0.32, alpha: 1).setFill(); hill.fill()
    NSGraphicsContext.current?.restoreGraphicsState()
    // play badge
    let d = r.width * 0.30
    let circle = NSRect(x: card.midX - d / 2, y: card.midY - d / 2, width: d, height: d)
    NSColor.white.withAlphaComponent(0.92).setFill(); NSBezierPath(ovalIn: circle).fill()
    let tri = NSBezierPath()
    tri.move(to: NSPoint(x: circle.midX - d * 0.13, y: circle.midY - d * 0.2))
    tri.line(to: NSPoint(x: circle.midX - d * 0.13, y: circle.midY + d * 0.2))
    tri.line(to: NSPoint(x: circle.midX + d * 0.22, y: circle.midY)); tri.close()
    NSColor(red: 0.10, green: 0.12, blue: 0.20, alpha: 1).setFill(); tri.fill()
    NSGraphicsContext.current = nil
    let data = rep.representation(using: .png, properties: [:])!
    let half = px / 2
    if px <= 256 { try! data.write(to: URL(fileURLWithPath: "\(out)/icon_\(px)x\(px).png")) }
    if px >= 32 { try! data.write(to: URL(fileURLWithPath: "\(out)/icon_\(half)x\(half)@2x.png")) }
}
