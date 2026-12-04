# shellcheck shell=sh
# shellcheck disable=SC2034  # constants are consumed by the scripts that source this file
# Galaxy Display Tuner: shared constants, profile table and helpers.
# Sourced by customize.sh, post-fs-data.sh, service.sh, apply_profile.sh,
# status.sh and action.sh. POSIX only: runs under busybox ash and toybox mksh.

MODULE_ID=galaxy_display_tuner
STATE_DIR=/data/adb/galaxy_display_tuner      # survives module updates
CONFIG="$STATE_DIR/config.conf"
LOG="$STATE_DIR/tuner.log"
STOCK="$STATE_DIR/stock.props"                # firmware values, snapshotted every boot
BOOTCOUNT="$STATE_DIR/bootcount"              # bootloop guard counter
APPLIED="$STATE_DIR/applied"                  # profile whose props are set right now
BOOT_PROFILE="$STATE_DIR/boot_profile"        # profile SurfaceFlinger started with this boot
SKIP_REASON="$STATE_DIR/skip_reason"          # why SF timing was left stock (safety)
REFRESH_ORIG="$STATE_DIR/min_refresh_rate.orig"
PANEL="$STATE_DIR/panel.conf"                 # detected display modes (see detect_panel)
WAKE_NOTE="$STATE_DIR/wake_note"              # why the wake boost was not applied this boot
TOUCH_NOTE="$STATE_DIR/touch_note"            # why the touch boost timer was left at firmware
PROC=/proc
SYSUI=com.android.systemui

LEGACY_ID=adrenodisplay                        # the 2023 DisplayOverclocking module

BASE_DESC="SurfaceFlinger frame-pacing and touch-latency tuning for Samsung Galaxy phones on One UI 9 (Android 17). Adapts to each panel's refresh rates. Verified on Galaxy S23 Ultra. Fork of DisplayOverclocking by LeanxModulostk."

# ---------------------------------------------------------------------------
# Profiles. This table is the single source of truth: the WebUI reads it
# through status.sh, so numbers shown in the UI always match what is applied.
# ---------------------------------------------------------------------------
PROFILES="efficiency balanced fast ultra stock"
DEFAULT_PROFILE=balanced

# Work durations in ns, in DURATION_KEYS order:
#   late SF, late app, early SF, early app, early-GPU SF, early-GPU app.
# The app wakes (app + SF) before vsync, so late app + SF is the steady-state
# input-sample-to-present budget. One frame at 120 Hz is 8.33 ms.
# Profiles without durations keep the firmware's SurfaceFlinger timing.
# Durations are absolute, so a profile only fits panels fast enough for it:
# see profile_required_hz.
profile_durations() {
  case "$1" in
    balanced) echo "10500000 16600000 13500000 16600000 13500000 16600000" ;; # 27.1 ms, ~3.3 frames
    fast)     echo "8300000 12500000 10500000 12500000 10500000 12500000" ;;  # 20.8 ms, 2.5 frames
    ultra)    echo "6800000 8300000 8300000 10500000 8300000 10500000" ;;    # 15.1 ms, ~1.8 frames
    *) return 1 ;;
  esac
}

# Refresh-rate floor via Settings.System.min_refresh_rate (live, no reboot).
# Ultra holds the panel at its top detected rate. Empty = One UI adaptive
# refresh stays in control.
profile_min_hz() {
  case "$1" in
    ultra) panel_peak ;;
  esac
}

# debug.sf.frame_rate_multiple_threshold T: fixed-rate content below T/2 fps
# is scored separately for modes at or above T Hz, so video and 30 fps games
# stop holding the panel at its top rate (RefreshRateSelector.cpp,
# android-17.0.0_r2). Read at SurfaceFlinger start. T follows the panel:
# its top rate, capped at 120. A panel with no mode above 60 Hz has nothing
# to save, so the profile leaves the key alone there.
profile_threshold() {
  case "$1" in
    efficiency)
      _pk=$(panel_peak)
      if [ -n "$_pk" ] && [ "$_pk" -gt 60 ]; then
        if [ "$_pk" -gt 120 ]; then echo 120; else echo "$_pk"; fi
      fi ;;
  esac
}

