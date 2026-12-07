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

    // macOS icon grid: 824 pt rounded square centred on a 1024 canvas, with a soft drop shadow
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
    shadow.shadowBlurRadius = 20 * s
    shadow.set()
    NSColor.black.setFill(); tilePath.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: NSColor(calibratedRed: 0.16, green: 0.17, blue: 0.20, alpha: 1),
               ending: NSColor(calibratedRed: 0.05, green: 0.05, blue: 0.07, alpha: 1))!
        .draw(in: tilePath, angle: -90)

    // Battery outline, nub and green charge level
    let body = NSRect(x: 214, y: 470, width: 540, height: 270)
    let outline = NSBezierPath(roundedRect: body, xRadius: 78, yRadius: 78)
    outline.lineWidth = 30
    NSColor.white.withAlphaComponent(0.9).setStroke(); outline.stroke()
    NSColor.white.withAlphaComponent(0.9).setFill()
    NSBezierPath(roundedRect: NSRect(x: 774, y: 555, width: 36, height: 100), xRadius: 18, yRadius: 18).fill()
    let inner = body.insetBy(dx: 38, dy: 38)
    let level = NSRect(x: inner.minX, y: inner.minY, width: inner.width * 0.72, height: inner.height)
    NSGradient(starting: NSColor(calibratedRed: 0.40, green: 0.90, blue: 0.45, alpha: 1),
               ending: NSColor(calibratedRed: 0.18, green: 0.74, blue: 0.32, alpha: 1))!
        .draw(in: NSBezierPath(roundedRect: level, xRadius: 42, yRadius: 42), angle: -90)

    // Remaining time
    let font = NSFont.monospacedDigitSystemFont(ofSize: 215, weight: .semibold)
    let text = NSAttributedString(string: "1:54", attributes: [.font: font, .foregroundColor: NSColor.white, .kern: -4])
    let w = text.size().width
    text.draw(at: NSPoint(x: 512 - w / 2, y: 190))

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
