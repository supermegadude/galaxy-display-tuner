# Changelog

## v7.4.0

**Touch response**
* **Touch boost (Fast, Ultra):** SurfaceFlinger's `TouchTimer` ranks the panel's top rate first for a while after each touch, so a scroll that starts on a still screen doesn't ramp up from a low rate.
  * AOSP already runs it at 200 ms unless the firmware sets `ro.surface_flinger.set_touch_timer_ms` lower, or turns off `enable_frame_rate_override`.
  * Fast and Ultra make sure it runs for at least 200 ms. A shorter firmware value, including `0`, is raised with `resetprop` before SurfaceFlinger starts. A value already that long is left alone.
  * Same guards as the wake boost: without `resetprop` the boost is skipped with an audit warning, and switching away restores the firmware value (SurfaceFlinger picks it up at the next reboot).
  * A v7.3.0 firmware snapshot is upgraded in place, so a live switch right after updating still restores the right value.
* **Audit:** new group "Touch response":
  * the touch boost prop
  * the `touchTimer` SurfaceFlinger actually runs
  * the frame-rate override flag that sets the AOSP default
  * the touch-controller scan rate, read only
* **WebUI:**
  * new **Touch → top rate** test: wait 1.5 s with your fingers off the screen, then tap. It reports the median time to the panel's top rate, the rate of the first frames, and runs reached. Taps that come too soon are refused.
  * new "Touch→top Hz ms" column in Before / after
  * each profile card shows its touch boost

**Power Saving Mode**
* Android 17 caps rendering at 60 Hz while Power Saving Mode is on (`DisplayModeDirector`, `PRIORITY_LOW_POWER_MODE_RENDER_RATE`). That vote outranks the refresh floor and peak-rate settings, and no setting lifts it. The module now detects it and does not override it:
  * a WebUI banner
  * audit rows in a new "Power Saving Mode" group; Ultra's floor gets a warning while the cap holds
  * notes in the frame, wake and touch tests
  * a line from the Action button and in the log
* Test results taken in Power Saving Mode get their own row in Before / after.

**Research**
* New README section, "Community tweaks: what was evaluated". It covers Galaxy Max Hz-style Power Saving Mode and AOD overrides, Samsung touch-controller game mode, GPU minimum clocks, VSYNC phase offsets, input booster nodes and the SurfaceFlinger idle timer, with sources and the reason each was kept or left out.
* No new sysfs writes. VSYNC phase offsets stay excluded, because they make SurfaceFlinger abort in the work-duration mode this module uses.

**Verification:** tested in the device simulator, including the S23 Ultra configuration:
* touch timer unset, 0, 500 ms, and frame-rate override off
* 60, 90 and 120 Hz panels
* Power Saving Mode on and off
* an upgrade from a v7.3.0 snapshot with a live switch

The WebUI was checked in a browser with a stubbed root bridge. Not yet run on physical hardware.

## v7.3.0

**Screen wake and lock screen**
* **Wake boost (Fast, Ultra):**
  * `ro.surface_flinger.set_display_power_timer_ms` is set to 1000 with `resetprop` before SurfaceFlinger starts.
  * SurfaceFlinger then holds the panel's top refresh rate while the display powers on and for 1 s after (`powerOnImminent`, AOSP `android-17.0.0_r2`), so the wake animation, lock screen and unlock open at full speed.
  * Guards:
    * a non-zero firmware value is left as is
    * without `resetprop` the boost is skipped with an audit warning, and the rest of the profile still applies
    * switching away restores the firmware value at once; SurfaceFlinger picks it up at the next reboot
* **AOD trade-off:** the same signal covers Always On Display, so Fast and Ultra may use a little more AOD power. Efficiency and Balanced keep the firmware's wake behaviour and AOD power.
* **SystemUI (Balanced, Fast, Ultra):** if the firmware has put SystemUI in a throttled app-standby bucket (frequent, rare or restricted), it is set back to active at boot and on every profile switch. No Doze allowlisting, because Doze ends when the screen turns on. No CPU, GPU or sysfs writes.
* **Audit:** new group "Screen wake & lock screen":
  * the wake boost prop, and the display power timer SurfaceFlinger is running
  * the touch boost timer
  * SystemUI process priority, app-standby bucket and Doze exemption
  * the Always On Display setting
* **WebUI:**
  * new **Wake** test: arm it, lock for 5 s or more, then wake and unlock. It reports time to first frame and to the top rate, early and settled frame rate, dropped frames, and screen-off time.
  * the before/after table has a "Wake→top Hz ms" column
  * each profile card says how it handles wake and AOD