# Lowest panel refresh rate (Hz) a profile's durations are safe at: the app
# must get at least one full frame (late app >= 0.99 period) and app + SF at
# least 1.5 frames, both at the panel's top rate. Prints nothing for profiles
# that keep firmware timing. Integer maths in microseconds (mksh is 32-bit).
#   balanced -> 60   fast -> 80   ultra -> 120
profile_required_hz() {
  _d=$(profile_durations "$1") || return 0
  # shellcheck disable=SC2086  # split the duration list
  set -- $_d
  _app=$(($2 / 1000))
  _tot=$((($1 + $2) / 1000))
  _a=$(((990000 + _app - 1) / _app))
  _b=$(((1500000 + _tot - 1) / _tot))
  if [ "$_a" -ge "$_b" ]; then echo "$_a"; else echo "$_b"; fi
}

# True when the profile suits this panel. Unknown panel -> judged as 60 Hz,
# the most conservative case, until detection succeeds.
profile_fits() {
  _req=$(profile_required_hz "$1")
  [ -z "$_req" ] && return 0
  _pk=$(panel_peak)
  [ "${_pk:-60}" -ge "$_req" ]
}

# Wake boost: ro.surface_flinger.set_display_power_timer_ms (ms). While the
# display is not fully on (off, AOD/doze) and for this long after it turns on,
# SurfaceFlinger ranks the panel's top refresh rate first
# (Scheduler::makeGlobalSignals -> powerOnImminent, android-17.0.0_r2).
# So the wake animation, lock screen and unlock run at the top rate at once.
# Because it also covers AOD/doze, it may raise AOD power on some panels:
# only the latency profiles use it. Empty = firmware behaviour.
profile_wake_ms() {
  case "$1" in
    fast|ultra) echo 1000 ;;
  esac
}

# Touch boost: ro.surface_flinger.set_touch_timer_ms (ms). Each touch resets
# SurfaceFlinger's TouchTimer; while it runs, RefreshRateSelector ranks the
# top refresh rate first and layer history is cleared for a fresh frame-rate
# guess (Scheduler::startTimers / touchTimerCallback, android-17.0.0_r2). So
# the first frames of a scroll after the screen sat idle at a low rate already
# run at the top rate. AOSP defaults the timer to 200 ms when
# ro.surface_flinger.enable_frame_rate_override is not false, else to 0 (off).
# The latency profiles make sure it runs for at least this long; a firmware
# value that is already as long is left alone. Values must stay above 100 ms:
# touch hints reach SurfaceFlinger about every 100 ms.
profile_touch_ms() {
  case "$1" in
    fast|ultra) echo 200 ;;
  esac
}

# What SurfaceFlinger must restart to pick up. Equal signatures = no reboot needed.
sf_signature() {
  echo "$(profile_durations "$1")|$(profile_threshold "$1")|$(profile_wake_ms "$1")|$(profile_touch_ms "$1")"
}

valid_profile() {
  [ -n "$1" ] || return 1
  case " $PROFILES " in *" $1 "*) return 0 ;; esac
  return 1
}

# ---------------------------------------------------------------------------
# SurfaceFlinger property keys (verified on android-17.0.0_r2).
# ---------------------------------------------------------------------------
DURATIONS_FLAG=debug.sf.use_phase_offsets_as_durations   # selects WorkDuration mode
THRESHOLD_KEY=debug.sf.frame_rate_multiple_threshold
DURATION_KEYS="debug.sf.late.sf.duration debug.sf.late.app.duration debug.sf.early.sf.duration debug.sf.early.app.duration debug.sf.earlyGl.sf.duration debug.sf.earlyGl.app.duration"

# validateSysprops() in Scheduler/VsyncConfiguration.cpp calls LOG_ALWAYS_FATAL
# (SurfaceFlinger abort -> boot loop) if durations mode is on while any of these
# hold a value.
FATAL_RO_KEYS="ro.surface_flinger.vsync_event_phase_offset_ns ro.surface_flinger.vsync_sf_event_phase_offset_ns"
FATAL_DEBUG_KEYS="debug.sf.early_phase_offset_ns debug.sf.early_gl_phase_offset_ns debug.sf.early_app_phase_offset_ns debug.sf.early_gl_app_phase_offset_ns debug.sf.high_fps_late_app_phase_offset_ns debug.sf.high_fps_late_sf_phase_offset_ns debug.sf.high_fps_early_phase_offset_ns debug.sf.high_fps_early_gl_phase_offset_ns debug.sf.high_fps_early_app_phase_offset_ns debug.sf.high_fps_early_gl_app_phase_offset_ns"

