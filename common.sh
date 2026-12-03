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

LEGACY_ID=adrenodisplay                        # the 2023 DisplayOverclocking module

BASE_DESC="SurfaceFlinger frame-pacing and touch-to-display latency tuning for Samsung Galaxy on One UI 9 (Android 17). Primary target: Galaxy S23 Ultra. Open the WebUI to switch profiles and run the audit and speed tests."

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
profile_durations() {
  case "$1" in
    balanced) echo "10500000 16600000 13500000 16600000 13500000 16600000" ;; # 27.1 ms, ~3.3 frames
    fast)     echo "8300000 12500000 10500000 12500000 10500000 12500000" ;;  # 20.8 ms, 2.5 frames
    ultra)    echo "6800000 8300000 8300000 10500000 8300000 10500000" ;;    # 15.1 ms, ~1.8 frames
    *) return 1 ;;
  esac
}

# Refresh-rate floor via Settings.System.min_refresh_rate (live, no reboot).
# Empty = One UI adaptive refresh stays in control.
profile_min_hz() {
  case "$1" in
    ultra) echo 120 ;;
  esac
}

# debug.sf.frame_rate_multiple_threshold: with 120, content below 60 fps is
# not scored at 120 Hz modes, so video and 30 fps games do not hold the panel
# at 120 Hz (RefreshRateSelector.cpp). Read at SurfaceFlinger start.
profile_threshold() {
  case "$1" in
    efficiency) echo 120 ;;
  esac
}

# What SurfaceFlinger must restart to pick up. Equal signatures = no reboot needed.
sf_signature() {
  echo "$(profile_durations "$1")|$(profile_threshold "$1")"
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
}

stock_value() {
  sed -n "s/^$1=//p" "$STOCK" 2>/dev/null | head -n 1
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
    _cur=$(getprop "$_k")
    [ "$_cur" = "$_val" ] && continue
    setprop "$_k" "${_val:-$(neutral_value "$_k")}"
  done < "$STOCK"
}

# ---------------------------------------------------------------------------
# Apply one profile's SurfaceFlinger props. Caller restores stock first.
# Returns 0 when the profile's props are in place, 1 when it stood down.
# ---------------------------------------------------------------------------
apply_sf_props() {
  _p=$1
  rm -f "$APPLIED" "$SKIP_REASON"

  _thr=$(profile_threshold "$_p")
  [ -n "$_thr" ] && setprop "$THRESHOLD_KEY" "$_thr"

  if ! _durs=$(profile_durations "$_p"); then
    echo "$_p" > "$APPLIED"
    log "Profile $_p: SurfaceFlinger timing left at firmware values${_thr:+, $THRESHOLD_KEY=$_thr}."
    return 0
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
  _hz=$(profile_min_hz "$1")
  if [ -n "$_hz" ]; then
    [ -f "$REFRESH_ORIG" ] || settings get system min_refresh_rate > "$REFRESH_ORIG"
    settings put system min_refresh_rate "$_hz"
    log "min_refresh_rate set to $_hz (One UI may still override this)."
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
  sed -i "s|^description=.*|description=[$1] $BASE_DESC|" "$MODDIR/module.prop"
}

# Status text for the root manager's module list.
refresh_status() {
  _p=$(current_profile)
  _boot=$(cat "$BOOT_PROFILE" 2>/dev/null)
  if [ -f "$SKIP_REASON" ]; then
    set_status "Standby ($_p): SF timing left stock for safety - see WebUI audit"
  elif [ -n "$_boot" ] && [ "$(sf_signature "$_p")" != "$(sf_signature "$_boot")" ]; then
    set_status "Profile $_p selected - reboot to apply SurfaceFlinger timing"
  else
    set_status "Active: $_p profile"
  fi
}
