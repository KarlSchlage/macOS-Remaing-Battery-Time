# Battery Time

A tiny menu bar app that shows how much battery time is left, next to the battery icon.

- On battery: `3:32` (3 h 32 min) or `34` (34 min)
- Charging: `⚡︎1:10` (time until full)
- `…` = macOS is still estimating (about a minute after unplugging)

Click it to see the percentage, turn on **Open at Login**, or quit.

## Install

1. If you've never used developer tools on this Mac, install them first (it's a free Apple download, takes a few minutes):
   ```bash
   xcode-select --install
   ```
2. Open Terminal in this folder and run:
   ```bash
   ./build.sh
   ```
   This builds the app, puts it in `~/Applications/Battery Time.app` and starts it.
3. **Move it next to the battery:** hold ⌘ and drag the counter to where you want it. It remembers the spot.
4. Click the counter and turn on **Open at Login** so it starts automatically.

## How the estimate works

It shows the estimate macOS makes itself: the charge left in the battery divided by how fast it's been draining over roughly the last minute. Heavy use makes it drop fast and idle time makes it rise.
