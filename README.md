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

The **Battery Time** submenu has **Hide macOS Battery Icon…**, **Open at Login**, **Check for Updates…** and **Quit**.

## Updates

From version 2.2, Battery Time checks GitHub once a day for a new release. When there is one, it asks whether to install it: pick **Install and Relaunch**, and it downloads the new version, checks it, replaces itself and restarts. You can also pick **Later** or **Skip This Version**. To check yourself, use **Battery Time → Check for Updates…**. To turn off the daily check, untick **Check for Updates Automatically** in the same menu.

If you have 2.1.1 or older, download 2.2 once by hand. Updates are automatic after that.

## Install

1. **[Download Battery-Time.dmg](https://github.com/KarlSchlage/macOS-Remaing-Battery-Time/releases/latest/download/Battery-Time.dmg)** (or see [all releases](https://github.com/KarlSchlage/macOS-Remaing-Battery-Time/releases))
2. Open it and drag **Battery Time** onto **Applications**.
3. Open Battery Time from Applications. The first time, macOS may say it can't verify the app (it isn't from the App Store): go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. You only do this once.
4. A welcome window offers to hide the macOS battery icon so Battery Time is the only one. It starts automatically at login (you can turn that off in its menu).

The first time you switch Low Power from the menu, it asks for your password and offers **Don't Ask Again**. Pick that, and it never asks again. It only gets permission to turn Low Power on and off. To undo it later: `sudo rm /etc/sudoers.d/battery-time`

Tip: hold ⌘ and drag the icon to move it.

### Build it yourself

Needs Apple's developer tools (`xcode-select --install`). Then:

```bash
./build.sh      # build, install to ~/Applications and start
./make-dmg.sh   # build dist/Battery-Time.dmg
```

## How the estimate works

It shows the estimate macOS makes itself: the charge left in the battery divided by how fast it's been draining over roughly the last minute. Heavy use makes it drop fast and idle time makes it rise.
