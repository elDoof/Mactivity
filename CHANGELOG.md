# Changelog

## 1.3.0

- Process CPU is the load right now. It was `ps`'s `pcpu` column, a decaying
  average over each process's lifetime: a process that had just started
  spinning read low, and one that had just stopped read high for a minute.
  It is now measured from the change in CPU time between samples.
- Process list: filter by name or PID, show up to fifteen rows, a second
  column with the other measure, and a right-click menu with Quit, Force Quit,
  Reveal in Finder, Copy Name, Copy PID and Copy Path.
- Quitting a process the system will not let you quit says so. The row used
  to disappear either way, which looked like success.
- History graphs reach back one minute, ten minutes or an hour, plotted by
  time, so a sleep shows as a gap rather than being silently squeezed out.
- Temperatures and fans: CPU, GPU, SSD and battery temperatures, fan speeds
  and the thermal state, in a new Sensors section. Shown to existing users
  once on upgrade; hide it in Settings like any other section.
- Network and disk rates are divided by the time that actually passed. After
  waking from sleep, everything transferred while asleep used to land in a
  single "second", producing a spike that also flattened the network graph.
- `ps` and the sensors are only read while their section is on screen. With
  the panel closed, Mactivity no longer forks a process every four seconds.
- Unit tests for the updater's version comparison and the maths behind every
  reading, run in CI.

## 1.2.0

- Menu bar readout is drawn rather than typeset: each metric gets its own glyph,
  colour and live sparkline. Choose values, graphs or both.
- Right-click the menu bar icon for Show, Cleaning Mode, Settings, Check for
  Updates and Quit, instead of reaching them through the panel.
- Threshold alerts, off by default: sustained CPU load, critical memory
  pressure, low disk space and low battery. Each waits for the reading to hold,
  then stays quiet for fifteen minutes.
- Top processes can be ranked by memory as well as CPU, and the card links out
  to Activity Monitor.
- Battery shows time remaining, maximum capacity, cycle count and condition.
- Ring gauges replaced with stacked horizontal meters. Four circles in a panel
  built entirely from rectangles read as decoration, and the percentage had to
  sit inside the ring, which left the subtitle crammed underneath at 8pt. Label,
  detail and value now share one reading line.
- One rule for load colour across the meters and the per-core bars: the accent
  colour up to 70%, yellow to 90%, red above. Colour now means load rather than
  which metric, so the panel only lights up when something is wrong. Cores
  previously turned yellow at 50% while nothing else changed colour at all.
- Per-core bars sit in tracks and are centred, instead of being a row of stubs
  across a third of the card.
- Settings split into Panel, Menu Bar, Alerts and General tabs. It was seven
  cards in one scroll; each tab now fits without scrolling, and the popover no
  longer changes height by several hundred points as sections open and close.
- Settings controls line up in a column. A bare `Toggle("CPU", isOn:)` sizes
  itself to its own label, so every switch sat at a different x — most of what
  made the pane look unkempt. Section headers moved above their cards so the
  group names can be skimmed down the left edge.
- One card surface, one type scale and one button style across the panel,
  replacing the eight hand-rolled copies that had drifted apart. Rows highlight
  on hover, and the settings pane crossfades instead of snapping.
- Idle transfer rates read "0 KB/s" rather than "Zero bytes/s".

## 1.1.0

- Customize individual main-window gauges, details and history graphs, with
  Essentials and Show all presets shared by the panel and floating widget.
- Denser spacing and two-column history graphs reduce panel height. Previous
  Compact Mode visibility is preserved, with spacing now controlled separately.
- Open Settings directly from the floating widget.

- Cleaning mode: disables the keyboard for 15 seconds to 2 minutes so it can be
  wiped down. A full-screen overlay shows the countdown and a Done button, and
  the block ends by itself on sleep, screen lock or quit.
- In-app updater: checks GitHub Releases daily, and installs a new version in
  place after verifying its Developer ID signature, bundle identifier and
  notarization. Downgrades are refused and a failed replacement rolls back.
- Removed Purge Memory. `purge` is of debatable value on current macOS and was
  the only feature needing an administrator password.
- Build numbers now stay monotonic past a two-digit version component; 1.0.10
  previously outranked 1.1.0, which macOS reads as a downgrade.

## 1.0.0

First release.

- Menu bar readout for CPU, memory, network and battery.
- Panel with CPU, GPU, memory and disk rings, each with a 60-second history.
- Per-core load bars, memory pressure and an app/wired/compressed breakdown.
- Top five CPU processes, with graceful quit and Option-click force quit.
- Detachable floating widget, compact mode, six accent colours.
- Launch at Login, and `purge` for reclaiming inactive memory.
- Universal binary for Apple Silicon and Intel, signed and notarized.
