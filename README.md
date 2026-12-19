<div align="center">

# OmniStats

**A lightweight Apple Silicon menu-bar system monitor — with real fan control.**

[![CI](https://github.com/SuooL/OmniStats/actions/workflows/ci.yml/badge.svg)](https://github.com/SuooL/OmniStats/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/platform-Apple%20Silicon-black.svg)
![macOS](https://img.shields.io/badge/macOS-13%2B-lightgrey.svg)

English · [简体中文](README.zh-CN.md)

<img src="assets/curve-dark.png" width="720" alt="OmniStats fan curve">

</div>

## What it is

OmniStats lives in your menu bar and shows SoC / SSD / battery temperatures,
power draw, and fan RPM at a glance. Unlike most monitors, it can **actually
control the fans** on Apple Silicon Macs — with a temperature→speed curve and
hardware-friendly, gradual ramping.

The dashboard also shows network throughput and CPU process rankings. Its resource
card shows CPU usage, memory, GPU utilization (where supported), and startup-disk
capacity in that order. Resource readings need no administrator permission and
stop when the panel is hidden.
Click the network row for history and per-app rates in a compact adjacent panel;
the dashboard keeps its size and position.

Verified end-to-end on **M5 Pro (Mac17,8)**. Fan control works on Apple Silicon
Macs whose firmware exposes writable fan keys (see [How fan control works](#how-fan-control-works)).

## Features

- 💻 System CPU usage, memory, GPU utilization, and startup-disk used/total capacity
- 📉 Smooth history charts that preserve sample values and real data gaps
- 🔋 Default 10 / 3 / 10 s and Eco 30 / 10 / 30 s display sampling; opening a panel uses Default
- 🌡 Menu-bar readout of the hottest SoC temperature + ring gauges
- 📈 Interactive **temperature → fan-speed curve** with a live operating point
- 🌀 **Auto / Manual / Curve** modes; per-machine fan limits handled automatically
- 🧊 **Hardware-friendly control**: EMA temperature smoothing + hysteresis
  deadband + slew-rate limiting — fans never surge on a 1° blip
- 🎛 One-click curve presets (Quiet / Balanced / Cooler)
- 🎨 Dark & light "thermal instrument" themes, or follow the system
- 🔒 In-app privileged-helper install (single native prompt, no Terminal)
- 🚀 Optional launch at login (General → Startup)
- 🗑 Uninstall apps together with their settings, caches, launch agents, daemons and helpers (all moved to the Trash)
- 🫥 Hide menu bar icons you rarely use behind ‹, Bartender-style, with no permissions (macOS 13+)
- 🔋 Battery: charge, health, live power flow and 30 days of history charts (charge, power, current, temperature) without administrator access, plus an optional charge limit with sailing mode (through the helper)
- ⬆️ Built-in update check with optional one-click self-update
- 🪶 Tiny native SwiftUI app — no Electron, no background bloat

## Screenshots

| Menu bar | Fan curve (dark) | Fan curve (light) |
|---|---|---|
| <img src="assets/menu.png" width="240"> | <img src="assets/curve-dark.png" width="240"> | <img src="assets/curve-light.png" width="240"> |

## Install

### Download (recommended)

Grab the latest **`OmniStats.dmg`** from the
[Releases page](https://github.com/SuooL/OmniStats/releases/latest), open it, and
drag **OmniStats** into Applications. It isn't notarized, so the first launch is
blocked: on macOS 15 and later choose **System Settings → Privacy & Security →
Open Anyway**; on macOS 13–14 right-click the app → **Open**. Or run
`xattr -dr com.apple.quarantine /Applications/OmniStats.app`.

Releases are not notarized. From 1.6.0 they are signed with one fixed
self-signed certificate, and macOS ties the privacy permissions you grant (such
as Full Disk Access) to that signature, so they should carry over to later
updates. Earlier releases were ad-hoc signed, so the update to 1.6.0 asks for
them once more.

### Build from source

Requires the Command Line Tools (`xcode-select --install`); full Xcode not needed.

```bash
git clone https://github.com/SuooL/OmniStats.git
cd OmniStats
make
open dist/OmniStats.app
```

Source builds are signed ad-hoc (pass `SIGN_ID="<certificate name>"` to sign
with your own certificate). If Gatekeeper blocks the first launch, use **Open
Anyway** as above, or:

```bash
xattr -dr com.apple.quarantine dist/OmniStats.app
```

### Enable fan control

Click **Enable fan control** in the app and authorize once — OmniStats installs a
small root helper (LaunchDaemon) for you. No Terminal required. Remove it anytime
from **About → Remove helper**.

## How fan control works

Apple Silicon fans are governed by the SMC. OmniStats controls a fan by writing
two SMC keys as root:

| Key       | Meaning                                       |
|-----------|-----------------------------------------------|
| `F<n>md`  | mode — `0` = firmware auto, `1` = manual       |
| `F<n>Tg`  | target RPM (clamped to `F<n>Mn`…`F<n>Mx`)      |

Sequence: set `F<n>md = 1`, then write `F<n>Tg`. Note the **lowercase** `md` on
M-series Macs (older/Intel used `F0Md`); OmniStats probes both. Machines without
fans (e.g. MacBook Air) fall back to monitor-only mode.

Temperatures are read from the private `IOHIDEventSystemClient` thermal sensors;
fan RPM and power from the SMC.

## How battery charge control works

The root helper enforces the limit itself, so it keeps working while the app is
closed.

- Every 10 s, and on wake, it reads the charge from `AppleSmartBattery` and
  pauses charging at your limit by writing the SMC key `CHTE` (`CH0B`/`CH0C` on
  older firmware). Charging resumes only once the charge falls to the "resume"
  level (sailing mode), so the battery doesn't cycle around the limit.
- On newer firmware that locks direct SMC charge writes (macOS 15.8 / 26.7 /
  27+), the helper automatically falls back to macOS's native `PowerUIAgent`
  smart-charging policy (`com.apple.smartcharging.topoffprotection`), keeping
  20–100 % limits, sailing mode (holding on wall pass-through power without
  forced draining), heat protection and Top Up, and restoring any prior System
  Settings limit when disabled or uninstalled.
- On SMC backends, **macOS's own charge limit** (System Settings › Battery,
  macOS 26.4+) stays in place as a safety net; if your limit is above it, the
  Battery pane tells you to raise it. If neither backend is available, the pane
  points to macOS's own limit.
- Options: pause charging before sleep, and stay out of idle sleep until the
  limit is reached. **Charge to full now** lifts the limit until you unplug.
- **Heat protection** pauses charging while the battery is above a temperature
  you choose (30–50 °C) and resumes 3 °C below it, even during a full charge.
- **MagSafe LED**: leave it to macOS, show the charge state (orange while
  charging, green otherwise), or turn it off. Choosing "System" again hands it
  back to macOS.
- **Schedules** (Battery pane) repeat an action on chosen weekdays and times:
  set a limit, charge to full, or turn the limit on or off. They run while
  OmniStats is running; anything missed during sleep runs on wake (within 12 h).
- **Automation**: Shortcuts' "Open URL" action (or `open` in Terminal) can drive
  the limit. Only charge-limit actions are exposed this way:

  | Link | Action |
  |---|---|
  | `omnistats://battery/limit?value=80` | Turn the limit on at 80 % (20–100) |
  | `omnistats://battery/enable`, `…/disable` | Turn the limit on or off |
  | `omnistats://battery/topup` (`?enabled=0` to cancel) | Charge to full until unplugged |
  | `omnistats://battery/led?mode=status` (`system`, `off`) | MagSafe LED mode |
  | `omnistats://settings/battery` | Open the Battery pane |

- **Discharge & calibration** pause the power adapter (SMC `CHIE`) so a
  plugged-in Mac runs from its battery: discharge to a chosen level, keep it
  down at the limit automatically, or calibrate (full → hold 1 h → 15 % → full →
  hold 1 h → back to the limit, every step automatic; full means macOS reports
  the charge finished, which can come a while after the screen shows 100 %). Discharging is as fast as the Mac's use: lightly used, the run
  takes most of a day, so the step to 15 % gets up to 24 h, and Low Power Mode
  is switched to Automatic during it and restored afterwards. These are
  deliberately not reachable from links or schedules.
- **History** records the battery once a minute, when macOS's battery gauge
  refreshes (no polling), and keeps 30 days in
  `~/Library/Application Support/OmniStats` (about 1.2 MB, never uploaded). The
  Battery pane charts charge, power, current and temperature over 2 hours to
  30 days with one crosshair across all four, estimates the time to your limit
  (macOS only times a charge to 100 %) or to empty, totals today's energy and
  time held at the limit, and plots capacity once a day. Gaps are times the
  Mac slept or OmniStats wasn't running.

## Uninstalling apps

**Settings → Uninstall Apps** lists the apps in /Applications and ~/Applications
(Apple's own apps excluded) and finds what each one leaves behind: data,
caches, preferences, containers, saved state, web data, launch agents and
daemons, privileged helpers and install receipts. Everything you keep ticked
goes to the Trash, so it can be restored.

- Matching is by bundle identifier first; folders that only share the app's
  name are labelled "By name", and generic or shared vendor folders (Google,
  Microsoft, "Uninstaller", …) are never matched by name. Launch daemons are
  also found by the app they point to.
- The app itself goes first; if macOS refuses (App Management), nothing else
  is touched and the pane says how to proceed.
- Items in system folders are moved by `omnistats-cleaner`, a small tool that
  runs once behind an administrator prompt. It accepts only direct children of
  a fixed set of folders, refuses symlinks and `..`, runs no shell and moves
  rather than deletes.
- Other apps' containers need Full Disk Access; without it they stay unticked.
  Ad-hoc signed builds (source builds, releases before 1.6.0) lose it on every update.
- Each uninstall writes a log to `~/Library/Logs/OmniStats`.
- **Reset…** keeps the app and moves only the selected data, caches and
  settings to the Trash; the app bundle, its launch agents, daemons, helpers
  and install receipt stay, so it starts as if freshly installed.
- Apps installed with Homebrew are labelled as such. Their cask's own cleanup
  list (`zap`) is added to the items (labelled "Homebrew"), but only paths the
  uninstaller would accept anyway: never a home or Library root, and outside
  your home folder only what `omnistats-cleaner` may move. Removing a cask app
  here leaves Homebrew's record behind, so the pane offers
  `brew uninstall --zap --cask <token>` to copy instead.
- **Leftovers of deleted apps** scans for files named after apps that are no
  longer installed (or known to Launch Services anywhere else). Only
  reverse-DNS names count; anything belonging to an installed app or another
  app from the same vendor, SDK and system data (Amplitude, Crashlytics, CUPS,
  Swift PM, …) and command-line tools' settings are left out, and launch jobs
  count only when their program is gone. Nothing is ticked until you review
  it.

## Menu bar icons

**Settings → Menu Bar Icons** (off by default) tucks rarely used menu bar icons
behind a ‹ control next to OmniStats' icon, with **no Accessibility or Screen
Recording permission** required:

- **macOS 13–26 (divider mode):** adds ‹ and a `|` divider (plus an optional
  dashed `┆` always-hidden divider). Hold ⌘ and drag icons left of `|` to hide
  them; when collapsed, the divider widens to push everything left of it
  off-screen. If `|` ends up right of ‹, OmniStats refuses to collapse so ‹
  cannot vanish.
- **macOS 27 and later (app allowlist mode):** macOS 27 renders the menu bar as
  one unified `MenuBarAgent` window and drops over-wide spacers, so OmniStats
  places only ‹ in the menu bar and lets you pick **Shown / Hidden / Always**
  per app in Settings, applying visibility natively through the system menu bar
  service. (OmniStats must live in `/Applications` for macOS 27 to keep ‹
  visible while other apps are hidden.)
- Click ‹ (or press your global shortcut) to reveal hidden icons; ⌥-click or
  right-click ‹ to reveal always-hidden ones too. Icons hide again automatically
  after your chosen delay once the pointer leaves the menu bar, and quitting
  OmniStats restores every icon automatically.

## Hardware-friendly control

Fan speed is never yanked around. Three layers keep it smooth:

1. **Temperature smoothing** — the driving temperature is an exponential moving
   average (~6 s), so brief spikes don't make fans surge.
2. **Hysteresis deadband** — if the new target is within a small band of the
   current command, nothing changes (no constant micro-adjusting).
3. **Slew-rate limiting** — when it does change, the commanded speed moves by a
   bounded step per second, ramping gradually.

All three are tunable under **Fans → Advanced**, with a one-click restore.

## Safety & security

- Targets are clamped to each fan's own `Mn`…`Mx` range.
- A **watchdog** reverts every fan to firmware auto if the app disconnects or
  hangs; quitting the app also reverts.
- Only the tiny `omnistats-smcd` helper runs as root; it verifies the peer uid so
  other local accounts can't hijack your fans. When the helper is signed with a
  certificate, it also checks the connecting app's code signature, so only
  OmniStats signed with the same certificate can send it commands. Releases are
  certificate-signed from 1.6.0; ad-hoc builds (source builds, older releases)
  rely on the console-user check.
- Charge control fails towards charging: the helper allows charging again when
  it exits (uninstall, shutdown), when the battery can't be read, and when the
  limit is turned off. It writes nothing while another charge manager (AlDente,
  batt, Battery Toolkit) is running, and never touches the charging keys unless
  you turn the limit on.
- Pausing the adapter is the one control that could drain a plugged-in Mac, so
  OmniStats restores it the moment you unplug (SMC `AC-W` tells a real unplug
  from its own pause), before the Mac sleeps, when the target, a 10 % floor or
  an 8-hour limit (24 hours for calibration's discharge to 15 %) is reached,
  when the battery can't be read, when another
  charge manager appears, and whenever the helper starts or stops.

## Updates

**About → Software update** checks GitHub Releases and can download & install a
newer build in place. Releases are produced by tagging `vX.Y.Z` (see
[CONTRIBUTING](CONTRIBUTING.md)).

## Roadmap

- [x] Network throughput module
- [x] CPU process rankings, GPU utilization and system memory
- [x] Startup-disk capacity
- [ ] Disk activity & battery health
- [ ] Per-fan independent curves
- [ ] Homebrew cask

## Contributing

Branch workflow is `feature/*` → `dev` → `main`. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
