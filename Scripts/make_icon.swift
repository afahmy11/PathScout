// Draws the PathScout app icon (1024x1024 PNG). Usage: swift make_icon.swift out.png
import AppKit

let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
    let inset = rect.insetBy(dx: 80, dy: 80)
    let shape = NSBezierPath(roundedRect: inset, xRadius: 190, yRadius: 190)
    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.shadowBlurRadius = 24
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.set()
    NSColor.white.setFill()
    shape.fill()
    NSGraphicsContext.current?.restoreGraphicsState()

    let gradient = NSGradient(colors: [
        NSColor(red: 0.05, green: 0.55, blue: 0.62, alpha: 1),
        NSColor(red: 0.10, green: 0.30, blue: 0.70, alpha: 1),
    ])!
    gradient.draw(in: shape, angle: -70)

    // Dotted trail across the icon.
    let trail = NSBezierPath()
    trail.move(to: NSPoint(x: 230, y: 300))
    trail.curve(to: NSPoint(x: 780, y: 720), controlPoint1: NSPoint(x: 520, y: 230), controlPoint2: NSPoint(x: 470, y: 760))
    trail.lineWidth = 26
    trail.lineCapStyle = .round
    trail.setLineDash([2, 58], count: 2, phase: 0)
    NSColor.white.withAlphaComponent(0.55).setStroke()
    trail.stroke()

    let config = NSImage.SymbolConfiguration(pointSize: 430, weight: .regular)
        .applying(.init(paletteColors: [.white]))
    if let folder = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        let s = folder.size
        folder.draw(in: NSRect(x: (size - s.width) / 2, y: (size - s.height) / 2 - 10, width: s.width, height: s.height))
    }
    let pinConfig = NSImage.SymbolConfiguration(pointSize: 230, weight: .bold)
        .applying(.init(paletteColors: [NSColor(red: 1, green: 0.62, blue: 0.15, alpha: 1)]))
    if let pin = NSImage(systemSymbolName: "location.north.circle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(pinConfig) {
        let s = pin.size
        pin.draw(in: NSRect(x: 600, y: 170, width: s.width, height: s.height))
    }
    return true
}
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