MANAGED_KEYS="$DURATIONS_FLAG $THRESHOLD_KEY $DURATION_KEYS $FATAL_DEBUG_KEYS"

# Read-only SurfaceFlinger timers (SurfaceFlingerProperties.sysprop). Only
# resetprop can change ro.* props, and only before SurfaceFlinger starts.
WAKE_TIMER_KEY=ro.surface_flinger.set_display_power_timer_ms
TOUCH_TIMER_KEY=ro.surface_flinger.set_touch_timer_ms
FRAME_RATE_OVERRIDE_KEY=ro.surface_flinger.enable_frame_rate_override   # picks the touch timer default

SCRIPT_TAG=${SCRIPT_TAG:-module}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
log() {
  mkdir -p "$STATE_DIR"
  echo "$(date '+%Y-%m-%d %H:%M:%S') [$SCRIPT_TAG] $*" >> "$LOG"
}

rotate_log() {
  if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 65536 ]; then
    mv -f "$LOG" "$LOG.old"
  fi
}

# SurfaceFlinger's getProperty() treats an empty value or "-1" as unset.
# Anything else counts as set (atoi("abc") == 0 still trips the fatal check).
prop_is_set() {
  _v=$(getprop "$1")
  [ -n "$_v" ] && [ "$_v" != "-1" ]
}

# Value that means "unset" to SurfaceFlinger for a key we may have written.
# setprop cannot delete a property, so restores write this instead.
neutral_value() {
  case "$1" in
    "$DURATIONS_FLAG"|"$THRESHOLD_KEY") echo 0 ;;
    *) echo -1 ;;
  esac
}

# conf_get KEY DEFAULT: read KEY=value from the config without sourcing it.
conf_get() {
  _v=""
  if [ -f "$CONFIG" ]; then
    _v=$(sed -n "s/^[[:space:]]*$1[[:space:]]*=//p" "$CONFIG" | tail -n 1 |
      tr -d '\r"' | sed 's/[[:space:]]*#.*$//; s/^[[:space:]]*//; s/[[:space:]]*$//')
  fi
  if [ -n "$_v" ]; then echo "$_v"; else echo "$2"; fi
}

conf_set() {
  mkdir -p "$STATE_DIR"
  if grep -q "^[[:space:]]*$1[[:space:]]*=" "$CONFIG" 2>/dev/null; then
    sed -i "s|^[[:space:]]*$1[[:space:]]*=.*|$1=$2|" "$CONFIG"
  else
    echo "$1=$2" >> "$CONFIG"
  fi
}

current_profile() {
  _p=$(conf_get PROFILE "$DEFAULT_PROFILE")
  if valid_profile "$_p"; then echo "$_p"; else echo "$DEFAULT_PROFILE"; fi
}

boot_completed() {
  [ "$(getprop sys.boot_completed)" = 1 ]
}

# ---------------------------------------------------------------------------
# Device capabilities. Nothing here is model-specific: the module reads what
# the device reports and never writes sysfs or vendor nodes.
# (v7.4.0 research: touch-controller "game mode" commands, GPU clock floors
# and Power Saving Mode overrides were evaluated and left out. See README,
# "Community tweaks: what was evaluated".)
# ---------------------------------------------------------------------------

# "119.99999" -> 120, "26.666666" -> 27, "60.0" -> 60
hz_round() {
  _i=${1%%.*}
  _f=${1#"$_i"}
  _f=${_f#.}
  case "$_i" in ''|*[!0-9]*) return 1 ;; esac
  case "$_f" in [5-9]*) _i=$((_i + 1)) ;; esac
  echo "$_i"
}

# Read the display modes Android exposes (Display.Mode prints "fps=<peak>")
# and cache them in $PANEL. Needs system_server, so it runs at install and
# after boot; post-fs-data, which runs before the display stack, uses the
# cache. Returns 1 and keeps the old cache when nothing can be read.
detect_panel() {
  _rates=$(dumpsys display 2>/dev/null | grep -o 'fps=[0-9][0-9.]*' | sed 's/^fps=//' |
    while read -r _f; do
      _h=$(hz_round "$_f") || continue
      [ "$_h" -ge 1 ] && [ "$_h" -le 1000 ] && echo "$_h"
    done | sort -n -u | tr '\n' ' ')
  _rates=${_rates% }
  [ -n "$_rates" ] || return 1
  mkdir -p "$STATE_DIR"
  {
    echo "PEAK_HZ=${_rates##* }"
    echo "MIN_HZ=${_rates%% *}"
    echo "RATES=$_rates"
  } > "$PANEL.tmp" && mv -f "$PANEL.tmp" "$PANEL"
}

