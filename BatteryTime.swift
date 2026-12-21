import Cocoa
import IOKit
import IOKit.ps
import ServiceManagement
import SwiftUI

// MARK: - Battery data

struct BatteryInfo {
    var percent: Int = 0
    var isCharging = false
    var isCharged = false
    var onAC = false
    var minutesToEmpty: Int? = nil   // nil = macOS still calculating
    var minutesToFull: Int? = nil
    var health: String? = nil        // "Good", "Fair", "Poor"…

    static func read() -> BatteryInfo {
        var info = BatteryInfo()
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return info }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            info.percent = max > 0 ? Int((Double(cur) / Double(max) * 100).rounded()) : cur
            info.isCharging = d[kIOPSIsChargingKey] as? Bool ?? false
            info.isCharged = d[kIOPSIsChargedKey] as? Bool ?? false
            info.onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            if let t = d[kIOPSTimeToEmptyKey] as? Int, t > 0 { info.minutesToEmpty = t }
            if let t = d[kIOPSTimeToFullChargeKey] as? Int, t > 0 { info.minutesToFull = t }
            info.health = d[kIOPSBatteryHealthKey] as? String
        }
        // On battery, use our own awake-time estimate instead of macOS's
        if info.onAC {
            DrainTracker.shared.reset()
        } else if let charge = batteryCharge() {
            DrainTracker.shared.sample(drawing: charge.drawing)
            if let m = DrainTracker.shared.minutesLeft(mAh: charge.mAh) { info.minutesToEmpty = m }
        }
        return info
    }
}

/// Cycle count and maximum capacity from the battery controller.
func batteryCondition() -> (cycles: Int, maxCapacity: Int)? {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    func prop(_ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    let data = prop("BatteryData") as? [String: Any] ?? [:]   // newer Macs nest the details here
    func int(_ key: String) -> Int? { prop(key) as? Int ?? data[key] as? Int }
    guard let cycles = int("CycleCount"), let design = int("DesignCapacity"), design > 0,
          let raw = int("AppleRawMaxCapacity") ?? int("NominalChargeCapacity") else { return nil }
    return (cycles, min(100, Int((Double(raw) / Double(design) * 100).rounded())))
}

/// The charge limit set in Battery settings (e.g. 80), read from powerd's charging policy.
/// Undocumented by Apple, so any surprise just means "no limit shown".
/// Charge left in mAh and the current being drawn right now (mA, positive while draining), straight from the battery.
func batteryCharge() -> (mAh: Int, drawing: Int?)? {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    func prop(_ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    let data = prop("BatteryData") as? [String: Any] ?? [:]   // newer Macs nest the details here
    func int(_ key: String) -> Int? { (prop(key) as? NSNumber)?.intValue ?? (data[key] as? NSNumber)?.intValue }
    guard let mAh = int("AppleRawCurrentCapacity") ?? int("RemainingCapacity"), mAh > 0 else { return nil }
    let amps = int("InstantAmperage") ?? int("Amperage")   // negative while discharging
    return (mAh, amps.flatMap { $0 < 0 ? -$0 : nil })
}

/// Works out time left from how fast the battery actually drains while the Mac is awake.
/// macOS averages over everything since you unplugged, sleep included, so after a night asleep
/// on battery it can say 20 hours when 2 are left.
final class DrainTracker {
    static let shared = DrainTracker()
    private var lastSample: Date?
    private(set) var drainRate: Double?            // mA, averaged over recent awake time
    private let smoothing: TimeInterval = 15 * 60  // recent use counts most; ~15 min memory

    init() {
        // pick up the average from just before a relaunch (an update, a crash), if it's recent
        let d = UserDefaults.standard
        if let saved = d.object(forKey: "drainRateTime") as? Date, Date().timeIntervalSince(saved) < 10 * 60 {
            drainRate = d.object(forKey: "drainRate") as? Double
        }
    }

    private func save() {
        UserDefaults.standard.set(drainRate, forKey: "drainRate")
        UserDefaults.standard.set(Date(), forKey: "drainRateTime")
    }

    /// Forget everything (plugged in): the next unplug starts fresh.
    func reset() {
        lastSample = nil
        if drainRate != nil { drainRate = nil; UserDefaults.standard.removeObject(forKey: "drainRateTime") }
    }

    /// The Mac slept or woke: don't let the gap count, but keep the average learned so far.
    func pause() { lastSample = nil }

    /// `drawing` is the current the battery measures right now (mA, positive while draining).
    func sample(drawing: Int?) {
        guard let drawing, drawing > 0 else { return }
        let now = Date()
        guard let prev = lastSample else {
            lastSample = now
            if drainRate == nil { drainRate = Double(drawing) }
            return
        }
        let dt = now.timeIntervalSince(prev)
        if dt < 20 { return }                 // too soon for a new sample
        lastSample = now
        guard dt < 180 else { return }        // a gap (sleep): don't count it
        let weight = 1 - exp(-dt / smoothing) // time-weighted moving average
        drainRate = drainRate.map { $0 + weight * (Double(drawing) - $0) } ?? Double(drawing)
        save()
    }

    func minutesLeft(mAh: Int) -> Int? {
        guard let r = drainRate, r > 20 else { return nil }
        return Int((Double(mAh) / r * 60).rounded())
    }
}

func chargeLimit() -> Int? {
    guard let prefs = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.powerd.charging.plist"),
          let data = prefs["policies"] as? Data,
          let archive = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          let objects = archive["$objects"] as? [Any] else { return nil }
    return objects.compactMap { o -> Int? in
        guard let policy = o as? [String: Any], let limit = policy["soclimit"] as? Int,
              (policy["terminated"] as? Bool) != true, limit > 0, limit < 100 else { return nil }
        return limit
    }.min()
}

/// Apple's private PowerUI client, used for "Charge to Full Now" (the same call the macOS battery
/// menu makes). Loaded at runtime so a future macOS without it just hides the menu item.
enum SmartCharge {
    private static let client: AnyObject? = {
        guard dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI", RTLD_NOW) != nil,
              let cls = NSClassFromString("PowerUISmartChargeClient") as? NSObject.Type else { return nil }
        let sel = NSSelectorFromString("initWithClientName:")
        guard cls.instancesRespond(to: sel), let raw = cls.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let imp = class_getMethodImplementation(cls, sel) else { return nil }
        typealias Init = @convention(c) (AnyObject, Selector, NSString) -> AnyObject?
        return unsafeBitCast(imp, to: Init.self)(raw, sel, "BatteryTime")
    }()

    // temporarilyDisableMCL: lifts the manual charge limit (Battery Settings → Charge Limit) for this
    // charge, which is what the macOS menu's "Charge to Full Now" does.
    private static let selector = NSSelectorFromString("temporarilyDisableMCL:")

    static var isAvailable: Bool { client?.responds(to: selector) == true }

    /// Lifts the charge limit until the charger is unplugged. Returns an error message on failure.
    static func chargeToFullNow() -> String? {
        let sel = selector
        guard let client, client.responds(to: sel), let imp = class_getMethodImplementation(type(of: client), sel)
        else { return "This version of macOS doesn't offer it." }
        typealias Call = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>) -> ObjCBool
        var err: NSError?
        let ok = unsafeBitCast(imp, to: Call.self)(client, sel, &err)
        return ok.boolValue ? nil : (err?.localizedDescription ?? "macOS refused the request.")
    }
}

/// Minutes until charging stops: macOS estimates time to 100 %, so scale it down to the limit.
func minutesToChargeTarget(_ b: BatteryInfo, limit: Int?) -> Int? {
    guard let m = b.minutesToFull else { return nil }
    guard let limit, b.percent < limit, b.percent < 100 else { return m }
    return max(1, Int((Double(m) * Double(limit - b.percent) / Double(100 - b.percent)).rounded()))
}

var isLowPowerOn: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }

