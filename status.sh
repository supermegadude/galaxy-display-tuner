#!/system/bin/sh
# Galaxy Display Tuner: live state report for the WebUI audit panel.
# Reads only live device state (getprop, settings, dumpsys) and compares it
# with what the selected profile should produce. Read-only: changes nothing.
#
# Output, one record per line, fields separated by "|":
#   meta|key|value
#   prof|name|lateSf|lateApp|earlySf|earlyApp|glSf|glApp|minHz|threshold
#   check|id|group|label|expected|actual|state|note
#       state: pass | fail | pending | warn | info
#   log|line

MODDIR=${0%/*}
SCRIPT_TAG=status
# shellcheck source=common.sh
. "$MODDIR/common.sh"

san() { printf '%s' "$1" | tr '|\n\r' '/  '; }
meta() { echo "meta|$1|$(san "$2")"; }
row() { echo "check|$1|$2|$(san "$3")|$(san "$4")|$(san "$5")|$6|$(san "$7")"; }

profile=$(current_profile)
boot=$(cat "$BOOT_PROFILE" 2>/dev/null)
skip=$(cat "$SKIP_REASON" 2>/dev/null)
booted=0; boot_completed && booted=1

reboot_needed=0
if [ -z "$boot" ] || [ "$(sf_signature "$profile")" != "$(sf_signature "$boot")" ]; then
  reboot_needed=1
fi

meta version "$(sed -n 's/^version=//p' "$MODDIR/module.prop")"
meta profile "$profile"
meta boot_profile "${boot:-none}"
meta reboot_needed "$reboot_needed"
meta skip_reason "$skip"
meta booted "$booted"
meta model "$(getprop ro.product.model)"
meta platform "$(getprop ro.board.platform)"
meta soc "$(getprop ro.soc.model)"
meta android "$(getprop ro.build.version.release)"
meta api "$(getprop ro.build.version.sdk)"
meta oneui "$(getprop ro.build.version.oneui)"
meta disabled "$([ -f "$MODDIR/disable" ] && echo 1 || echo 0)"

for p in $PROFILES; do
  durs=$(profile_durations "$p") || durs="- - - - - -"
  # shellcheck disable=SC2086  # split the six values into fields
  echo "prof|$p|$(echo $durs | tr ' ' '|')|$(profile_min_hz "$p")|$(profile_threshold "$p")"
done

# --- Live SurfaceFlinger properties --------------------------------------
# Profile-owned keys must hold the profile value; every other managed key
# must still hold the firmware value captured at boot.
durs=""
[ -z "$skip" ] && durs=$(profile_durations "$profile")
thr=$(profile_threshold "$profile")

check_stock() {  # id label key
  _act=$(getprop "$3")
  if [ ! -f "$STOCK" ]; then
    row "$1" props "$2" "firmware" "${_act:-unset}" info "No firmware snapshot yet (reboot once after install)"
    return
  fi
  _st=$(stock_value "$3")
  if [ "$_act" = "$_st" ] || { [ -z "$_st" ] && [ "$_act" = "$(neutral_value "$3")" ]; }; then
    row "$1" props "$2" "${_st:-unset} (firmware)" "${_act:-unset}" pass ""
  else
    row "$1" props "$2" "${_st:-unset} (firmware)" "${_act:-unset}" fail "Not the firmware value"
  fi
}

check_value() {  # id label key expected
  _act=$(getprop "$3")
  if [ "$_act" = "$4" ]; then
    row "$1" props "$2" "$4" "${_act:-unset}" pass ""
  else
    row "$1" props "$2" "$4" "${_act:-unset}" fail "Expected the $profile value"
  fi
}

if [ -n "$durs" ]; then
  check_value flag "Durations mode" "$DURATIONS_FLAG" 1
  # shellcheck disable=SC2086
  set -- $durs
  for k in $DURATION_KEYS; do
    check_value "${k#debug.sf.}" "${k#debug.sf.}" "$k" "$1"
    shift
  done
else
  check_stock flag "Durations mode" "$DURATIONS_FLAG"
  for k in $DURATION_KEYS; do
    check_stock "${k#debug.sf.}" "${k#debug.sf.}" "$k"
  done
fi
if [ -n "$thr" ]; then
  check_value threshold "Frame-rate multiple threshold" "$THRESHOLD_KEY" "$thr"
else
  check_stock threshold "Frame-rate multiple threshold" "$THRESHOLD_KEY"
fi

# --- What SurfaceFlinger is running --------------------------------------
# VsyncConfiguration::dump() via the scheduler section prints the late config
# first: "app duration: N ns   SF duration: N ns".
line=$(dumpsys SurfaceFlinger --scheduler 2>/dev/null | grep -m 1 '^[[:space:]]*app duration:')
run_app=$(printf '%s' "$line" | sed -n 's/.*app duration:[[:space:]]*\([-0-9]*\) ns.*/\1/p')
run_sf=$(printf '%s' "$line" | sed -n 's/.*SF duration:[[:space:]]*\([-0-9]*\) ns.*/\1/p')

run_check() {  # id label running expected
  if [ -z "$3" ]; then
    row "$1" running "$2" "${4:-firmware}" "unavailable" info "Could not parse dumpsys SurfaceFlinger --scheduler"
  elif [ -z "$4" ]; then
    if [ "$reboot_needed" = 1 ]; then
      row "$1" running "$2" "firmware" "$3 ns" pending "Reboot to return SurfaceFlinger to firmware timing"
    else
      row "$1" running "$2" "firmware" "$3 ns" info "Firmware timing (profile does not change it)"
    fi
  elif [ "$3" = "$4" ]; then
    row "$1" running "$2" "$4 ns" "$3 ns" pass ""
  elif [ "$reboot_needed" = 1 ]; then
    row "$1" running "$2" "$4 ns" "$3 ns" pending "SurfaceFlinger reads timing only at start: reboot to apply"
  else
    row "$1" running "$2" "$4 ns" "$3 ns" fail "Props are set but SurfaceFlinger runs other values (vendor override?)"
  fi
}
exp_sf=""; exp_app=""
if [ -n "$durs" ]; then
  # shellcheck disable=SC2086
  set -- $durs
  exp_sf=$1; exp_app=$2
fi
run_check run_sf "SurfaceFlinger: late SF duration" "$run_sf" "$exp_sf"
run_check run_app "SurfaceFlinger: late app duration" "$run_app" "$exp_app"

# --- Refresh rate ---------------------------------------------------------
min_now=$(settings get system min_refresh_rate 2>/dev/null)
hz=$(profile_min_hz "$profile")
if [ "$booted" != 1 ]; then
  row min_refresh refresh "Refresh-rate floor" "${hz:-not forced}" "boot in progress" info ""
elif [ -n "$hz" ]; then
  if [ "${min_now%.0}" = "$hz" ]; then
    row min_refresh refresh "Refresh-rate floor" "$hz Hz" "$min_now" pass "Check the Frame pacing test: it should report ~$hz Hz"
  else
    row min_refresh refresh "Refresh-rate floor" "$hz Hz" "$min_now" fail "min_refresh_rate not set"
  fi
elif [ -f "$REFRESH_ORIG" ]; then
  row min_refresh refresh "Refresh-rate floor" "not forced" "$min_now" fail "An earlier override was not restored"
else
  row min_refresh refresh "Refresh-rate floor" "not forced (One UI adaptive)" "${min_now:-null}" pass ""
fi
peak=$(settings get system peak_refresh_rate 2>/dev/null)
row peak_refresh refresh "Peak refresh rate setting" "-" "${peak:-null}" info "Set by One UI Motion smoothness"

# --- Safety ---------------------------------------------------------------
flag_now=$(getprop "$DURATIONS_FLAG")
case "$flag_now" in
  1|true|y|yes|on)
    offenders=""
    for k in $FATAL_RO_KEYS $FATAL_DEBUG_KEYS; do
      prop_is_set "$k" && offenders="$offenders $k=$(getprop "$k")"
    done
    if [ -z "$offenders" ]; then
      row abort safety "SurfaceFlinger abort conditions" "none set" "none set" pass "Durations mode with no phase offsets present"
    else
      row abort safety "SurfaceFlinger abort conditions" "none set" "$offenders" fail "SurfaceFlinger would abort on its next start. Switch to stock and reboot."
    fi ;;
  *) row abort safety "SurfaceFlinger abort conditions" "n/a" "phase-offset mode" pass "Durations mode off, check not applicable" ;;
