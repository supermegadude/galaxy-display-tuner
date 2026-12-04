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

A root module that tunes SurfaceFlinger frame pacing and touch-to-display latency on **Samsung Galaxy phones and tablets running One UI 9 (Android 17)**. It reads each device's refresh rates and SoC at install and boot, and offers only the profiles that suit that panel. The latency profiles also make the screen wake and lock screen run at the panel's top refresh rate from the first frame ([details](#screen-wake--lock-screen)), and make sure SurfaceFlinger's touch boost is running so a scroll starts at the top rate ([details](#touch-response--power-saving-mode)). Power Saving Mode's 60 Hz cap is detected and reported, not overridden. v7.4.0 also checked the popular community tweaks against Android 17 source; [here is what was kept and what was left out, and why](#community-tweaks-what-was-evaluated).

> [!WARNING]
> **Disclaimer: use at your own risk.** Rooting your phone and flashing modules already carry risk. I am not responsible for any harm to your device: bricks, boot loops, data loss, a tripped Knox flag, a voided warranty, or anything else that happens from using this module. The safety checks reduce the risk but can't remove it. Back up your data and know how to boot into safe mode (hold Volume Down during boot) before you install. This software comes with no warranty, as stated in sections 15–16 of the [GPL-3.0](LICENSE).

## Device support

| | |
|---|---|
| **Verified hardware** | **Galaxy S23 Ultra** (SM-S918U1 / SM-S918B, Snapdragon 8 Gen 2), One UI 9 / Android 17. The maintainer flashed and ran v7.1.0 on a physical device. The v7.2.0 device-detection changes, the v7.3.0 wake changes and the v7.4.0 touch-boost and Power Saving Mode changes were tested in the simulator, including on the S23 Ultra configuration. |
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

The module writes **no sysfs, touch-controller or vendor nodes** on any device. Everything it changes is one of these:

* a `debug.sf.*` runtime property
* `Settings.System.min_refresh_rate`
* on Fast and Ultra, the runtime values of `ro.surface_flinger.set_display_power_timer_ms` and, only if the firmware's touch timer is shorter than 200 ms, `ro.surface_flinger.set_touch_timer_ms`, set with the root manager's `resetprop`
* SystemUI's app-standby bucket, only when it is found throttled

So there are no hardware-specific writes to guard or skip. Every write is checked first against what the device reports.

## Profiles

| Profile | SurfaceFlinger timing (app + SF) | Needs a panel of | Refresh floor | Screen wake | Touch boost | Notes |
|---|---|---|---|---|---|---|
| Efficiency | firmware | any | adaptive | firmware (AOD power unchanged) | firmware | `frame_rate_multiple_threshold` = panel top rate (max 120). Low-fps video and games stop holding the top rate. No effect on 60 Hz-only panels. |
| Balanced (default) | 16.6 + 10.5 = 27.1 ms | ≥ 60 Hz | adaptive | firmware (AOD power unchanged) | firmware | Upstream / AOSP-Pixel reference values |
| Fast | 12.5 + 8.3 = 20.8 ms | ≥ 80 Hz | adaptive | top rate during screen-on + 1 s | ≥ 200 ms | lower touch-to-display latency; may use a little more AOD power |
| Ultra (experimental) | 8.3 + 6.8 = 15.1 ms | ≥ 120 Hz | panel top rate | top rate during screen-on + 1 s | ≥ 200 ms | more dropped frames in heavy apps, more battery |
| Stock | untouched | any | untouched | untouched | untouched | module off |

In Power Saving Mode, Android caps rendering at 60 Hz on every profile, Ultra's floor included. See [Touch response & Power Saving Mode](#touch-response--power-saving-mode).

Balanced, Fast and Ultra also repair SystemUI's app-standby bucket if the firmware has throttled it. See [Screen wake & lock screen](#screen-wake--lock-screen).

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

* **The refresh floor** (Ultra only) and the **SystemUI bucket repair** apply **immediately**.
* **SurfaceFlinger timing and the wake and touch boosts** apply **after a reboot.** SurfaceFlinger reads its timing props and its display power and touch timers only when it starts. The WebUI shows a reboot banner, and the audit marks those rows *pending*. Android 17 has no durable way to change them at runtime.

Your choice is saved in `/data/adb/galaxy_display_tuner/config.conf` and kept across reboots and module updates.

## Screen wake & lock screen

Lag right after pressing the power button usually comes from the first frames of the wake animation and lock screen. They can render at a low refresh rate, or behind a SystemUI that the system has throttled. v7.3.0 addresses both, using only mechanisms that exist in AOSP `android-17.0.0_r2` and are read back on the device.

**What happens on wake (Android 17).** PowerManager turns the display from OFF or DOZE (Always On Display) to ON. SystemUI draws the keyguard. SurfaceFlinger's `RefreshRateSelector` chooses the refresh rate for those frames from the layers' votes and its idle and touch timers. On a variable-rate panel coming out of AOD, the first frames can run below the top rate until those signals ramp it up.

**The wake boost (Fast and Ultra).**

* **The mechanism:** `ro.surface_flinger.set_display_power_timer_ms`.
  * When the value is above 0, `Scheduler::startPowerTimer` creates a one-shot timer.
  * `Scheduler::makeGlobalSignals` raises `powerOnImminent` while the display is not fully on, and until the timer expires after it turns on.
  * With that signal raised, `RefreshRateSelector` ranks the panel's top rate first. The source comment says: "Keep the display at max frame rate for the duration of powering on the display".
* **What the module sets:**
  * Fast and Ultra set it to **1000 ms**, in `post-fs-data` before SurfaceFlinger starts, so the wake animation, lock screen and unlock open at the top rate.
  * The prop is read-only (`SurfaceFlingerProperties.sysprop`, no `debug.sf` override), so it is set with the root manager's `resetprop`. That covers Magisk, KernelSU and APatch, at each one's known path.
* **Guards:**
  * If the firmware already sets a non-zero value, it is left as is.
  * Without `resetprop`, the boost is skipped and the audit warns. The rest of the profile still applies.
  * Switching to another profile restores the firmware value at once. SurfaceFlinger keeps the old timer until the next reboot, and the audit shows that row as *pending*.

**The AOD trade-off.** `powerOnImminent` is raised whenever the display is not fully on, which includes DOZE. Whether that raises Always On Display power depends on the panel and on how Samsung's display HAL drives AOD. Many panels run AOD in a fixed low-power mode the selector doesn't control, but this hasn't been measured on hardware. For that reason Efficiency and Balanced keep the firmware's wake behaviour and AOD power. If you use AOD on Fast or Ultra, watch its battery use.

**SystemUI throttling (Balanced, Fast and Ultra).**

* **Process priority:** SystemUI is a persistent process (`oom_score_adj` around −800), so it is never killed or frozen in the background. The audit checks this and changes nothing.
* **App-standby bucket:** SystemUI's uid is not exempt from app-standby buckets by default (`AppStandbyController`).
  * If the firmware has put it in *frequent*, *rare* or *restricted*, the module sets it back to *active* at boot and on every profile switch, and logs it.
  * Normally SystemUI is already *active* or *exempted*, so this is a repair, not a boost, and it isn't undone.
  * Efficiency and Stock leave the bucket alone.

**What it deliberately doesn't do:**

* **No Doze allowlisting.** Doze ends as soon as the screen turns on, before the lock screen draws, so an allowlist entry would not speed up wake.
* **No CPU, GPU or sysfs boosts.** Those nodes differ per SoC and kernel and can't be checked safely across every One UI 9 device.
* **Touch:** since v7.4.0, Fast and Ultra make sure the touch timer runs. See the next section.

## Touch response & Power Saving Mode

**The touch boost (Fast and Ultra).**

* **The mechanism:** `ro.surface_flinger.set_touch_timer_ms`.
  * Each touch resets SurfaceFlinger's `TouchTimer`.
  * While the timer runs, `RefreshRateSelector` ranks the panel's top rate first, and layer history is cleared for a fresh frame-rate guess (`Scheduler::startTimers`, `touchTimerCallback`, AOSP `android-17.0.0_r2`).
  * The panel has often dropped to a low rate on a still screen. With the boost, the first frames of a scroll or fling already run at the top rate, with no ramp-up stutter.
* **The AOSP default:**
  * When the firmware sets no value, SurfaceFlinger uses **200 ms**, but only if `ro.surface_flinger.enable_frame_rate_override` is not `false`. Otherwise the default is **0**, which means no touch boost at all.
  * The source requires a value above 100 ms, because touch hints arrive about every 100 ms.
* **What the module does:**
  * Fast and Ultra compute what SurfaceFlinger would run from the firmware alone.
  * If that is at least 200 ms, which is the usual case, they leave it alone and the audit says so.
  * If it is shorter, for example a firmware value of `0`, they set it to 200 ms with `resetprop` before SurfaceFlinger starts. This follows the same guards as the wake boost: without `resetprop` it is skipped with a warning, and switching away restores the firmware value.
* **How to check it:**
  * The audit compares the prop with the `touchTimer` SurfaceFlinger actually runs (`dumpsys SurfaceFlinger --scheduler`).
  * The WebUI's **Touch → top rate** test measures the result on screen.
* **Cost:** the top rate for 200 ms after each touch. Animations that follow a touch usually ask for the top rate anyway, so the extra power is small.

**Power Saving Mode.**

* **What Android does:** while `Settings.Global.LOW_POWER_MODE` is on, `DisplayModeDirector` votes the render rate down to 0–60 Hz.
  * The vote's priority is `PRIORITY_LOW_POWER_MODE_RENDER_RATE` (20 of 24 in `Vote.java`, `android-17.0.0_r2`).
  * That outranks the user's `min_refresh_rate` (3) and `peak_refresh_rate` (10, 11) votes.
  * Nothing in that code path reads a setting or flag that would lift the cap. The only bypass is a test-only hook.
* **What the module does:**
  * It reads Power Saving Mode and shows it in the audit, the WebUI (a banner), the Action button and the log.
  * Ultra's floor is still written, but Power Saving Mode wins until it is turned off.
  * Test results taken in Power Saving Mode are tagged and kept apart in Before / after, so a 60 Hz run is not compared with a 120 Hz one.
* **What it does not do:** override the cap. Keeping 120 Hz in Power Saving Mode needs code inside `system_server`. Galaxy Max Hz says its rooted path for this uses an Xposed / LSPosed module. A shell module has no supported way to do it. See [Community tweaks: what was evaluated](#community-tweaks-what-was-evaluated).

## Community tweaks: what was evaluated

v7.4.0 reviewed the techniques common in Samsung refresh-rate apps and "performance" modules against the Android 17 source (`android-17.0.0_r2`) and the public Samsung kernel source. A technique was kept only if its effect could be read back on the device and it could not break boot.

| Technique | Seen in | Verdict | Why |
|---|---|---|---|
| Touch boost timer (`set_touch_timer_ms`) | AOSP device configs (200 ms) | **Kept** (Fast, Ultra) | AOSP mechanism, read once at start, visible as `touchTimer` in `dumpsys`. Only raised when the firmware runs less than 200 ms. |
| 120 Hz in Power Saving Mode | Galaxy Max Hz | **Detected and reported, not overridden** | The 60 Hz cap is a `system_server` vote that outranks every user setting, and nothing in that code path lifts it. GMH's own README says its rooted path uses an Xposed / LSPosed module, and its app is closed source. |
| Lower refresh rate for screen-off / AOD | Galaxy Max Hz | **Left out** | AOD refresh is driven by Samsung's display HAL in low-power mode. There is no public setting to verify, and GMH doesn't document how it does it. The wake boost's AOD trade-off is documented above. |
| Touch-controller "game mode" / higher scan rate (`/sys/class/sec/tsp/cmd`) | generic "touch improvement" modules | **Left out** | Public Samsung `sec_ts` driver sources have no game-mode or scan-rate command. The commands they do have are not restored when the touch IC is reset, and failing writes can trigger an IC reset. The Touch test's drag measures the scan rate instead. |
| GPU minimum clock retention (`kgsl` `min_pwrlevel`, Mali `gpu_min_clock`) | "performance" modules | **Left out** | Different nodes on every SoC. Holding clocks up costs battery and heat all the time and does nothing for frame pacing, which SurfaceFlinger timing controls. |
| SurfaceFlinger VSYNC phase offsets (`*_phase_offset_ns`) | older performance modules | **Left out (unsafe)** | In the work-duration mode this module uses, SurfaceFlinger aborts at start if phase offsets are set (`validateSysprops()`). That is a boot loop. The durations *are* the phase alignment; the module clears firmware offsets instead. |
| Input booster CPU/bus nodes (`/sys/class/input_booster`) | performance modules | **Left out** | Samsung-kernel and SoC specific, with no public spec for safe values, and it adds CPU power on every touch. |
| SurfaceFlinger idle timer (`set_idle_timer_ms`) | AOSP device configs | **Left out** | On Samsung panels, idle refresh is handled with the display HAL. Galaxy Max Hz notes flicker when rates switch at low brightness, and this can't be checked without hardware. |

Sources read: [Galaxy Max Hz README and releases](https://github.com/tribalfs/GalaxyMaxHzPub), AOSP [`Scheduler.cpp`](https://android.googlesource.com/platform/frameworks/native/+/refs/tags/android-17.0.0_r2/services/surfaceflinger/Scheduler/Scheduler.cpp), [`DisplayModeDirector.java`](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-17.0.0_r2/services/core/java/com/android/server/display/mode/DisplayModeDirector.java) and [`Vote.java`](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-17.0.0_r2/services/core/java/com/android/server/display/mode/Vote.java), the AOSP [multiple refresh rate guide](https://source.android.com/docs/core/graphics/multiple-refresh-rate), and Samsung `sec_ts` / `sec_cmd` kernel sources ([`sec_ts_fn.c`](https://github.com/ianmacd/winnerx/blob/master/drivers/input/touchscreen/sec_ts/y771_d/sec_ts_fn.c), [`sec_ts.c`](https://github.com/ianmacd/d2s/blob/master/drivers/input/touchscreen/sec_ts/y771/sec_ts.c), [`sec_cmd.h`](https://github.com/ianmacd/gts6lwifi/blob/master/include/linux/input/sec_cmd.h)). The XDA threads for Galaxy Max Hz could not be read.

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

**Header.** Model (marked *verified hardware* on the S23 Ultra), SoC, the panel's refresh range, Android and One UI version. A banner shows when Power Saving Mode is on.

**Profile switcher.** Budgets are shown in frames at **your** panel's top rate. Profiles the panel is too slow for are greyed out with the panel speed they need. Ultra asks for confirmation.

**Status & fix audit** (`status.sh`). Reads live state and compares it with what the selected profile should produce:

| Group | Checks |
|---|---|
| Device & panel | SoC, detected refresh rates (fixed / adaptive / variable), whether the profile fits the panel, Samsung Motion smoothness setting |
| Power Saving Mode | whether it is on (and so capping rendering at 60 Hz), and that the module does not override it |
| Safety | SurfaceFlinger abort conditions, safety standby, bootloop guard, legacy module, conflicting modules |
| Props | durations-mode flag, all six durations, frame-rate threshold |
| Running | the durations SurfaceFlinger is actually using (`dumpsys SurfaceFlinger --scheduler`) |
| Refresh | `min_refresh_rate`, `peak_refresh_rate` |
| Screen wake & lock screen | wake boost prop and the display power timer SurfaceFlinger runs (`displayPowerTimer` in `dumpsys SurfaceFlinger --scheduler`), SystemUI process priority, SystemUI app-standby bucket, SystemUI Doze exemption, Always On Display setting |
| Touch response | touch boost prop and the `touchTimer` SurfaceFlinger runs, the frame-rate override flag that sets its AOSP default, and the touch-controller scan rate (left to firmware) |

Each row is *pass*, *fail*, *pending* (set; reboot needed), *warn* or *info*.

**Speed tests**, measured in the WebView:

* **Frame pacing:** 5 s of `requestAnimationFrame`. Reports:
  * refresh rate, average fps, jitter (σ), p99, worst frame, dropped frames, smoothness
  * the share of the panel's top rate the WebView actually got
  * a graph with reference lines at your panel's top rate and at 60 Hz
* **Touch latency:** 15 taps, from the kernel touch timestamp (`event.timeStamp`) to the handler and the next two frames. Dragging measures the touch report rate.
* **Touch → top rate:** checks the touch boost. Keep your fingers off the screen for 1.5 s so the panel can drop to a lower rate, then tap once. Do this 5 times. It records 0.5 s of frames from the touch and reports:
  * the median time to the panel's top rate (three frames in a row within 20 % of a top-rate frame)
  * the rate of the first frames after the touch
  * how many runs reached the top rate
  * Taps that come too soon are refused, because any touch or scroll restarts the timer.
* **Scroll smoothness:** auto-scroll or your own fling.
* **Wake:** arm the test, lock the phone for at least 5 s, then wake and unlock. It measures from the moment the WebUI is visible again and reports:
  * time to the first frame
  * time to reach the panel's top rate (six frames in a row within 20 % of a top-rate frame)
  * the frame rate in the first 250 ms and from 0.5 to 1.5 s
  * dropped frames, and how long the screen was off
  * a note if the page was hidden for under 2 s, which suggests an app switch rather than a screen-off
* **Before / after:** the latest result of each test, grouped by the timing SurfaceFlinger was running. Results taken in Power Saving Mode get their own row.

**Limits:** a web page can't see touch-controller time before the kernel event, or panel scan-out after composition. Full touch-to-photon latency needs a high-speed camera. A web page also can't draw on the lock screen, so the Wake test measures how the WebUI resumes after unlock, not the keyguard animation itself. Compare runs on one profile after a reboot with runs on another.

## Architecture

```
install ─► customize.sh ──► checks, detect_panel → panel.conf, profile fit report, config migration
boot ────► post-fs-data.sh ► bootloop guard, firmware snapshot,
                             apply_sf_props(profile) + apply_wake + apply_touch   (cached panel.conf; before SurfaceFlinger starts)
           service.sh ─────► crash-loop watcher, detect_panel (refresh cache),
                             apply_refresh(profile), sysui_guard(profile), log live durations and timers, module-list status
WebUI / Action ► apply_profile.sh <profile>   detect_panel → fit check → save → restore firmware → apply
                                              (SF props + wake and touch timers; refresh floor + SystemUI bucket if booted)
WebUI audit ───► status.sh                    read-only report (meta|prof|check|log lines)
```

| File | Role |
|---|---|
| [`common.sh`](common.sh) | profile table, panel/SoC detection, fit rule, prop keys, wake and touch timer helpers, Power Saving Mode check, SystemUI helpers, safe apply/restore |
| [`customize.sh`](customize.sh) | installer checks, device report, legacy cleanup, conflict scan, config migration |
| [`post-fs-data.sh`](post-fs-data.sh) | bootloop guard, firmware snapshot, applies SF props before SurfaceFlinger starts |
| [`service.sh`](service.sh) | crash-loop watcher, panel re-detection, refresh floor, SystemUI bucket repair, live SF timing log |
| [`apply_profile.sh`](apply_profile.sh) | profile switch (WebUI, Action button, shell) |
| [`status.sh`](status.sh) | read-only live audit |
| [`action.sh`](action.sh) | Action button |
| [`uninstall.sh`](uninstall.sh) | restores `min_refresh_rate`, removes state |
| [`webroot/`](webroot) | WebUI |
| [`NOTICE`](NOTICE) | upstream attribution |
| [`build.sh`](build.sh), [`update.json`](update.json), [`.github/`](.github) | build, update feed, CI (not shipped) |

## Safety

* **No partition overlays and no sysfs writes.** Changes are limited to runtime props (including the two `ro.*` SurfaceFlinger timers, wake and touch, set in memory by `resetprop`), one settings value, and the repair of SystemUI's standby bucket. Everything is gone after removal and a reboot, except the bucket, which Android manages itself.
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
* **The display power timer is read-only.** `ro.surface_flinger.set_display_power_timer_ms` has no `debug.sf` override, and SurfaceFlinger reads it once at start. It is dumped as `displayPowerTimer` under `dumpsys SurfaceFlinger --scheduler`, which is how the audit confirms what is running.
* **The touch timer defaults to 200 ms.** `Scheduler::startTimers` uses `set_touch_timer_ms(enable_frame_rate_override ? 200 : 0)`, so most firmware already runs a touch boost without setting the prop. It is dumped as `touchTimer`.
* **Power Saving Mode caps rendering at 60 Hz** with a `DisplayModeDirector` vote (`PRIORITY_LOW_POWER_MODE_RENDER_RATE`) that outranks every user refresh setting.
* **SystemUI is not on the power-save allowlist** in AOSP `platform.xml`, and its uid is not exempt from app-standby buckets by default. Being persistent keeps it alive, but not out of a bucket.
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