/// 114 -> "1:54", 34 -> "34"
func format(_ minutes: Int) -> String {
    minutes >= 60 ? String(format: "%d:%02d", minutes / 60, minutes % 60) : "\(minutes)"
}

func longFormat(_ minutes: Int) -> String {
    let h = minutes / 60, m = minutes % 60
    if h == 0 { return "\(m) min" }
    return m == 0 ? "\(h) h" : "\(h) h \(m) min"
}

// MARK: - Apps using significant energy

struct EnergyApp { let name: String; let path: String; let impact: Double }

/// Samples per-process energy impact with `top` and groups it by app bundle
/// (so "Microsoft Edge Helper (Renderer)" counts toward Microsoft Edge).
final class EnergySampler {
    private var history: [[String: (path: String, impact: Double)]] = []
    private let queue = DispatchQueue(label: "energy")
    private(set) var significant: [EnergyApp] = []
    static let threshold = 20.0   // average energy impact over ~1.5 minutes
    var onUpdate: (() -> Void)?

    func sample() {
        queue.async { [weak self] in
            guard let self, let out = Self.runTop() else { return }
            var byApp: [String: (path: String, impact: Double)] = [:]
            for line in out.split(separator: "\n") {
                let cols = line.split(separator: " ", omittingEmptySubsequences: true)
                guard cols.count >= 2, let pid = Int32(cols[0]), let power = Double(cols[1]),
                      power > 0, pid != getpid(), let app = Self.appBundle(for: pid) else { continue }
                byApp[app.name, default: (app.path, 0)].impact += power
            }
            self.history.append(byApp)
            if self.history.count > 3 { self.history.removeFirst() }
            var totals: [String: (path: String, impact: Double)] = [:]
            for s in self.history { for (k, v) in s { totals[k, default: (v.path, 0)].impact += v.impact } }
            let n = Double(self.history.count)
            let result = totals.map { EnergyApp(name: $0.key, path: $0.value.path, impact: $0.value.impact / n) }
                .filter { $0.impact >= Self.threshold }
                .sorted { $0.impact > $1.impact }
            DispatchQueue.main.async { self.significant = result; self.onUpdate?() }
        }
    }

    private static func runTop() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        // two samples: the first one has no power figures yet
        p.arguments = ["-l", "2", "-s", "1", "-o", "power", "-stats", "pid,power", "-n", "40"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let s = String(data: data, encoding: .utf8),
              let last = s.range(of: "PID", options: .backwards) else { return nil }
        return String(s[last.upperBound...])
    }

    /// Outermost .app bundle the process lives in, skipping macOS system processes.
    private static func appBundle(for pid: Int32) -> (name: String, path: String)? {
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        let path = String(cString: buf)
        guard !path.hasPrefix("/System/Library/"), !path.hasPrefix("/usr/"),
              let r = path.range(of: ".app/") else { return nil }
        let bundle = String(path[..<r.lowerBound]) + ".app"
        let name = FileManager.default.displayName(atPath: bundle).replacingOccurrences(of: ".app", with: "")
        return (name, bundle)
    }
}

// MARK: - Menu bar icon

