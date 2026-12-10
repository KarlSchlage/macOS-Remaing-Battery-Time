# Battery Time

A menu bar app that replaces the macOS battery icon: a battery drawn to match Apple's pixel for pixel (on both Retina and regular displays), followed by the time left.

- On battery: `3:32` (3 h 32 min) or `34` (34 min)
- Charging: ⚡ inside the battery, and the time until it stops charging. With a charge limit (for example 80 %) that's the time to the limit.
- Low Power mode: yellow battery (also while charging) · 10 % or less: red battery
- `…` = macOS is still estimating (about a minute after unplugging)

Click it to get the same menu as the macOS battery icon:

- Power source and charging status, for example *Charging to 80 % Limit*
- **Charge to Full Now**, once the battery is held at your charge limit
- **Energy Mode → Low Power** toggle (asks for your password once, then never again)
- Apps using significant energy (click one to bring it to the front)
- Battery Settings…
- Hold **⌥ Option** while clicking to see the battery's condition (capacity and cycle count)

At the bottom, **Battery Time Settings…** (⌘,) opens a settings window with **Open at Login**, a shortcut to hide the macOS battery icon, passwordless Low Power (and a button to remove that permission), and updates. If the icon is ever hidden from the menu bar, open Battery Time again from Applications or Spotlight to get to Settings.

## Updates

From version 2.2, Battery Time checks GitHub once a day for a new release. It never interrupts you: a new version shows up as **Install Battery Time X…** at the bottom of its menu, with an update badge, and in Settings. Choose it, then **Install and Relaunch**: it downloads the new version, checks it, replaces itself and restarts. To check yourself, use **Check Now** in Settings. To turn off the daily check, untick **Check for Updates Automatically** there.

If you have 2.1.1 or older, download 2.2 once by hand. Updates are automatic after that.

## Install

1. **[Download Battery-Time.dmg](https://github.com/KarlSchlage/macOS-Remaing-Battery-Time/releases/latest/download/Battery-Time.dmg)** (or see [all releases](https://github.com/KarlSchlage/macOS-Remaing-Battery-Time/releases))
2. Open it and drag **Battery Time** onto **Applications**.
3. Open Battery Time from Applications. The first time, macOS may say it can't verify the app (it isn't from the App Store): go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. You only do this once.
4. A small tip next to the icon offers to hide the macOS battery icon so Battery Time is the only one. It starts automatically at login; you can untick that in the tip or in Settings.

The first time you switch Low Power from the menu, it asks for your password and offers **Don't Ask Again**. Pick that, and it never asks again. It only gets permission to turn Low Power on and off. To undo it later, choose **Remove Permission…** in Battery Time Settings.

Tip: hold ⌘ and drag the icon to move it.

### Build it yourself

Needs Apple's developer tools (`xcode-select --install`). Then:

```bash
./build.sh      # build, install to ~/Applications and start
./make-dmg.sh   # build dist/Battery-Time.dmg
```

## How the estimate works

On battery, Battery Time works out the time itself: the charge left in the battery (mAh) divided by the average current it has drawn while the Mac was awake, with the last 15 minutes or so counting most. Time asleep doesn't count, so a night on battery doesn't make it promise 20 hours the way macOS's own estimate can. Heavy use makes it drop and light use makes it rise. While charging, it uses macOS's estimate of the time to full (or to your charge limit).
