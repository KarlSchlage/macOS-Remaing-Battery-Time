// Renders the Battery Time app icon: swift icon/make-icon.swift icon/AppIcon.icns
import Cocoa

func render(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let t = NSAffineTransform(); t.scale(by: s); t.concat()

    // macOS icon grid: 824 pt rounded square centred on a 1024 canvas. No baked-in shadow or
    // highlights: the system adds its own (HIG, App icons › Visual effects).
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    NSGradient(starting: NSColor(srgbRed: 0.33, green: 0.86, blue: 0.45, alpha: 1),
               ending: NSColor(srgbRed: 0.10, green: 0.62, blue: 0.28, alpha: 1))!
        .draw(in: NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185), angle: -90)

    // Battery: translucent body and nub, solid charge level (filled, overlapping shapes, no text)
    let body = NSRect(x: 180, y: 475, width: 560, height: 280)
    NSColor.white.withAlphaComponent(0.38).setFill()
    NSBezierPath(roundedRect: body, xRadius: 92, yRadius: 92).fill()
    NSBezierPath(roundedRect: NSRect(x: 752, y: 560, width: 44, height: 110), xRadius: 22, yRadius: 22).fill()
    NSColor.white.setFill()
    let inner = body.insetBy(dx: 36, dy: 36)
    NSBezierPath(roundedRect: NSRect(x: inner.minX, y: inner.minY, width: inner.width * 0.6, height: inner.height),
                 xRadius: 56, yRadius: 56).fill()

    // Clock face overlapping the battery: time left
    let c = NSPoint(x: 680, y: 425), r: CGFloat = 165
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)).fill()
    let hands = NSBezierPath()
    hands.move(to: NSPoint(x: c.x, y: c.y + 100))
    hands.line(to: c)
    hands.line(to: NSPoint(x: c.x + 66, y: c.y - 38))
    hands.lineWidth = 34; hands.lineCapStyle = .round; hands.lineJoinStyle = .round
    NSColor(srgbRed: 0.10, green: 0.62, blue: 0.28, alpha: 1).setStroke()
    hands.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.icns"
let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(pt)x\(pt).png" : "icon_\(pt)x\(pt)@2x.png"
        try! render(pt * scale).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", out]
try! p.run(); p.waitUntilExit()
try! render(1024).representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: (out as NSString).deletingPathExtension + ".png"))
print("Wrote \(out)")