/// Battery drawn like the macOS one, with the percentage inside.
/// The remaining-time text is drawn into the same image (not as the button's title), so that, like
/// the battery, it is laid out per display: a menu bar on an inactive Retina screen is drawn at 2x
/// even when the status item's own window is on a 1x screen.
let timeFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
let timeGap: CGFloat = 6.4   // from the nub to the text origin, measured against the old title layout

func batteryImage(_ b: BatteryInfo, lowPower: Bool, time: String = "") -> NSImage {
    // whole points, measured from the macOS icon, so edges stay sharp on 1× displays
    let bodyW: CGFloat = 23, bodyH: CGFloat = 12, nubW: CGFloat = 1.5, gap: CGFloat = 1
    // 2 pt of empty space above the battery: when the menu bar centres the image, the battery
    // lands 1 pt lower, level with the macOS icon
    // width rounded up to whole points: a half-point width makes the menu bar place the image
    // on a half pixel, which blurs every edge on 1x screens
    let timeWidth = time.isEmpty ? 0 : (time as NSString).size(withAttributes: [.font: timeFont]).width
    let batteryW = (bodyW + gap + nubW).rounded(.up)
    let size = NSSize(width: time.isEmpty ? batteryW : (bodyW + gap + nubW + timeGap + timeWidth).rounded(.up), height: bodyH + 2)
    // Like the macOS icon: yellow in Low Power (even while charging), red when low,
    // otherwise the plain menu bar colour. Charging adds a bolt instead of a colour.
    let fillColor: NSColor? = lowPower ? .systemYellow
        : (!b.onAC && b.percent <= 10) ? .systemRed
        : nil   // nil = plain template image that follows the menu bar colour
    let template = fillColor == nil

    let img = NSImage(size: size, flipped: false) { _ in
        // The menu bar centres the image, but rounds differently per display: measured against the
        // macOS icon, the battery must sit 1 pt lower on 1x screens and dead centre on Retina.
        // This handler runs separately for each scale, so ask the context which one this is.
        let scale = NSGraphicsContext.current.map { abs($0.cgContext.userSpaceToDeviceSpaceTransform.a) } ?? 2
        if scale >= 1.5 {   // Retina: lift the battery 1 pt, into the middle of the image
            let t = NSAffineTransform(); t.translateX(by: 0, yBy: 1); t.concat()
        }
        let body = NSRect(x: 0, y: 0, width: bodyW, height: bodyH)
        let bodyPath = NSBezierPath(roundedRect: body, xRadius: 4, yRadius: 4)
        let level = CGFloat(max(0, min(100, b.percent))) / 100
        let fillRect = NSRect(x: 0, y: 0, width: bodyW * level, height: bodyH)
        let text = "\(b.percent)" as NSString
        // macOS uses semibold digits; on 1x screens they render heavier, so medium matches there
        let three = b.percent >= 100   // "100" gets its own measured layout: smaller digits and bolt
        let font = NSFont.systemFont(ofSize: three ? (scale >= 1.5 ? 9 : 9) : (scale >= 1.5 ? 10.5 : 11),
                                    weight: scale >= 1.5 ? .semibold : .medium)

        let bolt = b.isCharging
        let retina = scale >= 1.5
        let boltW: CGFloat = retina ? 5.6 : 5, textAreaW = bolt ? bodyW - boltW - 1 : bodyW

        /// Percentage, plus a charging bolt to its right.
        func drawText(_ color: NSColor) {
            // Retina digits measured from the macOS icon: 10.5 pt, set 0.9 pt tighter, centred at 8.5 pt
            // (when charging) and ¼ pt below the battery's centre
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .kern: retina ? (three ? 0 : -0.9) : -0.5]
            let ts = text.size(withAttributes: attrs)
            // centre the digits' cap height, not the whole line box
            let x = retina && bolt ? (three ? 9.5 : 8.5) - ts.width / 2 : (textAreaW - ts.width) / 2 + (bolt ? (three ? 0 : 2) : 0)   // 1x offset measured in the menu bar
            text.draw(at: NSPoint(x: x, y: (bodyH - font.capHeight) / 2 + font.descender + (retina ? -0.25 : 0)), withAttributes: attrs)
            guard bolt else { return }
            if retina, let sym = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 20, weight: .heavy)) {
                // Retina: Apple's bolt symbol, stretched to the macOS battery's bolt (5.2 x 8.6 pt, right
                // edge 2.4 pt in; measured in pixels). The symbol box has fixed margins around the glyph.
                let gw: CGFloat = three ? 4.2 : 5.2, gh: CGFloat = three ? 6.8 : 8.6
                let boxW = gw / (1 - 0.124 - 0.133), boxH = gh / (1 - 0.17)
                let r = NSRect(x: bodyW - (three ? 1.1 : 2.4) - gw - 0.124 * boxW, y: (bodyH - boxH) / 2 + (three ? 0.1 : 0), width: boxW, height: boxH)
                // render the tinted bolt into its own bitmap right now; a lazily drawn image would
                // inherit the cut-out operation below and come out faint in the menu bar
                let px = 8
                let bmp = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(r.width * CGFloat(px)), pixelsHigh: Int(r.height * CGFloat(px)),
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                bmp.size = r.size
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bmp)
                sym.draw(in: NSRect(origin: .zero, size: r.size))
                color.set(); NSRect(origin: .zero, size: r.size).fill(using: .sourceIn)
                NSGraphicsContext.restoreGraphicsState()
                let tinted = NSImage(size: r.size); tinted.addRepresentation(bmp)
                // draw with the context's current operation, so in the template version it is cut out
                tinted.draw(in: r, from: .zero, operation: NSGraphicsContext.current?.compositingOperation ?? .sourceOver, fraction: 1)
                return
            }
            // 1x: a symbol this small blurs away; this simple bolt matches the macOS pixels there
            // at 100 % macOS draws it 1 pt further right and 1 pt shorter (measured)
            let r = three ? NSRect(x: bodyW - boltW - 0.5, y: 2, width: boltW, height: bodyH - 5)
                          : NSRect(x: bodyW - boltW - 1.5, y: 2, width: boltW, height: bodyH - 4)
            let pts: [(CGFloat, CGFloat)] = [(0.65, 1), (0, 0.42), (0.45, 0.42), (0.35, 0), (1, 0.58), (0.55, 0.58)]
            let path = NSBezierPath()
            for (i, p) in pts.enumerated() {
                let pt = NSPoint(x: r.minX + p.0 * r.width, y: r.minY + p.1 * r.height)
                i == 0 ? path.move(to: pt) : path.line(to: pt)
            }
            path.close()
            color.setFill(); path.fill()
        }

        // nub
        (template ? NSColor.black : NSColor.labelColor).withAlphaComponent(0.6).setFill()
        // nub with a rounded outer end, like the macOS one
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: bodyW + gap, y: 0, width: nubW, height: bodyH).clip()
        NSBezierPath(roundedRect: NSRect(x: bodyW + gap - nubW, y: bodyH / 2 - 2, width: nubW * 2, height: 4),
                     xRadius: nubW, yRadius: nubW).fill()
        NSGraphicsContext.restoreGraphicsState()

        // with Increase Contrast on, cut the digits out completely for the strongest edge
        let knockout: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0.85
        NSGraphicsContext.saveGraphicsState()
        bodyPath.addClip()
        if template {
            NSColor.black.withAlphaComponent(0.45).setFill(); body.fill()     // empty part
            NSColor.black.setFill(); fillRect.fill()                          // charged part
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            // number (and bolt) cut out of the battery, but only 85 %: like macOS, a hint of the
            // white stays, so the digits look filled rather than see-through (measured on Retina)
            drawText(NSColor.black.withAlphaComponent(knockout))
        } else {
            NSColor.labelColor.withAlphaComponent(0.3).setFill(); body.fill()
            fillColor!.setFill(); fillRect.fill()
            drawText(NSColor.black.withAlphaComponent(knockout))
        }
        NSGraphicsContext.restoreGraphicsState()

        // remaining time, its digits centred on the battery
        if !time.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [.font: timeFont,
                                                        .foregroundColor: template ? NSColor.black : NSColor.labelColor]
            let baseline = bodyH / 2 - timeFont.capHeight / 2
            (time as NSString).draw(at: NSPoint(x: bodyW + gap + nubW + timeGap, y: baseline + timeFont.descender), withAttributes: attrs)
        }
        return true
    }
    img.isTemplate = template
    return img
}

