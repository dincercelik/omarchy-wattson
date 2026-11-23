# Wattson

An Omarchy bar widget that tells you what is draining your laptop battery and
what to do about it.

![Wattson panel](preview.png)

While you're on battery, Wattson runs a short `powertop` measurement every few
minutes. It finds the apps and devices using the most power and turns them
into plain advice: dim the screen, close the busy browser, quit an idle
Electron app, turn off Bluetooth, or apply the kernel power settings powertop
recommends. When drain goes over your threshold (12 W by default), you get a
notification naming the main culprit. Clicking it opens the panel.

Nothing is measured on AC power. The bar's watts reading comes straight from
the battery (a small sysfs read every 30 seconds); powertop only runs for the
measurements.

## Requirements

- Omarchy with the Quickshell-based shell
- A laptop battery that reports power or current/voltage in `/sys/class/power_supply`
- `powertop` (`omarchy pkg add powertop`)
- `python3`, `wl-copy` (wl-clipboard) and `brightnessctl`, which Omarchy ships

## Install

    omarchy plugin add https://github.com/dincercelik/omarchy-wattson --enable

The plugin lands in `~/.config/omarchy/plugins/dincercelik.wattson/` and is
added to the right side of the bar. Then run the one-time setup below.

## Setup (once)

powertop needs root. The setup script installs a root-owned copy of
`bin/powertop-report` to `/usr/local/lib/wattson/`, plus a sudoers rule that
lets your user run that helper, and nothing else, without a password. The
helper only accepts a measurement length of 10, 20, 30 or 60 seconds; sudo
refuses any other argument and the helper rejects it too.

    sudo ~/.config/omarchy/plugins/dincercelik.wattson/setup

Where there's no terminal to type a password (for example a command run by an
agent), use `pkexec` and approve the dialog:

    pkexec ~/.config/omarchy/plugins/dincercelik.wattson/setup

Until setup is done, the panel shows a notice with the command and a copy button.

## Using it

- **Left-click** the bolt to open the panel. **Right-click** shows or hides the watts label.
- **Measure now** (or Enter while the panel is open) runs a measurement right away, even on AC.
- **Check every** sets how often to measure on battery: 5, 10, 15, 30 or 60 minutes.
- **Measure for** sets how long each measurement runs: 10, 20, 30 or 60 seconds.
  Longer gives steadier per-app numbers but uses more power while it runs.

Wattson never runs a fix by itself. Each suggested command has a copy button and
you run it yourself. When it suggests kernel tuning, it leaves out:

- autosuspend for keyboards, trackpads, Touch Bars and headsets, which can make input lag;
- powertop's CPU energy-preference and P-state floor settings, which raise drain
  when a power-saver profile is active.

## Settings

These are in the shell's plugin settings, and the panel controls write to the same keys in
`~/.config/omarchy/shell.json`:

| Key | Default | Meaning |
| --- | --- | --- |
| `intervalMinutes` | 15 | How often to measure on battery |
| `measureSeconds` | 20 | Length of each measurement (10, 20, 30, 60) |
| `thresholdWatts` | 12 | Highlight the icon and notify above this draw |
| `notify` | true | Send notifications |
| `cooldownMinutes` | 60 | Don't repeat a notification about the same culprit within this time |
| `showWatts` | true | Show the watts label on the bar |

From a script or keybinding:

    omarchy-shell dincercelik.wattson open          # also: close, toggle
    omarchy-shell dincercelik.wattson measure
    omarchy-shell dincercelik.wattson toggleWatts
    omarchy-shell dincercelik.wattson setInterval 15   # minutes, 5-120
    omarchy-shell dincercelik.wattson setDuration 20   # seconds: 10, 20, 30 or 60

## Privacy and security

- Everything stays on your machine. Wattson makes no network requests.
- powertop's report includes process command lines. Wattson only shows the
  program name, cleans and length-limits all text, and renders it as plain text.
- Suggested commands are copied to the clipboard, never executed.

## Updating

    omarchy plugin update dincercelik.wattson

setup installs a *copy* of the root helper, so an update to
`bin/powertop-report` doesn't reach it on its own. If an update's notes say the
helper changed, run setup again so the installed copy matches.

## Uninstall

    sudo ~/.config/omarchy/plugins/dincercelik.wattson/setup --remove
    omarchy plugin remove dincercelik.wattson

## Limitations

- Per-app watt estimates need hardware that powertop can model. Where it can't
  (many recent laptops), Wattson ranks apps by CPU time and wakeups instead.
- The panel follows Omarchy's language setting, but the advice text is English only for now.

## Development

- `bin/wattson-status` reads the battery, runs the helper, and turns the powertop CSV into advice as JSON
- `bin/powertop-report` is the root helper that setup installs
- `Model.js` decides notifications and formats values; `Panel.qml` draws the bar icon and panel

Run the tests:

    python3 -I -m unittest discover -s tests -p 'test_*.py'
    node --test tests/
