import Cocoa
import IOKit.ps
import ServiceManagement

struct BatteryInfo {
    var percent: Int = 0
    var isCharging = false
    var onAC = false
    var minutesToEmpty: Int? = nil   // nil = macOS still calculating
    var minutesToFull: Int? = nil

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
            info.onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            if let t = d[kIOPSTimeToEmptyKey] as? Int, t > 0 { info.minutesToEmpty = t }
            if let t = d[kIOPSTimeToFullChargeKey] as? Int, t > 0 { info.minutesToFull = t }
        }
        return info
    }
}

/// 114 -> "1:54", 34 -> "34"
func format(_ minutes: Int) -> String {
    minutes >= 60 ? String(format: "%d:%02d", minutes / 60, minutes % 60) : "\(minutes)"
}

func longFormat(_ minutes: Int) -> String {
    let h = minutes / 60, m = minutes % 60
    if h == 0 { return "\(m) min" }
    return m == 0 ? "\(h) h" : "\(h) h \(m) min"
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    var runLoopSource: CFRunLoopSource?
    var timer: Timer?

    func applicationDidFinishLaunching(_ n: Notification) {
        item.autosaveName = "BatteryTimeCounter"   // remembers where you ⌘-drag it
        item.button?.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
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
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    func refresh() {
        let b = BatteryInfo.read()
        let title: String
        if b.onAC {
            if b.isCharging, let m = b.minutesToFull { title = "⚡︎" + format(m) }
            else if b.isCharging { title = "⚡︎…" }
            else { title = "⚡︎" }
        } else if let m = b.minutesToEmpty {
            title = format(m)
        } else {
            title = "…"   // macOS is still estimating (right after unplugging)
        }
        item.button?.title = title
        item.button?.toolTip = tooltip(b)
    }

    func tooltip(_ b: BatteryInfo) -> String {
        if b.onAC {
            if b.isCharging, let m = b.minutesToFull { return "\(b.percent)% — \(longFormat(m)) until full" }
            return b.isCharging ? "\(b.percent)% — charging" : "\(b.percent)% — on power adapter"
        }
        if let m = b.minutesToEmpty { return "\(b.percent)% — \(longFormat(m)) remaining" }
        return "\(b.percent)% — estimating…"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        menu.removeAllItems()
        let b = BatteryInfo.read()
        let header = NSMenuItem(title: tooltip(b), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(NSMenuItem(title: "Quit Battery Time", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q"))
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
