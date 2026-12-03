# Galaxy Display Tuner (One UI 9)

[![Lint and build](https://github.com/supermegadude/galaxy-display-tuner/actions/workflows/build.yml/badge.svg)](https://github.com/supermegadude/galaxy-display-tuner/actions/workflows/build.yml)
[![Latest release](https://img.shields.io/github/v/release/supermegadude/galaxy-display-tuner)](https://github.com/supermegadude/galaxy-display-tuner/releases/latest)
[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)

> [!NOTE]
> **Credits, attribution & fork notice.** This project is a heavily modified fork of **[LeanxModulostk/DisplayOverclocking](https://github.com/LeanxModulostk/DisplayOverclocking)**, published by **LeanxModulostk** with module authorship credited to **yexCm**. The upstream git history is preserved in this repository.
>
> * **From the original:**
>   * the idea of switching SurfaceFlinger to work-duration timing for lower touch latency
>   * the default timing values, kept as the Balanced profile
>   * the `frame_rate_multiple_threshold` tweak, kept in the Efficiency profile
>   * the Magisk module layout
> * **Rewritten or added here:**
>   * every script
>   * device and panel detection
>   * the safety layers
>   * the WebUI and its tests
>   * the build and update pipeline
>
> Details are in [NOTICE](NOTICE) and [Technical findings](#technical-findings-upstream-module-vs-android-17). Thank you to the original authors.

A root module that tunes SurfaceFlinger frame pacing and touch-to-display latency on **Samsung Galaxy phones and tablets running One UI 9 (Android 17)**. It reads each device's refresh rates and SoC at install and boot, and offers only the profiles that suit that panel.

> [!WARNING]
> **Disclaimer: use at your own risk.** Rooting your phone and flashing modules already carry risk. I am not responsible for any harm to your device: bricks, boot loops, data loss, a tripped Knox flag, a voided warranty, or anything else that happens from using this module. The safety checks reduce the risk but can't remove it. Back up your data and know how to boot into safe mode (hold Volume Down during boot) before you install. This software comes with no warranty, as stated in sections 15–16 of the [GPL-3.0](LICENSE).

## Device support

| | |
|---|---|
| **Verified hardware** | **Galaxy S23 Ultra** (SM-S918U1 / SM-S918B, Snapdragon 8 Gen 2), One UI 9 / Android 17. The maintainer flashed and ran v7.1.0 on a physical device. The v7.2.0 device-detection changes were tested in the simulator, including on the S23 Ultra configuration. |
| **Broad compatibility** | Any Samsung Galaxy on One UI 9 (Android 17), arm64: Snapdragon, Exynos or MediaTek; fixed 60 Hz, 90 Hz, 120 Hz or variable (LTPO) panels. Capabilities are detected on the device, not assumed. |
| **Also installs on** | Samsung devices on Android 14–16 (API 34+), with a warning. Same SurfaceFlinger logic, less tested. |
| **Refused** | Non-Samsung devices, non-arm64 devices, and installs from recovery. |

Only the S23 Ultra has been run on real hardware. Other configurations were exercised in a device simulator that mimics their `getprop` and `dumpsys display` output:

* Exynos 2400 with an LTPO 20–120 Hz panel
* Exynos 1380 at 60/120 Hz
* Helio G99 at 60/90 Hz
* a 60 Hz-only MediaTek device
* a device whose display modes can't be read

Reports from other models are welcome in [Issues](https://github.com/supermegadude/galaxy-display-tuner/issues).

### How it adapts to each device

| What | How it's detected | What depends on it |
|---|---|---|
| Panel refresh rates | `dumpsys display` (each `Display.Mode` prints `fps=<rate>`). Read at install and after every boot, then cached in `/data/adb/galaxy_display_tuner/panel.conf` for `post-fs-data`, which runs before the display stack exists. | Which profiles are offered, the Ultra refresh floor, the Efficiency threshold, the WebUI frame budgets and graph lines |
| SoC | `ro.soc.model`, `ro.soc.manufacturer`, `ro.board.platform` | Shown in the installer, the WebUI and the audit. Profiles do not depend on the chip: SurfaceFlinger timing works the same on Snapdragon, Exynos and MediaTek. |
| Model | `ro.product.model` | Shown, and marks the verified S23 Ultra. Nothing else is model-specific. |
| Firmware SurfaceFlinger props | `getprop` on every apply | Abort-condition checks, phase-offset neutralisation, `.experimental` overrides |
| Samsung Motion smoothness | `settings get secure refresh_rate_mode` | Shown in the audit only; never written |

The module writes **no sysfs, touch-controller or vendor nodes** on any device. Everything it changes is a `debug.sf.*` runtime property or `Settings.System.min_refresh_rate`, so there are no hardware-specific writes to guard or skip.

## Profiles

| Profile | SurfaceFlinger timing (app + SF) | Needs a panel of | Refresh floor | Notes |
|---|---|---|---|---|
| Efficiency | firmware | any | adaptive | `frame_rate_multiple_threshold` = panel top rate (max 120). Low-fps video and games stop holding the top rate. No effect on 60 Hz-only panels. |
| Balanced (default) | 16.6 + 10.5 = 27.1 ms | ≥ 60 Hz | adaptive | Upstream / AOSP-Pixel reference values |
| Fast | 12.5 + 8.3 = 20.8 ms | ≥ 80 Hz | adaptive | lower touch-to-display latency |
| Ultra (experimental) | 8.3 + 6.8 = 15.1 ms | ≥ 120 Hz | panel top rate | more dropped frames in heavy apps, more battery |
| Stock | untouched | any | untouched | module off |

**Why profiles need a minimum panel speed.** The durations are absolute times, but a frame lasts 8.3 ms at 120 Hz, 11.1 ms at 90 Hz and 16.7 ms at 60 Hz. A profile is offered only if, at the panel's top rate:

* the app gets at least one full frame (`late app duration` ≥ 0.99 × frame time), and
* app + SurfaceFlinger together get at least 1.5 frames.

Tighter than that would starve apps of render time and add stutter rather than remove latency. The thresholds come from `profile_required_hz` in [`common.sh`](common.sh):

| Panel | Profiles offered |
|---|---|
| 120 Hz and above | all |
| 90 Hz | Efficiency, Balanced, Fast, Stock |
| 60 Hz | Efficiency (no effect), Balanced, Stock |

**Enforcement.** The WebUI greys out profiles that don't fit. `apply_profile.sh` refuses them, and the Action button skips them. If a profile that doesn't fit is set by hand in `config.conf`, the module leaves SurfaceFlinger stock and the audit says why. When an update finds the saved profile no longer fits, the installer switches to Balanced.

**When changes apply:**

* **The refresh floor** (Ultra only) applies **immediately**.
* **SurfaceFlinger timing** applies **after a reboot.** SurfaceFlinger reads its timing props only when it starts. The WebUI shows a reboot banner, and the audit marks those rows *pending*. Android 17 has no durable way to change them at runtime.

Your choice is saved in `/data/adb/galaxy_display_tuner/config.conf` and kept across reboots and module updates.

## Install

**Requirements:**

* **Root manager:**
  * KernelSU, KernelSU-Next or APatch: full WebUI
  * Magisk 26+: config file and Action button; open the WebUI with MMRL / WebUI X
* **Device:** Samsung, arm64, Android 14 (API 34) or newer. Built for Android 17 / One UI 9.

**Steps:**

1. Download `galaxy_display_tuner-<version>.zip` from [Releases](https://github.com/supermegadude/galaxy-display-tuner/releases/latest).
2. In your root manager: **Modules → Install from storage**. Recovery installs are refused.
3. Read the installer output:
   * your device, SoC and panel refresh rates
   * which profiles this panel can use
   * any firmware props that make SurfaceFlinger tuning unsafe
   * conflicting modules
4. Reboot, open the module's WebUI and check that the **Status & fix audit** is all *pass*.

**Updates:** the module declares an `updateJson`, so KernelSU, APatch and Magisk offer new releases in place. Your profile is kept.

**Coming from upstream `adrenodisplay`:** no need to uninstall it first. The installer marks it for removal.

**Uninstall:** remove the module and reboot. `uninstall.sh` restores `min_refresh_rate` and deletes `/data/adb/galaxy_display_tuner/`.

**Without the WebUI:**

* **Action button** (Magisk 28+, KernelSU, APatch): cycles through the profiles that fit this panel.
* **Shell:** `su -c sh /data/adb/modules/galaxy_display_tuner/apply_profile.sh fast`
* **Config file:** edit `PROFILE=` in `/data/adb/galaxy_display_tuner/config.conf`, then reboot.

## Using the WebUI

Three local files with no network access. The WebUI runs only:

* the module's own `apply_profile.sh` and `status.sh`
* a reboot you confirm

**Header.** Model (marked *verified hardware* on the S23 Ultra), SoC, the panel's refresh range, Android and One UI version.

**Profile switcher.** Budgets are shown in frames at **your** panel's top rate. Profiles the panel is too slow for are greyed out with the panel speed they need. Ultra asks for confirmation.

**Status & fix audit** (`status.sh`). Reads live state and compares it with what the selected profile should produce:

| Group | Checks |
|---|---|
| Device & panel | SoC, detected refresh rates (fixed / adaptive / variable), whether the profile fits the panel, Samsung Motion smoothness setting |
| Safety | SurfaceFlinger abort conditions, safety standby, bootloop guard, legacy module, conflicting modules |
| Props | durations-mode flag, all six durations, frame-rate threshold |
| Running | the durations SurfaceFlinger is actually using (`dumpsys SurfaceFlinger --scheduler`) |
| Refresh | `min_refresh_rate`, `peak_refresh_rate` |

Each row is *pass*, *fail*, *pending* (set; reboot needed), *warn* or *info*.

**Speed tests**, measured in the WebView:

* **Frame pacing:** 5 s of `requestAnimationFrame`. Reports:
  * refresh rate, average fps, jitter (σ), p99, worst frame, dropped frames, smoothness
  * the share of the panel's top rate the WebView actually got
  * a graph with reference lines at your panel's top rate and at 60 Hz
* **Touch latency:** 15 taps, from the kernel touch timestamp (`event.timeStamp`) to the handler and the next two frames. Dragging measures the touch report rate.
* **Scroll smoothness:** auto-scroll or your own fling.
* **Before / after:** the latest result of each test, grouped by the timing SurfaceFlinger was running.

**Limits:** a web page can't see touch-controller time before the kernel event, or panel scan-out after composition. Full touch-to-photon latency needs a high-speed camera.

## Architecture

```
install ─► customize.sh ──► checks, detect_panel → panel.conf, profile fit report, config migration
boot ────► post-fs-data.sh ► bootloop guard, firmware snapshot,
                             apply_sf_props(profile)   (uses cached panel.conf: before SurfaceFlinger starts)
           service.sh ─────► crash-loop watcher, detect_panel (refresh cache),
                             apply_refresh(profile), log live durations, module-list status
WebUI / Action ► apply_profile.sh <profile>   detect_panel → fit check → save → restore firmware → apply
WebUI audit ───► status.sh                    read-only report (meta|prof|check|log lines)
```

| File | Role |
|---|---|
| [`common.sh`](common.sh) | profile table, panel/SoC detection, fit rule, prop keys, safe apply/restore |
| [`customize.sh`](customize.sh) | installer checks, device report, legacy cleanup, conflict scan, config migration |
| [`post-fs-data.sh`](post-fs-data.sh) | bootloop guard, firmware snapshot, applies SF props before SurfaceFlinger starts |
| [`service.sh`](service.sh) | crash-loop watcher, panel re-detection, refresh floor, live SF timing log |
| [`apply_profile.sh`](apply_profile.sh) | profile switch (WebUI, Action button, shell) |
| [`status.sh`](status.sh) | read-only live audit |
| [`action.sh`](action.sh) | Action button |
| [`uninstall.sh`](uninstall.sh) | restores `min_refresh_rate`, removes state |
| [`webroot/`](webroot) | WebUI |
| [`NOTICE`](NOTICE) | upstream attribution |
| [`build.sh`](build.sh), [`update.json`](update.json), [`.github/`](.github) | build, update feed, CI (not shipped) |

## Safety

* **No partition overlays and no sysfs writes.** Runtime props and one settings value only. Everything is gone after removal and a reboot.
* **SurfaceFlinger abort check** before every apply. In durations mode SurfaceFlinger `LOG_ALWAYS_FATAL`s if phase offsets are also set (`validateSysprops()`, `android-17.0.0_r2`):
  * If `ro.*` offsets are set, the module stays stock ("standby").
  * If `debug.sf.*` offsets are set, they are set to `-1`, with each write read back.
  * The durations flag is set last.
* **Panel fit check:** profiles too tight for the panel are refused or left in standby.
* **Crash-loop self-heal:** if SurfaceFlinger restarts twice before boot completes, the module restores firmware values and disables itself.
* **Bootloop guard:** after two boots in a row that don't complete, the third runs stock and the module disables itself.
* **Safe mode** (hold Volume Down during boot) disables every module.

## Technical findings: upstream module vs. Android 17

The upstream module (`adrenodisplay` v6.99.1, 2023) copied the phone's `/vendor/build.prop` into the module, edited it, and overlaid it back over `/vendor`. Analysed against the Android 17 display pipeline:

| Upstream | Problem on modern Android | Now |
|---|---|---|
| Copied `/vendor/build.prop`, deleted every line containing `offset` or `keystore`, overlaid it | Stale after every OTA. Deleting keystore props can break keystore and attestation. | Runtime props only |
| `debug.sf.use_phase_offsets_as_durations=1` with no checks | SurfaceFlinger aborts (boot loop) if the vendor sets phase offsets | Abort conditions checked first |
| Only 3 of 6 durations set | The rest fall back to members read before they are initialised | All six set. Android 17 `.experimental` overrides handled. |
| Same timing on every device ("60–120 Hz", "Adreno only") | Fixed durations starve apps on slower panels | Panel detection and a fit rule per profile |
| `debug.sf.treat_170m_as_sRGB=1` | Video colour tweak, unrelated | Removed |
| `frame_rate_multiple_threshold=120` always on | A power tweak, and meaningless on panels without 120 Hz | Efficiency only, set to the panel's top rate |
| Wrote to `modules_update/$MODID` directly | Breaks on KernelSU / APatch | `$MODPATH` |
| `cp …privapp-permissions-platform.xml$NVBASE/…` | Missing space: always failed | Removed |
| `set_perm_recursive $MODPATH 0 0 0777 0777` | World-writable root scripts | Installer defaults |
| `update-binary` opened a Telegram link | Unwanted side effect | Official template |
| `service.sh`: `set start vsync`, `[[ … ]]` | A no-op, and a bashism | Real service stage |
| "Uninstall before updating" | Manual updates | `updateJson`; config kept |

Other Android 17 facts the rewrite relies on:

* **Configstore is gone.** SurfaceFlinger reads props directly and treats empty or `-1` as unset.
* **Live durations are printed under `dumpsys SurfaceFlinger --scheduler`**, not `--vsync`.
* **`frame_rate_multiple_threshold` T** separates fixed-rate content below T/2 fps from modes at or above T Hz (`RefreshRateSelector.cpp`). It is read at display registration, so a reboot applies it.
* **One UI 9 reportedly adds low-rate modes** on LTPO panels (20, 26.67 and 40 Hz have been seen on recent flagships). The module only reads them to describe the panel; profile fit uses the top rate.

## Build from source

```sh
./build.sh   # -> dist/galaxy_display_tuner-<version>.zip
```

The build is reproducible: the same commit gives a byte-identical zip on macOS and Linux. It fails on:

* a missing file
* CRLF line endings
* an `update.json` that doesn't match `module.prop`

CI on every push and pull request:

* ShellCheck on all scripts
* a no-remote-URL check on `webroot/`
* the build itself
* a zip-layout check

It then uploads the zip.

**Releasing:**

1. Bump `version` / `versionCode` in `module.prop` and `update.json`.
2. Add a `CHANGELOG.md` entry.
3. Commit and tag `vX.Y.Z`.
4. Attach the built zip to the GitHub Release.

## Credits and license

* **LeanxModulostk** and **yexCm**: the original [DisplayOverclocking](https://github.com/LeanxModulostk/DisplayOverclocking) module, its timing values and the idea this fork builds on.
* **topjohnwu**: Magisk and the module installer template.
* **The KernelSU team**: the WebUI API.

Released under the [GNU GPL v3.0](LICENSE). The upstream project was published without a license; its attribution is kept in [NOTICE](NOTICE) and in this repository's history.
