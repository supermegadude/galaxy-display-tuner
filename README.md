# Galaxy Display Tuner (One UI 9)

[![Lint and build](https://github.com/supermegadude/galaxy-display-tuner/actions/workflows/build.yml/badge.svg)](https://github.com/supermegadude/galaxy-display-tuner/actions/workflows/build.yml)
[![Latest release](https://img.shields.io/github/v/release/supermegadude/galaxy-display-tuner)](https://github.com/supermegadude/galaxy-display-tuner/releases/latest)
[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)

A root module that tunes SurfaceFlinger frame pacing and touch-to-display latency on Samsung Galaxy phones running **One UI 9 (Android 17)**. It is a ground-up rewrite of [LeanxModulostk/DisplayOverclocking](https://github.com/LeanxModulostk/DisplayOverclocking), which targeted Adreno devices on Android 11–14.

* **Primary target:** Galaxy S23 Ultra (SM-S918U1 / SM-S918B, Snapdragon 8 Gen 2 "kalama").
* **Other Samsung phones on Android 14+** install with a warning: the timing logic is chip-agnostic, but the values are untested there.
* **Ships with a WebUI** to switch profiles, audit the live display state and measure frame pacing and touch latency on the phone itself.

> [!IMPORTANT]
> **Testing status.** The scripts were checked against the AOSP `android-17.0.0_r2` SurfaceFlinger source and exercised end to end on a simulated SM-S918U1, including boot-safety scenarios. They have **not yet been run on a physical S23 Ultra.** Samsung's SurfaceFlinger can differ from AOSP. Several layers protect against boot loops (below), but keep a way to boot into safe mode, and please [report results](https://github.com/supermegadude/galaxy-display-tuner/issues).

---

## Contents

* [What it does](#what-it-does)
* [Profiles](#profiles)
* [Install](#install)
* [Using the WebUI](#using-the-webui)
* [Architecture](#architecture)
* [Safety](#safety)
* [Technical findings: legacy module vs. Android 17](#technical-findings-legacy-module-vs-android-17)
* [Build from source](#build-from-source)
* [Credits and license](#credits-and-license)

## What it does

On every frame, SurfaceFlinger wakes the app some time before the next display refresh (vsync) and wakes itself a little later to compose the result. Since Android 12, these wake-ups are set as **work durations**: how long the app and SurfaceFlinger each get before the frame is shown. The app samples touch input when it wakes, so the total budget (*app duration + SF duration*) is roughly the input-to-display latency that SurfaceFlinger adds.

* **Shorter budget:** touch input reaches the screen sooner, but each frame has less time to finish, so heavy apps may drop more frames.
* **Longer budget:** smoother under load, but more latency.

The module sets these durations at boot from a profile you choose. It checks for the firmware conditions that would crash SurfaceFlinger, and it can optionally hold the panel at 120 Hz. Everything is runtime properties and one settings value: no partition files are overlaid.

## Profiles

| Profile | SurfaceFlinger timing (app + SF) | Refresh floor | Notes |
|---|---|---|---|
| Efficiency | firmware | adaptive | `frame_rate_multiple_threshold=120`: content below 60 fps does not hold 120 Hz |
| Balanced (default) | 16.6 + 10.5 = 27.1 ms (~3.3 frames @120 Hz) | adaptive | AOSP/Pixel reference values |
| Fast | 12.5 + 8.3 = 20.8 ms (2.5 frames) | adaptive | lower touch-to-display latency |
| Ultra (experimental) | 8.3 + 6.8 = 15.1 ms (~1.8 frames) | 120 Hz | more dropped frames in heavy apps, more battery |
| Stock | untouched | untouched | module off |

Each profile sets all six durations: `debug.sf.{late,early,earlyGl}.{sf,app}.duration`. The early and earlyGl pairs, used during refresh-rate transitions and GPU composition, get the same or slightly longer values than the late pair. The table in [`common.sh`](common.sh) is the only place profile values are defined.

**When changes apply:**

* **The refresh-rate floor** (Ultra only) applies **immediately** through `settings put system min_refresh_rate`.
* **SurfaceFlinger timing** applies **after a reboot.** SurfaceFlinger reads its timing props only when it starts. The module sets them immediately, the WebUI shows a reboot banner, and the audit marks those rows *pending* until you reboot. Android 17 has no durable way to change them at runtime: backdoor transaction 1018 only shifts the app wake-up until the next refresh-rate change.

Your choice is saved in `/data/adb/galaxy_display_tuner/config.conf` and kept across reboots and module updates.

## Install

### Requirements

| | |
|---|---|
| Root manager | **KernelSU**, **KernelSU-Next**, **APatch** (full WebUI), **Magisk 26+** (no WebUI; config file and Action button), or **MMRL / WebUI X** to open the WebUI on Magisk |
| Device | Samsung, arm64. Primary target: Galaxy S23 Ultra (SM-S918*) |
| Android | 14 (API 34) or newer. Built for Android 17 / One UI 9 |
| Install from | the root manager app. Recovery installs are refused. |

### Steps

1. Download `galaxy_display_tuner-<version>.zip` from [Releases](https://github.com/supermegadude/galaxy-display-tuner/releases/latest).
2. In your root manager, open **Modules → Install from storage** and pick the zip.
3. Read the installer output. It reports:
   * the device and platform it detected
   * whether the firmware sets any phase-offset props that make SurfaceFlinger tuning unsafe
   * conflicting modules that also set `debug.sf.*`
4. Reboot.
5. Open the module's WebUI (KernelSU / APatch: tap the module card) and check that the **Status & fix audit** is all *pass*.

**Updates:** the module declares an `updateJson`, so KernelSU, APatch and Magisk offer new releases from the module list. Your profile is kept.

**Upgrading from the original `adrenodisplay` module:** no need to uninstall it first. The installer marks it for removal so both don't run at once.

**Uninstall:** remove the module in your root manager and reboot. `uninstall.sh` restores `min_refresh_rate` and deletes `/data/adb/galaxy_display_tuner/`.

### Without the WebUI (Magisk)

* **Action button** (Magisk 28+, KernelSU, APatch): cycles Efficiency → Balanced → Fast → Ultra → Stock and prints whether a reboot is needed.
* **Shell:** `su -c sh /data/adb/modules/galaxy_display_tuner/apply_profile.sh fast`
* **Config file:** edit `PROFILE=` in `/data/adb/galaxy_display_tuner/config.conf`, then reboot.

## Using the WebUI

The WebUI is three local files (`webroot/index.html`, `style.css`, `app.js`). It makes no network requests and loads nothing from a CDN. It talks to the module only through the root manager's `ksu.exec` bridge, and only runs the module's own `apply_profile.sh` and `status.sh`, plus a reboot you confirm.

### Profile switcher

Tap a profile to apply it through `apply_profile.sh`. Ultra asks for confirmation first. The refresh floor changes at once. A banner offers a reboot when SurfaceFlinger timing still needs one.

### Status & fix audit

`status.sh` reads live state (`getprop`, `settings get system`, `dumpsys SurfaceFlinger --scheduler`) and compares it with what the selected profile should produce:

| Group | What is checked |
|---|---|
| Props | durations-mode flag, all six durations, frame-rate threshold |
| Running | the durations SurfaceFlinger is actually using, parsed from its scheduler dump |
| Refresh | `min_refresh_rate` and `peak_refresh_rate` |
| Safety | SurfaceFlinger abort conditions, safety standby, bootloop guard, legacy module, conflicting modules |

Each row is *pass*, *fail* (wrong value, or a state that would make SurfaceFlinger abort), *pending* (set, but SurfaceFlinger is still running the boot-time values), *warn* or *info*. The module log is at the bottom.

### Speed tests

All of these run inside the WebView and use the panel's real refresh rate:

* **Frame pacing:** 5 s of `requestAnimationFrame` with a moving ball. Reports:
  * refresh rate and average fps
  * frame-time jitter (σ), p99 and worst frame
  * dropped frames and smoothness %
  * a live frame-time graph with 8.33 ms (120 Hz) and 16.67 ms (60 Hz) guides
* **Touch latency:** 15 taps. Uses `event.timeStamp`, which Android WebView sets from the kernel touch event. Reports:
  * time from the touch event to the page handler
  * time to the next frame and to the frame after that
  * dragging shows the touch report rate (through `getCoalescedEvents`)
* **Scroll smoothness:** a 4 s auto-scroll of a 400-row list, or your own fling. Reports dropped frames and smoothness.
* **Before / after:** keeps the latest result of each test, grouped by the timing SurfaceFlinger was running at the time. Run the tests, switch profile, reboot, and run them again to compare.

**Limits:** a web page can't see the time the touch controller takes before the kernel event, or what happens after the compositor hands off the frame. Full touch-to-photon latency needs a high-speed camera. The tests do show differences between profiles in refresh rate, frame pacing and input-to-frame latency.

## Architecture

```
boot ─► post-fs-data.sh ──► common.sh: apply_sf_props(profile)   (before SurfaceFlinger starts)
            │  bootloop guard, firmware snapshot
            ▼
        service.sh ───────► crash-loop watcher until boot completes
                            common.sh: apply_refresh(profile)     (settings, after boot)
                            log live durations, module-list status

WebUI / Action button ─► apply_profile.sh <profile>
                            save config → restore firmware values → apply_sf_props → apply_refresh
                            prints sf|refresh|reboot|ok lines for the WebUI

WebUI audit ───────────► status.sh   (read-only: meta|prof|check|log lines)
```

| File | Role |
|---|---|
| [`common.sh`](common.sh) | profile table, prop keys, safe apply/restore, shared helpers |
| [`post-fs-data.sh`](post-fs-data.sh) | bootloop guard, firmware snapshot, applies SF props before SurfaceFlinger starts |
| [`service.sh`](service.sh) | crash-loop watcher, refresh floor, logs live SF timing |
| [`apply_profile.sh`](apply_profile.sh) | profile switch used by the WebUI, Action button and shell |
| [`status.sh`](status.sh) | read-only live audit for the WebUI |
| [`action.sh`](action.sh) | Action button: cycles profiles |
| [`customize.sh`](customize.sh) | installer checks, legacy cleanup, conflict scan, config migration |
| [`uninstall.sh`](uninstall.sh) | restores `min_refresh_rate`, removes state |
| [`config.conf`](config.conf) | config template (live copy in `/data/adb/galaxy_display_tuner/`) |
| [`webroot/`](webroot) | WebUI |
| [`build.sh`](build.sh) | reproducible zip build (dev only, not shipped) |
| [`update.json`](update.json) | update feed for root managers (dev only, not shipped) |

State lives in `/data/adb/galaxy_display_tuner/` (mode 0700): `config.conf`, a snapshot of the firmware's own values (`stock.props`), the boot counter and `tuner.log`. The log is rotated at 64 KB.

## Safety

* **No partition overlays.** Everything is a runtime property, gone once the module is removed and the phone reboots. The optional `min_refresh_rate` is restored on profile switch and on uninstall.
* **SurfaceFlinger abort check.** In durations mode, SurfaceFlinger calls `LOG_ALWAYS_FATAL` if a phase-offset prop is also set (`validateSysprops()`, verified on `android-17.0.0_r2`). Every apply runs this check first:
  * If `ro.surface_flinger.vsync_*_phase_offset_ns` is set, it can't be changed, so the module stays stock ("standby") and the audit says why.
  * If `debug.sf.*phase_offset_ns` is set, it is set to `-1`, which SurfaceFlinger treats as unset. Each write is read back. Set `NEUTRALIZE_PHASE_OFFSETS=0` to keep timing stock instead.
  * The durations-mode flag is set **last**, only after every other write was verified.
* **Crash-loop self-heal.** If SurfaceFlinger restarts twice before boot completes, the module restores the firmware values and disables itself.
* **Bootloop guard.** After two boots in a row that don't complete, the third runs stock and the module disables itself.
* **Safe mode** (hold Volume Down during boot) disables every module.

## Technical findings: legacy module vs. Android 17

The original module (`adrenodisplay`, v6.99.1, 2023) worked by copying the phone's `/vendor/build.prop` into the module, editing it, and overlaying it back over `/vendor`. Analysing it against the Android 17 display pipeline found:

| Legacy | Problem on modern Android | Now |
|---|---|---|
| Copied `/vendor/build.prop` into the module, then deleted every line containing `offset` or `keystore` | The copy is frozen at install time and goes stale after every OTA. Deleting keystore props can break keystore and attestation. | No overlay at all. Runtime props only. The legacy module is flagged for removal on install. |
| Turned on `debug.sf.use_phase_offsets_as_durations=1` without checks | SurfaceFlinger aborts (boot loop) if the vendor also sets phase offsets | Checked against every abort condition before each apply |
| Set only 3 of the 6 durations (`late.sf`, `late.app`, `earlyGl.app`) | The other three fall back to members that are read before they are initialised | All six set |
| No awareness of `.experimental` duration keys | Android 17 reads `<key>.experimental` first when the `use_experimental_work_duration` flag is on, which would hide the module's values | Handled: overrides are updated too when present |
| `debug.sf.treat_170m_as_sRGB=1` | A colour tweak for BT.601 video, unrelated to smoothness | Removed |
| `debug.sf.frame_rate_multiple_threshold=120` always on | A power-saving setting (lets 60 fps content drop the panel from 120 Hz), the opposite of a speed tweak | Only in the Efficiency profile |
| Wrote to `/data/adb/modules_update/$MODID` directly | Breaks on KernelSU and APatch | Uses `$MODPATH` |
| `cp …/privapp-permissions-platform.xml$NVBASE/…` | Missing space: the copy always failed | Removed (not needed) |
| `set_perm_recursive $MODPATH 0 0 0777 0777` | World-writable root scripts | Installer defaults (0755 / 0644) |
| `update-binary` opened a Telegram link on install | Unwanted side effect | Removed (official template) |
| `service.sh`: `set start vsync`, `[[ … ]]` | Did nothing (sets positional parameters). `[[` is a bashism. | Real service stage: watcher, refresh floor, status |
| "Uninstall the previous version before updating" | Manual updates | `updateJson` in-place updates; config kept |

Other Android 17 findings the rewrite relies on:

* **Configstore is gone.** SurfaceFlinger reads `ro.surface_flinger.*` and `debug.sf.*` props directly, and treats an empty value or `-1` as unset. That is why `-1` safely neutralises a firmware phase offset.
* **The live durations are printed by `dumpsys SurfaceFlinger --scheduler`** (from `VsyncConfiguration::dump`), not `--vsync`. The audit parses this to show what SurfaceFlinger is really running.
* **`debug.sf.frame_rate_multiple_threshold` is read when a display registers.** Like the durations, it takes effect after a reboot.
* **`min_refresh_rate` / `peak_refresh_rate`** in `Settings.System` apply live, which is how the Ultra floor works without a reboot.

## Build from source

```sh
./build.sh   # -> dist/galaxy_display_tuner-<version>.zip
```

The build stages the module files with fixed permissions and the last commit's timestamp, so the same commit produces a byte-identical zip on macOS and Linux. It fails on:

* a missing file
* CRLF line endings
* an `update.json` that doesn't match `module.prop`

Dev-only files (`build.sh`, `.github/`, `update.json`, `CHANGELOG.md`) are not shipped.

Every push and pull request runs [the CI workflow](.github/workflows/build.yml):

* ShellCheck on all scripts (POSIX `sh`, style level)
* a check that `webroot/` has no remote URLs
* the build itself
* a zip-layout check

It then uploads the zip as an artifact.

**Releasing:**

1. Bump `version` / `versionCode` in `module.prop` and `update.json`.
2. Add a `CHANGELOG.md` entry.
3. Commit and tag `vX.Y.Z`.
4. Attach `./build.sh`'s output to the GitHub Release.

## Credits and license

* **yexCm** and **LeanxModulostk** for the original [DisplayOverclocking](https://github.com/LeanxModulostk/DisplayOverclocking) module and the idea behind it.
* **topjohnwu** for Magisk and the module installer template.
* The **KernelSU** team for the WebUI API.

Released under the [GNU GPL v3.0](LICENSE). The original project was published without a license; this repository is an independent rewrite that keeps only its concept and default Balanced values, credited above.