// MARK: - Control Center style toggle

/// A round icon button with a label, like the Low Power toggle in the macOS battery menu.
final class ToggleRowView: NSView {
    private let isOn: Bool
    private let onClick: () -> Void
    private let circle = NSView()
    private var hovering = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    init(title: String, symbol: String, isOn: Bool, onClick: @escaping () -> Void) {
        self.isOn = isOn
        self.onClick = onClick
        super.init(frame: NSRect(x: 0, y: 0, width: 240, height: 40))
        autoresizingMask = .width

        let d: CGFloat = 28
        circle.frame = NSRect(x: 14, y: (40 - d) / 2, width: d, height: d)
        circle.wantsLayer = true
        circle.layer?.cornerRadius = d / 2
        addSubview(circle)

        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(config) ?? NSImage())
        icon.frame = circle.bounds
        icon.contentTintColor = isOn ? .white : .labelColor
        circle.addSubview(icon)

        let label = NSTextField(labelWithString: title)
        label.font = .menuFont(ofSize: 0)
        label.sizeToFit()
        label.frame.origin = NSPoint(x: circle.frame.maxX + 10, y: (40 - label.frame.height) / 2)
        addSubview(label)

        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.switch)
        setAccessibilityLabel(title)
        setAccessibilityValue(isOn ? 1 : 0)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        // Increase Contrast: stronger fills so the off state and hover don't fade into the menu
        let strong = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        var bg: NSColor = isOn ? .controlAccentColor
            : NSColor.labelColor.withAlphaComponent(strong ? (hovering ? 0.35 : 0.25) : (hovering ? 0.2 : 0.1))
        if pressed { bg = bg.blended(withFraction: 0.25, of: .black) ?? bg }   // feedback the moment it's pressed
        circle.layer?.backgroundColor = bg.cgColor
        circle.layer?.borderWidth = strong && !isOn ? 1 : 0
        circle.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.5).cgColor
        if hovering || enclosingMenuItem?.isHighlighted == true {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 6, yRadius: 6).fill()
        }
    }
    override func mouseEntered(with e: NSEvent) { hovering = true }
    override func mouseExited(with e: NSEvent) { hovering = false; pressed = false }
    // Press shows at once; the toggle commits on release, and dragging off the row cancels it
    override func mouseDown(with e: NSEvent) { pressed = true }
    override func mouseDragged(with e: NSEvent) { pressed = bounds.contains(convert(e.locationInWindow, from: nil)) }
    override func mouseUp(with e: NSEvent) {
        let inside = bounds.contains(convert(e.locationInWindow, from: nil))
        pressed = false
        if inside { onClick() }
    }
    override func accessibilityPerformPress() -> Bool { onClick(); return true }
}