panel_get() {
  sed -n "s/^$1=//p" "$PANEL" 2>/dev/null | head -n 1
}

# Top refresh rate in Hz, or nothing when it has never been detected.
panel_peak() {
  _pv=$(panel_get PEAK_HZ)
  case "$_pv" in ''|*[!0-9]*) return 0 ;; esac
  echo "$_pv"
}

# "this panel tops out at 90 Hz", or why that is not known.
panel_desc() {
  _pd=$(panel_peak)
  if [ -n "$_pd" ]; then
    echo "this panel tops out at $_pd Hz"
  else
    echo "this panel's refresh rates are not detected yet, so it is judged as 60 Hz"
  fi
}

# resetprop ships with every supported root manager, at different paths.
resetprop_bin() {
  if command -v resetprop >/dev/null 2>&1; then command -v resetprop; return 0; fi
  for _r in /data/adb/ksu/bin/resetprop /data/adb/ap/bin/resetprop /data/adb/magisk/resetprop; do
    [ -x "$_r" ] && { echo "$_r"; return 0; }
  done
  return 1
}

# SystemUI health, read only. Prints nothing when it cannot be read.
sysui_oom_adj() {
  _sp=$(pidof "$SYSUI" 2>/dev/null)
  _sp=${_sp%% *}
  [ -n "$_sp" ] && [ -r "$PROC/$_sp/oom_score_adj" ] && cat "$PROC/$_sp/oom_score_adj"
}

# App standby bucket as a number (5 exempted, 10 active, 20 working set,
# 30 frequent, 40 rare, 45 restricted).
sysui_bucket() {
  _sb=$(am get-standby-bucket "$SYSUI" 2>/dev/null | tr -d '\r' | tail -n 1)
  case "$_sb" in
    *EXEMPTED*) echo 5 ;; *ACTIVE*) echo 10 ;; *WORKING_SET*) echo 20 ;;
    *FREQUENT*) echo 30 ;; *RARE*) echo 40 ;; *RESTRICTED*) echo 45 ;;
    *[!0-9]*|'') ;;
    *) echo "$_sb" ;;
  esac
}

# Latency profiles: if firmware has demoted SystemUI to a throttled standby
# bucket (frequent, rare, restricted), put it back to active. SystemUI is
# persistent and normally active or exempted, so this is a repair, not a
# boost, and it is not undone. Doze needs nothing: it ends when the screen
# turns on, before the lock screen draws.
sysui_guard() {
  case "$1" in balanced|fast|ultra) ;; *) return 0 ;; esac
  _b=$(sysui_bucket)
  [ -n "$_b" ] || return 0
  if [ "$_b" -ge 30 ]; then
    if am set-standby-bucket "$SYSUI" active >/dev/null 2>&1; then
      log "SystemUI standby bucket was $_b; set to active."
    else
      log "SystemUI standby bucket is $_b and could not be changed."
    fi
  fi
}

# Human-readable SoC name from the model number the device reports.
# Unknown models fall back to vendor family + raw model.
soc_label() {
  _sm=$(getprop ro.soc.model | tr '[:lower:]' '[:upper:]')
  _sv=$(getprop ro.soc.manufacturer | tr '[:upper:]' '[:lower:]')
  _sp=$(getprop ro.board.platform)
  case "$_sm" in
    SM8450) echo "Snapdragon 8 Gen 1"; return ;;
    SM8475) echo "Snapdragon 8+ Gen 1"; return ;;
    SM8550) echo "Snapdragon 8 Gen 2"; return ;;
    SM8650) echo "Snapdragon 8 Gen 3"; return ;;
    SM8750) echo "Snapdragon 8 Elite"; return ;;
    SM8850) echo "Snapdragon 8 Elite Gen 5"; return ;;
    SM7325) echo "Snapdragon 778G"; return ;;
    SM6375) echo "Snapdragon 695"; return ;;
    S5E9925) echo "Exynos 2200"; return ;;
    S5E9945) echo "Exynos 2400"; return ;;
    S5E9955) echo "Exynos 2500"; return ;;
    S5E8825) echo "Exynos 1280"; return ;;
    S5E8835) echo "Exynos 1380"; return ;;
    S5E8845) echo "Exynos 1480"; return ;;
    MT6789) echo "Helio G99"; return ;;
    MT6835) echo "Dimensity 6100+"; return ;;
  esac
  case "$_sv:$_sm:$_sp" in
    qti*|qualcomm*|*:SM*) _fam=Snapdragon ;;
    samsung*|slsi*|*:S5E*|*:s5e*) _fam=Exynos ;;
    mediatek*|mtk*|*:MT*|*:mt*) _fam=MediaTek ;;
    *) _fam="" ;;
  esac
  _raw=${_sm:-$_sp}
  echo "${_fam:+$_fam }${_raw:-unknown SoC}"
}