* **Verification:** tested in the device simulator, including the S23 Ultra configuration, and in the WebUI. Not yet run on physical hardware.

## v7.2.1

* The installer now shows a use-at-your-own-risk disclaimer. The same disclaimer is at the top of the README and the release notes.
* No changes to profiles, detection or safety logic.

## v7.2.0

**Fork lineage**
* This repository is now a GitHub fork of [LeanxModulostk/DisplayOverclocking](https://github.com/LeanxModulostk/DisplayOverclocking), with the upstream history kept as an ancestor of `main`.
* Attribution is in a new `NOTICE` file (also shipped in the zip), at the top of the README, and in `module.prop`.

**All Samsung One UI 9 devices**
* **Panel detection:** the panel's refresh rates are read from `dumpsys display` at install and after every boot. They are cached for `post-fs-data`.
* **Panel-aware profiles:**
  * each profile has a minimum panel speed (Balanced ≥ 60 Hz, Fast ≥ 80 Hz, Ultra ≥ 120 Hz), so apps always get at least one full frame
  * the WebUI greys out profiles that don't fit, `apply_profile.sh` refuses them, and the Action button skips them
  * a profile set by hand that doesn't fit leaves SurfaceFlinger stock
  * an update switches a saved profile that no longer fits to Balanced
* **Panel-derived values:**
  * the Ultra floor follows the panel's top rate instead of a fixed 120 Hz
  * the Efficiency `frame_rate_multiple_threshold` follows the panel's top rate (max 120); it has no effect on 60 Hz-only panels
* **SoC detection:** Snapdragon, Exynos and MediaTek names come from `ro.soc.model`. They are shown in the installer, the WebUI and the audit. No chip-specific code paths.
* **Installer:** the S23 Ultra / kalama checks are replaced with a detected device, SoC and panel report and per-profile availability.
* **WebUI:**
  * device line with SoC and panel range
  * frame budgets in frames at the device's own top rate
  * graph reference lines at the panel's top rate
  * the frame test reports the share of the panel's top rate achieved
  * new audit group "Device & panel": SoC, refresh rates, profile fit, Samsung Motion smoothness (read only)
* **Verified hardware:** the maintainer ran v7.1.0 on a Galaxy S23 Ultra on One UI 9. This release's detection code was tested in a device simulator on the S23 Ultra configuration and on:
  * Exynos 2400 LTPO 20–120 Hz
  * Exynos 1380 60/120 Hz
  * Helio G99 60/90 Hz
  * 60 Hz-only MediaTek
  * display modes unreadable

## v7.1.0

First release of the One UI 9 rewrite, published as Galaxy Display Tuner (module id `galaxy_display_tuner`). It replaces the 2023 `adrenodisplay` module (v6.99.1).

**New**
* **Profiles:** Efficiency, Balanced (default), Fast, Ultra (experimental, 120 Hz floor) and Stock. All six SurfaceFlinger work durations are set per profile.
* **WebUI** (KernelSU, KernelSU-Next, APatch, MMRL / WebUI X):
  * profile switcher with a reboot banner when SurfaceFlinger timing still needs one
  * Status & fix audit of live props, the durations SurfaceFlinger is really running, refresh settings and safety conditions
  * frame-pacing, touch-latency and scroll-smoothness tests, with a before/after table
  * fully offline: no network requests
* **Action button** cycles profiles (Magisk 28+, KernelSU, APatch).
* **Safety:**
  * checks SurfaceFlinger's abort conditions before every apply
  * neutralises firmware `debug.sf.*phase_offset_ns` with read-back checks
  * crash-loop self-heal and bootloop guard
* **Updates and installer:**
  * in-place updates through `updateJson`; your profile and config are kept across updates
  * installer checks: root-manager install, arm64, API 34+, Samsung; device and conflict report

**Removed from the legacy module**
* `/vendor/build.prop` copy-and-overlay, including deleting `keystore` lines
* `debug.sf.treat_170m_as_sRGB`
* the always-on `frame_rate_multiple_threshold` (now Efficiency only)
* 0777 permissions
* the Telegram link opened on install
* the no-op `service.sh`

**Known limits**
* At release time it had been checked against AOSP `android-17.0.0_r2` and a simulated SM-S918U1. The maintainer has since run v7.1.0 on a physical S23 Ultra.
* SurfaceFlinger timing changes need a reboot. Android 17 has no durable runtime path.