// MARK: - App

// MARK: - Updater

struct Release { let version: String; let notes: String; let dmgURL: URL; let pageURL: URL }

/// Checks GitHub Releases for a newer Battery Time and installs it in place.
enum Updater {
    static let repo = "KarlSchlage/macOS-Remaing-Battery-Time"
    static let assetName = "Battery-Time.dmg"
    static let bundleID = "local.batterytime"

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// true when `a` is a higher version than `b` ("2.10" > "2.9", "2.1.1" > "2.1")
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    /// Fetches the latest release. Calls back on the main queue with a release (nil when up to date) or an error.
    static func check(currentVersion: String = currentVersion, _ done: @escaping (Result<Release?, Error>) -> Void) {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("BatteryTime/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        URLSession.shared.dataTask(with: req) { data, resp, err in
            let result: Result<Release?, Error>
            if let err { result = .failure(err) }
            else if let data, (resp as? HTTPURLResponse)?.statusCode == 200,
                    let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                    let tag = json["tag_name"] as? String,
                    let page = (json["html_url"] as? String).flatMap(URL.init(string:)) {
                let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                let assets = json["assets"] as? [[String: Any]] ?? []
                let dmg = assets.first { $0["name"] as? String == assetName }?["browser_download_url"] as? String
                if isNewer(version, than: currentVersion), let dmg, let url = URL(string: dmg) {
                    result = .success(Release(version: version, notes: json["body"] as? String ?? "", dmgURL: url, pageURL: page))
                } else {
                    result = .success(nil)
                }
            } else {
                result = .failure(NSError(domain: "Updater", code: 1, userInfo: [NSLocalizedDescriptionKey: "GitHub didn't return the latest release."]))
            }
            DispatchQueue.main.async { done(result) }
        }.resume()
    }

    static func fail(_ message: String) -> NSError {
        NSError(domain: "Updater", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// Downloads the release DMG and replaces the app at `appPath` with the one inside it.
    /// Runs the work in the background and calls back on the main queue (nil error = installed).
    static func install(_ release: Release, over appPath: String = Bundle.main.bundlePath, _ done: @escaping (Error?) -> Void) {
        URLSession.shared.downloadTask(with: release.dmgURL) { file, resp, err in
            // report only after the disk image is ejected and temp files are gone
            let error = replace(appPath, with: release, download: file, resp, err)
            DispatchQueue.main.async { done(error) }
        }.resume()
    }

    private static func replace(_ appPath: String, with release: Release, download file: URL?, _ resp: URLResponse?, _ err: Error?) -> Error? {
        guard let file, err == nil, (resp as? HTTPURLResponse)?.statusCode == 200 else {
            return err ?? fail("The download didn't complete.")
        }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("BatteryTimeUpdate-\(UUID().uuidString)")
        let dmg = work.appendingPathComponent(assetName), mount = work.appendingPathComponent("mnt")
        defer { try? fm.removeItem(at: work) }
        do {
            try fm.createDirectory(at: mount, withIntermediateDirectories: true)
            try fm.moveItem(at: file, to: dmg)
        } catch { return error }

        guard run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-noautoopen", "-readonly", "-mountpoint", mount.path]) == 0 else {
            return fail("The downloaded disk image couldn't be opened.")
        }
        defer { run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }

        // Make sure it's really Battery Time, the expected version, and intact
        let newApp = mount.appendingPathComponent("Battery Time.app")
        let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == bundleID,
              info?["CFBundleShortVersionString"] as? String == release.version,
              run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path]) == 0 else {
            return fail("The downloaded app didn't pass its checks, so nothing was changed.")
        }

        // Copy next to the current app, then swap it in
        let target = URL(fileURLWithPath: appPath)
        let staged = target.deletingLastPathComponent().appendingPathComponent(".Battery Time update.app")
        try? fm.removeItem(at: staged)
        if run("/usr/bin/ditto", [newApp.path, staged.path]) == 0 {
            do {
                _ = try fm.replaceItemAt(target, withItemAt: staged)
                return nil
            } catch {
                try? fm.removeItem(at: staged)
            }
        }
        // Folder not writable by this user (e.g. /Applications for a standard user): ask for an admin password
        let q = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let shell = "/bin/rm -rf \(q(staged.path)) && /usr/bin/ditto \(q(newApp.path)) \(q(staged.path)) && "
                  + "/bin/rm -rf \(q(target.path)) && /bin/mv \(q(staged.path)) \(q(target.path))"
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var adminErr: NSDictionary?
        DispatchQueue.main.sync {
            _ = NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?.executeAndReturnError(&adminErr)
        }
        return adminErr == nil ? nil : fail("Battery Time couldn't replace itself in \(target.deletingLastPathComponent().path).")
    }

    /// Starts the (new) app at `appPath` once this process has quit.
    static func relaunch(_ appPath: String = Bundle.main.bundlePath) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\"", appPath]
        try? p.run()
        NSApp.terminate(nil)
    }
}
// MARK: - end Updater

// MARK: - Settings window and first-run tip

/// What the Settings window and the welcome tip show; the app delegate keeps it current.
final class AppState: ObservableObject {
    enum UpdatePhase: Equatable { case idle, checking, upToDate, failed(String), installing }