# ---------------------------------------------------------------------------
# Firmware snapshot and restore
# ---------------------------------------------------------------------------
snapshot_stock() {
  mkdir -p "$STATE_DIR"
  : > "$STOCK"
  for _k in $MANAGED_KEYS; do
    echo "$_k=$(getprop "$_k")" >> "$STOCK"
  done
  for _k in $DURATION_KEYS; do
    echo "$_k.experimental=$(getprop "$_k.experimental")" >> "$STOCK"
  done
  echo "$WAKE_TIMER_KEY=$(getprop "$WAKE_TIMER_KEY")" >> "$STOCK"
  echo "$TOUCH_TIMER_KEY=$(getprop "$TOUCH_TIMER_KEY")" >> "$STOCK"
}

stock_value() {
  sed -n "s/^$1=//p" "$STOCK" 2>/dev/null | head -n 1
}

# A snapshot taken by an older version lacks newer keys. Record the live value
# while it is still the firmware one (before this version has set anything).
stock_add_missing() {
  [ -f "$STOCK" ] || return 0
  for _k in "$@"; do
    grep -q "^$_k=" "$STOCK" || echo "$_k=$(getprop "$_k")" >> "$STOCK"
  done
}

# Firmware touch timer as SurfaceFlinger would run it: the firmware prop if
# set, otherwise the AOSP default (200 ms, or 0 when frame-rate override is
# off). android::base::ParseBool spellings.
touch_fw_ms() {
  if grep -q "^$TOUCH_TIMER_KEY=" "$STOCK" 2>/dev/null; then
    _t=$(stock_value "$TOUCH_TIMER_KEY")
  else
    _t=$(getprop "$TOUCH_TIMER_KEY")   # older snapshot: nothing has set it yet
  fi
  case "$_t" in
    ''|*[!0-9]*) ;;
    *) echo "$_t"; return 0 ;;
  esac
  case "$(getprop "$FRAME_RATE_OVERRIDE_KEY")" in
    0|n|no|off|false) echo 0 ;;
    *) echo 200 ;;
  esac
}

# Power Saving Mode (Settings.Global.LOW_POWER_MODE). While it is on,
# DisplayModeDirector votes the render rate down to [0, 60] Hz at
# PRIORITY_LOW_POWER_MODE_RENDER_RATE, which outranks min_refresh_rate and
# peak_refresh_rate (Vote.java, android-17.0.0_r2). Nothing outside
# system_server can lift that cap, so the module reports it and leaves it be.
psm_on() {
  [ "$(settings get global low_power 2>/dev/null)" = 1 ]
}

# Put back every prop recorded in $STOCK. The flag goes first so SurfaceFlinger
# never sees durations mode together with restored phase offsets.
restore_stock_props() {
  [ -f "$STOCK" ] || return 0
  _flag=$(stock_value "$DURATIONS_FLAG")
  setprop "$DURATIONS_FLAG" "${_flag:-0}"
  while IFS='=' read -r _k _val; do
    [ -z "$_k" ] && continue
    [ "$_k" = "$DURATIONS_FLAG" ] && continue
    case "$_k" in ro.*) continue ;; esac   # setprop cannot write ro.*; see below
    _cur=$(getprop "$_k")
    [ "$_cur" = "$_val" ] && continue
    setprop "$_k" "${_val:-$(neutral_value "$_k")}"
  done < "$STOCK"
  restore_ro "$WAKE_TIMER_KEY"
  restore_ro "$TOUCH_TIMER_KEY"
}

