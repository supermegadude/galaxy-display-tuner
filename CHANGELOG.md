# Changelog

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
* Not yet tested on a physical Galaxy S23 Ultra. It was verified against AOSP `android-17.0.0_r2` and a simulated SM-S918U1.
* SurfaceFlinger timing changes need a reboot. Android 17 has no durable runtime path.
