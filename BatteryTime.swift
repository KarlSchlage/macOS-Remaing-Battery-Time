import Cocoa
import IOKit
import IOKit.ps
import ServiceManagement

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
func batteryImage(_ b: BatteryInfo, lowPower: Bool) -> NSImage {
    let bodyW: CGFloat = 25, bodyH: CGFloat = 12.5, nubW: CGFloat = 1.5, gap: CGFloat = 1
    let size = NSSize(width: bodyW + gap + nubW, height: bodyH)
    let fillColor: NSColor? = b.isCharging || (b.onAC && b.isCharged) ? .systemGreen
        : lowPower ? .systemYellow
        : (!b.onAC && b.percent <= 10) ? .systemRed
        : nil   // nil = plain template image that follows the menu bar colour
    let template = fillColor == nil

    let img = NSImage(size: size, flipped: false) { _ in
        let body = NSRect(x: 0, y: 0, width: bodyW, height: bodyH)
        let bodyPath = NSBezierPath(roundedRect: body, xRadius: 3.5, yRadius: 3.5)
        let level = CGFloat(max(0, min(100, b.percent))) / 100
        let fillRect = NSRect(x: 0, y: 0, width: bodyW * level, height: bodyH)
        let text = "\(b.percent)" as NSString
        let font = NSFont.systemFont(ofSize: b.percent == 100 ? 8.5 : 9.5, weight: .bold)

        func drawText(_ color: NSColor) {
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let ts = text.size(withAttributes: attrs)
            text.draw(at: NSPoint(x: (bodyW - ts.width) / 2, y: (bodyH - ts.height) / 2 + 0.5), withAttributes: attrs)
        }

        // nub
        (template ? NSColor.black : NSColor.labelColor).withAlphaComponent(0.4).setFill()
        NSBezierPath(roundedRect: NSRect(x: bodyW + gap, y: bodyH / 2 - 2.5, width: nubW, height: 5),
                     xRadius: 0.75, yRadius: 0.75).fill()

        NSGraphicsContext.saveGraphicsState()
        bodyPath.addClip()
        if template {
            NSColor.black.withAlphaComponent(0.45).setFill(); body.fill()     // empty part
            NSColor.black.setFill(); fillRect.fill()                          // charged part
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            drawText(.black)                                                  // number cut out of the battery
        } else {
            NSColor.labelColor.withAlphaComponent(0.3).setFill(); body.fill()
            fillColor!.setFill(); fillRect.fill()
            drawText(NSColor.black.withAlphaComponent(0.85))
        }
        NSGraphicsContext.restoreGraphicsState()
        return true
    }
    img.isTemplate = template
    return img
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let energy = EnergySampler()
    var runLoopSource: CFRunLoopSource?
    var timers: [Timer] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        item.autosaveName = "BatteryTimeCounter"   // remembers where you ⌘-drag it
        item.button?.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        item.button?.imagePosition = .imageLeft
        item.button?.imageHugsTitle = true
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
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        timers.append(Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh() })
        timers.append(Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.energy.sample() })
        energy.sample()
        refresh()

        if !UserDefaults.standard.bool(forKey: "welcomed") {
            UserDefaults.standard.set(true, forKey: "welcomed")
            try? SMAppService.mainApp.register()   // start at login by default; can be turned off in the menu
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.welcome() }
        }
    }

    func welcome() {
        let a = NSAlert()
        a.messageText = "Battery Time is in your menu bar"
        a.informativeText = "It shows your battery level and the time left, and starts automatically when you log in.\n\nTo make it your only battery icon, turn off the macOS one: find Battery in the settings that open and switch off “Show in Menu Bar”.\n\nTip: hold ⌘ and drag the icon to move it."
        a.addButton(withTitle: "Hide macOS Battery Icon")
        a.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { openControlCenterSettings() }
    }

    func openControlCenterSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")!)
    }

    func refresh() {
        let b = BatteryInfo.read()
        item.button?.image = batteryImage(b, lowPower: isLowPowerOn)
        let title: String
        if b.onAC {
            if b.isCharging, let m = b.minutesToFull { title = format(m) }
            else { title = "" }   // charged / not charging: just the battery
        } else if let m = b.minutesToEmpty {
            title = format(m)
        } else {
            title = "…"   // macOS is still estimating (right after unplugging)
        }
        item.button?.title = title.isEmpty ? "" : " " + title
        item.button?.toolTip = statusLine(b)
    }

    func statusLine(_ b: BatteryInfo) -> String {
        if b.onAC {
            if b.isCharging, let m = b.minutesToFull { return "\(b.percent)% — \(longFormat(m)) until full" }
            if b.isCharging { return "\(b.percent)% — charging" }
            return b.isCharged || b.percent >= 99 ? "\(b.percent)% — fully charged" : "\(b.percent)% — not charging"
        }
        if let m = b.minutesToEmpty { return "\(b.percent)% — \(longFormat(m)) remaining" }
        return "\(b.percent)% — estimating…"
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
        menu.addItem(header(statusLine(b)))
        menu.addItem(header("Power Source: " + (b.onAC ? "Power Adapter" : "Battery")))
        var cond = "Condition: " + (b.health == "Good" || b.health == nil ? "Normal" : b.health!)
        if let c = batteryCondition() { cond += " · \(c.maxCapacity)% capacity · \(c.cycles) cycles" }
        menu.addItem(header(cond))

        menu.addItem(.separator())
        menu.addItem(header("Energy Mode"))
        let lp = NSMenuItem(title: "Low Power", action: #selector(toggleLowPower), keyEquivalent: "")
        lp.target = self
        lp.state = isLowPowerOn ? .on : .off
        lp.image = NSImage(systemSymbolName: "battery.25percent", accessibilityDescription: nil)
        menu.addItem(lp)

        menu.addItem(.separator())
        let apps = energy.significant
        if apps.isEmpty {
            menu.addItem(header("No Apps Using Significant Energy"))
        } else {
            menu.addItem(header("Using Significant Energy"))
            for app in apps.prefix(6) {
                let i = NSMenuItem(title: app.name, action: #selector(openApp(_:)), keyEquivalent: "")
                i.target = self
                i.representedObject = app.path
                let icon = NSWorkspace.shared.icon(forFile: app.path)
                icon.size = NSSize(width: 16, height: 16)
                i.image = icon
                menu.addItem(i)
            }
        }

        menu.addItem(.separator())
        menu.addItem(action("Battery Settings…", #selector(openBatterySettings)))
        menu.addItem(action("Hide macOS Battery Icon…", #selector(hideSystemIcon)))
        let login = action("Open at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(NSMenuItem(title: "Quit Battery Time", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q"))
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
        a.messageText = "Switch Low Power without a password?"
        a.informativeText = "Changing the energy mode needs your Mac password. Battery Time can ask for it just this once and remember permission for this one setting, so you won't be asked again.\n\nIt only allows turning Low Power on and off, nothing else."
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

    @objc func openBatterySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!)
    }

    @objc func hideSystemIcon() {
        let a = NSAlert()
        a.messageText = "Hide the macOS battery icon"
        a.informativeText = "In the window that opens, find Battery and turn off “Show in Menu Bar”. Battery Time then becomes your only battery icon."
        a.addButton(withTitle: "Open Settings"); a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { openControlCenterSettings() }
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert(); a.messageText = "Couldn't change login item"; a.informativeText = error.localizedDescription; a.runModal()
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