# Put a read-only timer back to its firmware value (or remove it if firmware
# had none). ro.* props reset on every reboot anyway; this covers live
# switches. A key missing from the snapshot was never set by the module.
restore_ro() {
  grep -q "^$1=" "$STOCK" 2>/dev/null || return 0
  _orig=$(stock_value "$1")
  _cur=$(getprop "$1")
  [ "$_cur" = "$_orig" ] && return 0
  _rp=$(resetprop_bin) || return 0
  if [ -z "$_orig" ]; then
    "$_rp" -d "$1" >/dev/null 2>&1
  else
    "$_rp" "$1" "$_orig" >/dev/null 2>&1
  fi
}

# Set the profile's wake timer. Never fails the profile: a missing resetprop
# or a firmware value already in place is recorded in $WAKE_NOTE instead.
apply_wake() {
  rm -f "$WAKE_NOTE"
  _ms=$(profile_wake_ms "$1")
  [ -n "$_ms" ] || return 0
  _fw=$(stock_value "$WAKE_TIMER_KEY")
  case "$_fw" in
    ''|0) ;;
    *) echo "firmware already sets $WAKE_TIMER_KEY=$_fw; left as is" > "$WAKE_NOTE"
       log "Wake boost: $(cat "$WAKE_NOTE")."
       return 0 ;;
  esac
  if ! _rp=$(resetprop_bin); then
    echo "resetprop not found; wake boost skipped" > "$WAKE_NOTE"
    log "Wake boost: $(cat "$WAKE_NOTE")."
    return 0
  fi
  "$_rp" "$WAKE_TIMER_KEY" "$_ms" >/dev/null 2>&1
  if [ "$(getprop "$WAKE_TIMER_KEY")" = "$_ms" ]; then
    log "Wake boost: $WAKE_TIMER_KEY=$_ms."
  else
    echo "resetprop could not set $WAKE_TIMER_KEY" > "$WAKE_NOTE"
    log "Wake boost: $(cat "$WAKE_NOTE")."
  fi
}

# Make sure the touch boost timer runs for at least the profile's time. Like
# apply_wake, it never fails the profile: anything that stops it is recorded
# in $TOUCH_NOTE instead.
apply_touch() {
  rm -f "$TOUCH_NOTE"
  _ms=$(profile_touch_ms "$1")
  [ -n "$_ms" ] || return 0
  _fw=$(touch_fw_ms)
  if [ "$_fw" -ge "$_ms" ]; then
    echo "firmware already runs the touch timer at $_fw ms; left as is" > "$TOUCH_NOTE"
    log "Touch boost: $(cat "$TOUCH_NOTE")."
    return 0
  fi
  if ! _rp=$(resetprop_bin); then
    echo "resetprop not found; touch timer left at $_fw ms" > "$TOUCH_NOTE"
    log "Touch boost: $(cat "$TOUCH_NOTE")."
    return 0
  fi
  "$_rp" "$TOUCH_TIMER_KEY" "$_ms" >/dev/null 2>&1
  if [ "$(getprop "$TOUCH_TIMER_KEY")" = "$_ms" ]; then
    log "Touch boost: $TOUCH_TIMER_KEY=$_ms (firmware ran $_fw ms)."
  else
    echo "resetprop could not set $TOUCH_TIMER_KEY" > "$TOUCH_NOTE"
    log "Touch boost: $(cat "$TOUCH_NOTE")."
  fi
}