    @Published var openAtLogin = false
    @Published var passwordFreeLowPower = false
    @Published var availableUpdate: Release?
    @Published var updatePhase = UpdatePhase.idle
    @Published var lastCheck = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date
    @Published var checksAutomatically = UserDefaults.standard.object(forKey: "autoUpdateCheck") as? Bool ?? true {
        didSet { UserDefaults.standard.set(checksAutomatically, forKey: "autoUpdateCheck") }
    }

    func reload() {
        openAtLogin = SMAppService.mainApp.status == .enabled
        // /etc/sudoers.d isn't readable without admin rights, so ask sudo whether the rule is in place
        passwordFreeLowPower = Updater.run("/usr/bin/sudo", ["-n", "-l", "/usr/bin/pmset", "-a", "lowpowermode", "1"]) == 0
    }

    func checked(_ release: Release?) {
        lastCheck = Date()
        UserDefaults.standard.set(lastCheck, forKey: "lastUpdateCheck")
        availableUpdate = release
        updatePhase = release == nil ? .upToDate : .idle
    }
}

struct SettingsView: View {
    @ObservedObject var state: AppState
    let app: AppDelegate

    var body: some View {
        Form {
            Section {
                Toggle("Open at Login", isOn: Binding(get: { state.openAtLogin }, set: { app.setOpenAtLogin($0) }))
                LabeledContent {
                    Button("Open Control Center Settings…") { app.openControlCenterSettings() }
                } label: {
                    Text("macOS Battery Icon")
                    Text("Turn off Battery in Control Center to make Battery Time your only battery icon.")
                }
            }

            Section("Low Power") {
                LabeledContent {
                    if state.passwordFreeLowPower {
                        Button("Remove Permission…") { app.removePasswordFreeRule() }
                    } else {
                        Text("Off").foregroundStyle(.secondary)
                    }
                } label: {
                    Text("Switch Without Password")
                    Text(state.passwordFreeLowPower
                         ? "Battery Time can turn Low Power on and off without asking for your password."
                         : "Battery Time asks for your password each time you switch Low Power.")
                }
            }

            Section("Updates") {
                Toggle("Check for Updates Automatically", isOn: $state.checksAutomatically)
                LabeledContent {
                    updateControl
                } label: {
                    Text("Battery Time \(Updater.currentVersion)")
                    if let status = updateStatus { Text(status) }
                    if let release = state.availableUpdate, state.updatePhase != .installing {
                        Link("What's New in \(release.version)", destination: release.pageURL)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize()
    }

    @ViewBuilder private var updateControl: some View {
        switch state.updatePhase {
        case .checking:
            ProgressView().controlSize(.small)
        case .installing:
            ProgressView().controlSize(.small)
        default:
            if let release = state.availableUpdate {
                Button("Install and Relaunch") { app.install(release) }
            } else {
                Button("Check Now") { app.checkForUpdatesNow() }
            }
        }
    }

    private var updateStatus: String? {
        switch state.updatePhase {
        case .checking: return "Checking for updates…"
        case .installing: return "Installing the update…"
        case .failed(let message): return message
        case .upToDate: return "Battery Time is up to date."
        case .idle:
            if let release = state.availableUpdate { return "Version \(release.version) is available." }
            guard let last = state.lastCheck else { return nil }
            return "Last checked " + last.formatted(.relative(presentation: .named)) + "."
        }
    }
}

/// First-launch tip, shown in a popover that points at the menu bar icon.
struct WelcomeView: View {
    @ObservedObject var state: AppState
    let app: AppDelegate
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Battery Time is in your menu bar").font(.headline)
            Text("Click it to see how long your battery will last, switch Low Power and find apps using significant energy.")
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Open at Login", isOn: Binding(get: { state.openAtLogin }, set: { app.setOpenAtLogin($0) }))
            Text("To make it your only battery icon, turn off the macOS one in Control Center settings.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Not Now", action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Hide macOS Battery Icon…") { app.openControlCenterSettings(); close() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let energy = EnergySampler()
    var runLoopSource: CFRunLoopSource?
    var timers: [Timer] = []
    let state = AppState()
    var settingsWindow: NSWindow?
    var welcomePopover: NSPopover?

    func applicationDidFinishLaunching(_ n: Notification) {
        item.autosaveName = "BatteryTimeCounter"   // remembers where you ⌘-drag it
        item.button?.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        item.button?.imagePosition = .imageOnly
        menu.delegate = self
        item.menu = menu

        // Update instantly when the power source changes (plug/unplug, % change)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<AppDelegate>.fromOpaque(ctx).takeUnretainedValue().refresh()
        }, ctx)?.takeRetainedValue() {
            runLoopSource = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
        }
        // re-centre the time when the menu bar moves between a 1x and a Retina display
        for name in [NSApplication.didChangeScreenParametersNotification, NSWindow.didChangeBackingPropertiesNotification, NSWindow.didChangeScreenNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                DrainTracker.shared.pause()
                self?.refresh()
            }
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        timers.append(Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh() })
        timers.append(Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.energy.sample() })
        energy.sample()
        refresh()

        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        installKeyboardShortcuts()

        if !UserDefaults.standard.bool(forKey: "welcomed") {
            UserDefaults.standard.set(true, forKey: "welcomed")
            try? SMAppService.mainApp.register()   // on by default, shown (and easy to undo) in the welcome tip
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.showWelcome() }
        }

        // Look for updates shortly after launch, then once a day
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self.autoCheckForUpdates() }
        timers.append(Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.autoCheckForUpdates() })
    }

    /// Opening the app again (Finder, Spotlight, Launchpad) shows Settings, so everything stays
    /// reachable even if the menu bar hides the icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    /// ⌘, ⌘W and ⌘Q for the Settings window (an agent app has no visible menu bar of its own)
    func installKeyboardShortcuts() {
        let appMenu = NSMenu()
        let settings = action("Settings…", #selector(showSettings))
        settings.keyEquivalent = ","
        appMenu.addItem(settings)
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Quit Battery Time", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        let main = NSMenu()
        main.addItem(appItem)
        NSApp.mainMenu = main
    }

    // MARK: Settings and first-run tip

    @objc func showSettings() {
        welcomePopover?.close()
        state.reload()
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(state: state, app: self)))
            w.styleMask = [.titled, .closable]          // minimize and zoom stay dimmed, as for system settings windows
            w.title = "Battery Time Settings"
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// A tip that points at the icon on first launch, instead of an alert at startup.
    func showWelcome() {
        guard let button = item.button, button.window != nil else { return }
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = NSHostingController(rootView: WelcomeView(state: state, app: self) { [weak p] in p?.close() })
        state.reload()
        NSApp.activate(ignoringOtherApps: true)
        p.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        welcomePopover = p
    }

    func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            alert("Couldn't Change Open at Login", error.localizedDescription)
        }
        state.reload()
    }

    func removePasswordFreeRule() {
        runAsAdmin("/bin/rm -f \(Self.sudoersFile)")
        state.reload()
    }

    // MARK: Updates

    func autoCheckForUpdates() {
        guard state.checksAutomatically, state.updatePhase != .installing else { return }
        let last = state.lastCheck ?? .distantPast
        guard Date().timeIntervalSince(last) > 23 * 3600 else { return }
        // Quiet on purpose: a found update shows up in the menu (with a badge) and in Settings, never as an alert
        Updater.check { [weak self] result in
            guard let self, case .success(let release) = result else { return }
            self.state.checked(release)
        }
    }

    @objc func checkForUpdatesNow() {
        state.updatePhase = .checking
        Updater.check { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error): self.state.updatePhase = .failed(error.localizedDescription)
            case .success(let release): self.state.checked(release)
            }
        }
    }

    /// From the menu: confirm with the release notes first
    @objc func installAvailableUpdate() {
        guard let release = state.availableUpdate, state.updatePhase != .installing else { return }
        let a = NSAlert()
        a.messageText = "Install Battery Time \(release.version)?"
        let notes = Self.plainNotes(release.notes)
        a.informativeText = notes.isEmpty ? "You have \(Updater.currentVersion)." : notes
        a.addButton(withTitle: "Install and Relaunch")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { install(release) }
    }

    func install(_ release: Release) {
        state.updatePhase = .installing
        Updater.install(release) { [weak self] error in
            guard let self else { return }
            guard let error else { return Updater.relaunch() }
            self.state.updatePhase = .failed(error.localizedDescription)
            let a = NSAlert()
            a.messageText = "Couldn't Install Battery Time \(release.version)"
            a.informativeText = error.localizedDescription
            a.addButton(withTitle: "Open Download Page"); a.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.pageURL) }
        }
    }

    /// Release notes as plain text: the "What's new" part, without Markdown.
    static func plainNotes(_ md: String) -> String {
        var lines = md.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if let i = lines.firstIndex(where: { $0.hasPrefix("## What") }) { lines = Array(lines[(i + 1)...]) }
        return lines.map { line -> String in
            var l = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            if l.hasPrefix("- ") { l = "• " + l.dropFirst(2) }
            while l.hasPrefix("#") { l.removeFirst() }
            return l.trimmingCharacters(in: .whitespaces)
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func alert(_ title: String, _ text: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    func openControlCenterSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")!)
    }

    func refresh() {
        let b = BatteryInfo.read()
        let title: String
        if b.onAC {
            if b.isCharging, let m = minutesToChargeTarget(b, limit: chargeLimit()) { title = format(m) }
            else { title = "" }   // charged / not charging: just the battery
        } else if let m = b.minutesToEmpty {
            title = format(m)
        } else {
            title = "…"   // macOS is still estimating (right after unplugging)
        }
        item.button?.image = batteryImage(b, lowPower: isLowPowerOn, time: title)
        item.button?.title = ""
        item.button?.toolTip = statusLine(b)
    }

    /// Status lines for the menu, worded like the macOS battery menu.
    func statusLines(_ b: BatteryInfo) -> [String] {
        let limit = chargeLimit()
        if b.onAC {
            if b.isCharging {
                // past the limit and still charging = "Charge to Full Now" was used
                let limit = limit.flatMap { b.percent < $0 ? $0 : nil }
                let target = limit.map { "\($0) %" } ?? "full"
                let first = limit.map { "Charging to \($0) % Limit" } ?? "Charging to Full"
                if let m = minutesToChargeTarget(b, limit: limit) { return [first, "\(longFormat(m)) until \(target)"] }
                return [first]
            }
            if let limit, b.percent >= limit - 1, b.percent < 99 { return ["Charge Limit Reached (\(limit) %)"] }
            return [b.isCharged || b.percent >= 99 ? "Battery Is Charged" : "Not Charging"]
        }
        if let m = b.minutesToEmpty { return ["\(longFormat(m)) remaining"] }
        return ["Estimating Time Remaining…"]
    }

    func statusLine(_ b: BatteryInfo) -> String {
        "\(b.percent)% — " + statusLines(b).joined(separator: " · ")
    }

    // MARK: Menu (mirrors the macOS battery menu, plus a few extras)

    private func header(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        energy.sample()
        menu.removeAllItems()
        let b = BatteryInfo.read()

        let title = NSMenuItem(title: "Battery", action: nil, keyEquivalent: "")
        title.attributedTitle = NSAttributedString(string: "Battery",
            attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)])
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(header("Power Source: " + (b.onAC ? "Power Adapter" : "Battery")))
        for line in statusLines(b) { menu.addItem(header(line)) }
        if b.onAC, !b.isCharging, let limit = chargeLimit(), b.percent >= limit - 1, b.percent < 99, SmartCharge.isAvailable {
            menu.addItem(action("Charge to Full Now", #selector(chargeToFull)))
        }
        if NSEvent.modifierFlags.contains(.option) {   // like macOS: hold ⌥ while clicking for the condition
            var cond = "Condition: " + (b.health == "Good" || b.health == nil ? "Normal" : b.health!)
            if let c = batteryCondition() { cond += " · \(c.maxCapacity) % capacity · \(c.cycles) cycles" }
            menu.addItem(header(cond))
        }

        menu.addItem(.separator())
        menu.addItem(sectionHeader("Energy Mode"))
        let lp = NSMenuItem()
        lp.view = ToggleRowView(title: "Low Power", symbol: "battery.25percent", isOn: isLowPowerOn) { [weak self] in
            menu.cancelTracking()
            DispatchQueue.main.async { self?.toggleLowPower() }
        }
        lp.title = "Low Power"
        lp.target = self
        lp.action = #selector(toggleLowPower)
        menu.addItem(lp)

        menu.addItem(.separator())
        let apps = energy.significant
        if apps.isEmpty {
            menu.addItem(header("No Apps Using Significant Energy"))
        } else {
            menu.addItem(sectionHeader("Using Significant Energy"))
            for app in apps.prefix(6) {
                let i = NSMenuItem(title: app.name, action: #selector(openApp(_:)), keyEquivalent: "")
                i.target = self
                i.representedObject = app.path
                let icon = NSWorkspace.shared.icon(forFile: app.path)
                icon.size = NSSize(width: 16, height: 16)
                i.image = icon
                // macOS 27 hides menu item images unless asked; the app icon is how you spot the app
                if #available(macOS 27.0, *) { i.preferredImageVisibility = .visible }
                menu.addItem(i)
            }
        }

        menu.addItem(.separator())
        menu.addItem(action("Battery Settings…", #selector(openBatterySettings)))

        // Battery Time's own items: one short group under the macOS-style menu
        menu.addItem(.separator())
        if state.updatePhase == .installing {
            let i = NSMenuItem(title: "Installing Update…", action: nil, keyEquivalent: "")
            i.isEnabled = false
            menu.addItem(i)
        } else if let release = state.availableUpdate {
            let i = action("Install Battery Time \(release.version)…", #selector(installAvailableUpdate))
            if #available(macOS 14.0, *) { i.badge = .updates(count: 1) }
            menu.addItem(i)
        }
        let settings = action("Battery Time Settings…", #selector(showSettings))
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(NSMenuItem(title: "Quit Battery Time", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q"))
    }

    private func sectionHeader(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) { return NSMenuItem.sectionHeader(title: title) }
        return header(title)
    }

    private func action(_ title: String, _ sel: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self
        return i
    }

    @objc func openApp(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
    }

    static let sudoersFile = "/etc/sudoers.d/battery-time"

    /// Changing the energy mode needs admin rights. Once the password-free rule is installed, sudo lets
    /// exactly this command through; otherwise we offer to install it (one password prompt).
    @objc func toggleLowPower() {
        let value = isLowPowerOn ? 0 : 1
        if !runPasswordFree(value) {
            var shell = "/usr/bin/pmset -a lowpowermode \(value)"
            if askToSkipPasswordInFuture(), let rule = Self.installRuleCommand() {
                shell = rule + "; " + shell
            }
            runAsAdmin(shell)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.refresh() }
    }

    private func askToSkipPasswordInFuture() -> Bool {
        let a = NSAlert()
        a.messageText = "Switch Low Power without your password?"
        a.informativeText = "Battery Time asks for your password once, then remembers permission to turn Low Power on and off. It can't change anything else. You can remove the permission in Battery Time Settings."
        a.addButton(withTitle: "Don't Ask Again")
        a.addButton(withTitle: "Just This Time")
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Shell command that installs a sudo rule allowing only `pmset -a lowpowermode 0|1` for this user.
    static func installRuleCommand() -> String? {
        let user = NSUserName()
        guard user.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else { return nil }
        let rule = "\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a lowpowermode 0, /usr/bin/pmset -a lowpowermode 1"
        // validate with visudo before installing, so a bad rule can never break sudo
        return "T=$(/usr/bin/mktemp) && printf '%s\\n' '\(rule)' > \"$T\" && /usr/sbin/visudo -cqf \"$T\" && "
             + "/usr/bin/install -m 0440 -o root -g wheel \"$T\" \(sudoersFile); /bin/rm -f \"$T\""
    }

    private func runAsAdmin(_ shell: String) {
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var err: NSDictionary?
        NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?.executeAndReturnError(&err)
    }

    private func runPasswordFree(_ value: Int) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n", "/usr/bin/pmset", "-a", "lowpowermode", "\(value)"]   // -n: never prompt
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    @objc func chargeToFull() {
        if let problem = SmartCharge.chargeToFullNow() {
            let a = NSAlert()
            a.messageText = "Couldn't Start Charging to Full"
            a.informativeText = problem + "\n\nYou can still do it from the macOS battery menu or Battery Settings."
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.refresh() }
    }

    @objc func openBatterySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