esac

if [ -n "$skip" ]; then
  row standby safety "Safety standby" "profile applied" "standby" warn "$skip"
fi

count=$(cat "$BOOTCOUNT" 2>/dev/null)
if [ -f "$MODDIR/disable" ]; then
  row guard safety "Bootloop guard" "module enabled" "disabled" fail "Disabled by the guard or crash-loop watcher. See the log, then re-enable."
elif [ "$booted" = 1 ] && [ "${count:-0}" = 0 ]; then
  row guard safety "Bootloop guard" "counter 0 after boot" "counter 0" pass ""
else
  row guard safety "Bootloop guard" "counter 0 after boot" "counter ${count:-?}" info "service.sh resets it after boot completes"
fi

if [ -d "/data/adb/modules/$LEGACY_ID" ] && [ ! -f "/data/adb/modules/$LEGACY_ID/remove" ]; then
  row legacy safety "Legacy DisplayOverclocking" "removed" "installed" fail "Remove $LEGACY_ID: it overlays a stale /vendor/build.prop"
else
  row legacy safety "Legacy DisplayOverclocking" "removed" "not installed" pass ""
fi

conflicts=""
for d in /data/adb/modules/*/; do
  [ -d "$d" ] || continue
  id=$(basename "$d")
  case "$id" in "$MODULE_ID"|"$LEGACY_ID") continue ;; esac
  [ -f "$d/disable" ] || [ -f "$d/remove" ] && continue
  grep -qs 'debug\.sf\.' "$d/system.prop" "$d/post-fs-data.sh" "$d/service.sh" && conflicts="$conflicts $id"
done
if [ -z "$conflicts" ]; then
  row conflicts safety "Other modules setting debug.sf.*" "none" "none" pass ""
else
  row conflicts safety "Other modules setting debug.sf.*" "none" "$conflicts" warn "Disable them; last writer wins"
fi

tail -n 30 "$LOG" 2>/dev/null | while IFS= read -r l; do echo "log|$(san "$l")"; done