# ---------------------------------------------------------------------------
# Apply one profile's SurfaceFlinger props. Caller restores stock first.
# Returns 0 when the profile's props are in place, 1 when it stood down.
# ---------------------------------------------------------------------------
apply_sf_props() {
  _p=$1
  rm -f "$APPLIED" "$SKIP_REASON" "$WAKE_NOTE" "$TOUCH_NOTE"

  _thr=$(profile_threshold "$_p")
  [ -n "$_thr" ] && setprop "$THRESHOLD_KEY" "$_thr"

  if ! _durs=$(profile_durations "$_p"); then
    echo "$_p" > "$APPLIED"
    log "Profile $_p: SurfaceFlinger timing left at firmware values${_thr:+, $THRESHOLD_KEY=$_thr}."
    return 0
  fi

  # Durations too tight for this panel's frame time would starve apps.
  if ! profile_fits "$_p"; then
    _pk=$(panel_peak)
    echo "$_p needs a panel of at least $(profile_required_hz "$_p") Hz; $(panel_desc)" > "$SKIP_REASON"
    log "SKIP $_p: $(cat "$SKIP_REASON")."
    return 1
  fi

  # Read-only phase offsets cannot be cleared without editing vendor props.
  for _k in $FATAL_RO_KEYS; do
    if prop_is_set "$_k"; then
      echo "firmware sets $_k=$(getprop "$_k"); durations mode would abort SurfaceFlinger" > "$SKIP_REASON"
      log "SKIP $_p: $(cat "$SKIP_REASON")."
      return 1
    fi
  done

  _conflicts=""
  for _k in $FATAL_DEBUG_KEYS; do
    prop_is_set "$_k" && _conflicts="$_conflicts $_k"
  done
  if [ -n "$_conflicts" ] && [ "$(conf_get NEUTRALIZE_PHASE_OFFSETS 1)" != 1 ]; then
    echo "firmware phase offsets set ($_conflicts ) and NEUTRALIZE_PHASE_OFFSETS=0" > "$SKIP_REASON"
    log "SKIP $_p: $(cat "$SKIP_REASON")."
    return 1
  fi

  # Phase offsets are unused in durations mode; -1 means "unset" to SurfaceFlinger.
  for _k in $_conflicts; do
    setprop "$_k" -1
    if prop_is_set "$_k"; then
      echo "could not neutralise $_k (still $(getprop "$_k"))" > "$SKIP_REASON"
      log "ABORT $_p: $(cat "$SKIP_REASON"). Restoring stock."
      restore_stock_props
      return 1
    fi
  done

  # shellcheck disable=SC2086  # word splitting of the value list is intended
  set -- $_durs
  for _k in $DURATION_KEYS; do
    setprop "$_k" "$1"
    # Android 17 prefers "<key>.experimental" when the use_experimental_work_duration
    # aconfig flag is on. Override any firmware value there too so ours wins.
    [ -n "$(getprop "$_k.experimental")" ] && setprop "$_k.experimental" "$1"
    if [ "$(getprop "$_k")" != "$1" ]; then
      echo "$_k did not take value $1" > "$SKIP_REASON"
      log "ABORT $_p: $(cat "$SKIP_REASON"). Restoring stock."
      restore_stock_props
      return 1
    fi
    shift
  done

  apply_wake "$_p"
  apply_touch "$_p"

  # Flag last: durations mode turns on only once everything above is consistent.
  setprop "$DURATIONS_FLAG" 1
  echo "$_p" > "$APPLIED"
  log "Profile $_p: SurfaceFlinger props applied.${_conflicts:+ Neutralised:$_conflicts}"
  return 0
}

# ---------------------------------------------------------------------------
# Refresh-rate floor. Needs the settings provider (after boot completes).
# ---------------------------------------------------------------------------
apply_refresh() {
  _hz=""
  profile_fits "$1" && _hz=$(profile_min_hz "$1")
  if [ -n "$_hz" ]; then
    [ -f "$REFRESH_ORIG" ] || settings get system min_refresh_rate > "$REFRESH_ORIG"
    settings put system min_refresh_rate "$_hz"
    log "min_refresh_rate set to $_hz (One UI may still override this)."
    psm_on && log "Power Saving Mode is on: Android caps rendering at 60 Hz until it is turned off."
  elif [ -f "$REFRESH_ORIG" ]; then
    _orig=$(cat "$REFRESH_ORIG")
    if [ -z "$_orig" ] || [ "$_orig" = null ]; then
      settings delete system min_refresh_rate >/dev/null 2>&1
    else
      settings put system min_refresh_rate "$_orig"
    fi
    rm -f "$REFRESH_ORIG"
    log "min_refresh_rate restored to ${_orig:-unset}."
  fi
}

set_status() {
  [ -f "$MODDIR/module.prop" ] || return 0
  # Drop characters that are special in the sed replacement below.
  _st=$(printf '%s' "$1" | tr -d '&|\134')
  sed -i "s|^description=.*|description=[$_st] $BASE_DESC|" "$MODDIR/module.prop"
}

# Status text for the root manager's module list.
refresh_status() {
  _p=$(current_profile)
  _boot=$(cat "$BOOT_PROFILE" 2>/dev/null)
  if [ -f "$SKIP_REASON" ]; then
    set_status "Standby ($_p): SF timing left stock - $(cat "$SKIP_REASON")"
  elif [ -n "$_boot" ] && [ "$(sf_signature "$_p")" != "$(sf_signature "$_boot")" ]; then
    set_status "Profile $_p selected - reboot to apply SurfaceFlinger timing"
  else
    set_status "Active: $_p profile"
  fi
}
