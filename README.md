# Battery Time

A menu bar app that replaces the macOS battery icon: a battery with the percentage inside, followed by the time left.

- On battery: `3:32` (3 h 32 min) or `34` (34 min)
- Charging: green battery, time until full
- Low Power mode: yellow battery · 10% or less: red battery
- `…` = macOS is still estimating (about a minute after unplugging)

Click it to get the same menu as the macOS battery icon:

- Status, power source and battery condition (capacity and cycle count)
- **Energy Mode → Low Power** toggle (macOS asks for your password)
- Apps using significant energy (click one to bring it to the front)
- Battery Settings…

It also has **Hide macOS Battery Icon…**, **Open at Login** and **Quit**.

## Install

1. If you've never used developer tools on this Mac, install them first (a free Apple download that takes a few minutes):
   ```bash
   xcode-select --install
   ```
2. Open Terminal in this folder and run:
   ```bash
   ./build.sh
   ```
   This builds the app, puts it in `~/Applications/Battery Time.app` and starts it.
3. Click the battery → **Hide macOS Battery Icon…** and turn off Battery's "Show in Menu Bar", so this is the only battery icon.
4. Hold ⌘ and drag the icon to where you want it. It remembers the spot.
5. Click it and turn on **Open at Login**.

## Make a DMG

```bash
./make-dmg.sh
```

This creates `build/Battery Time.dmg`. The app isn't signed with an Apple Developer ID, so on another Mac macOS will block it the first time it's opened. To allow it, go to **System Settings → Privacy & Security** and click **Open Anyway**.

## How the estimate works

It shows the estimate macOS makes itself: the charge left in the battery divided by how fast it's been draining over roughly the last minute. Heavy use makes it drop fast and idle time makes it rise.
