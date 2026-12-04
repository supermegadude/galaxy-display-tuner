#!/system/bin/sh
# Galaxy Display Tuner: live state report for the WebUI audit panel.
# Reads only live device state (getprop, settings, dumpsys) and compares it
# with what the selected profile should produce. Read-only: changes nothing.
#
# Output, one record per line, fields separated by "|":
#   meta|key|value
#   prof|name|lateSf|lateApp|earlySf|earlyApp|glSf|glApp|minHz|threshold|requiredHz|fits|wakeMs|touchMs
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

# Refresh the panel cache when the display stack is up. Read-only for the
# device: this only updates the module's own cache file.
boot_completed && detect_panel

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
meta soc_label "$(soc_label)"
meta panel_peak "$(panel_peak)"
meta panel_min "$(panel_get MIN_HZ)"
meta panel_rates "$(panel_get RATES)"
case "$(getprop ro.product.model)" in SM-S918*) meta verified 1 ;; *) meta verified 0 ;; esac
meta android "$(getprop ro.build.version.release)"
meta api "$(getprop ro.build.version.sdk)"
meta oneui "$(getprop ro.build.version.oneui)"
meta disabled "$([ -f "$MODDIR/disable" ] && echo 1 || echo 0)"
psm=0; psm_on && psm=1
meta psm "$psm"

for p in $PROFILES; do
  durs=$(profile_durations "$p") || durs="- - - - - -"
  fits=0; profile_fits "$p" && fits=1
  # shellcheck disable=SC2086  # split the six values into fields
  echo "prof|$p|$(echo $durs | tr ' ' '|')|$(profile_min_hz "$p")|$(profile_threshold "$p")|$(profile_required_hz "$p")|$fits|$(profile_wake_ms "$p")|$(profile_touch_ms "$p")"
done

# --- Device and panel (detected, informational) ---------------------------
row soc device "SoC" "-" "$(soc_label) ($(getprop ro.board.platform))" info "Profiles do not depend on the chip: SurfaceFlinger timing is the same on Snapdragon, Exynos and MediaTek"
rates=$(panel_get RATES)
if [ -n "$rates" ]; then
  pmin=$(panel_get MIN_HZ); ppk=$(panel_peak)
  if [ "$pmin" = "$ppk" ]; then kind="fixed $ppk Hz"
  elif [ "$pmin" -lt 48 ]; then kind="variable $pmin-$ppk Hz (low-rate modes exposed)"
  else kind="adaptive $pmin-$ppk Hz"; fi
  row panel device "Panel refresh rates" "-" "$(echo "$rates" | sed 's/ / \/ /g') Hz" info "$kind, as exposed by Android. LTPO panels may also drop lower inside the panel."
else
  row panel device "Panel refresh rates" "detected" "unknown" warn "dumpsys display gave no modes. Profiles are judged as on a 60 Hz panel."
fi
req=$(profile_required_hz "$profile")
if [ -z "$req" ]; then
  row fit device "Profile fits this panel" "any panel" "$profile" pass "This profile keeps firmware timing"
elif profile_fits "$profile"; then
  if [ -n "$rates" ]; then
    row fit device "Profile fits this panel" ">= $req Hz" "$(panel_peak) Hz" pass ""
  else
    row fit device "Profile fits this panel" ">= $req Hz" "unknown (judged as 60 Hz)" pass ""
  fi
else
  row fit device "Profile fits this panel" ">= $req Hz" "${rates:+$(panel_peak) Hz}${rates:-unknown (judged as 60 Hz)}" fail "Too tight for this panel: SurfaceFlinger timing stays stock. Pick a profile the WebUI offers."
fi
rrm=$(settings get secure refresh_rate_mode 2>/dev/null)
case "$rrm" in ''|null) ;; *)
  row rrm device "Samsung Motion smoothness (refresh_rate_mode)" "-" "$rrm" info "One UI's own setting, read only. Standard (60 Hz) can cap what the floor achieves." ;;
esac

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
sched=$(dumpsys SurfaceFlinger --scheduler 2>/dev/null)
line=$(printf '%s\n' "$sched" | grep -m 1 '^[[:space:]]*app duration:')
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

# --- Screen wake and lock screen -----------------------------------------
# Wake boost: the display power timer SurfaceFlinger read at start.
wake_note=$(cat "$WAKE_NOTE" 2>/dev/null)
wake_ms=""
[ -z "$skip" ] && wake_ms=$(profile_wake_ms "$profile")
wake_fw=$(stock_value "$WAKE_TIMER_KEY")
wake_now=$(getprop "$WAKE_TIMER_KEY")
if [ -n "$wake_ms" ] && [ -n "$wake_note" ]; then
  case "$wake_note" in
    firmware*) row wake_prop wake "Wake boost (display power timer)" "$wake_ms ms or firmware" "${wake_now:-unset} ms" pass "$wake_note" ;;
    *) row wake_prop wake "Wake boost (display power timer)" "$wake_ms ms" "${wake_now:-unset}" warn "$wake_note" ;;
  esac
elif [ -n "$wake_ms" ]; then
  if [ "$wake_now" = "$wake_ms" ]; then
    row wake_prop wake "Wake boost (display power timer)" "$wake_ms ms" "$wake_now ms" pass "Top refresh rate during screen-on and for $wake_ms ms after"
  else
    row wake_prop wake "Wake boost (display power timer)" "$wake_ms ms" "${wake_now:-unset}" fail "Not set. Switch profile again or reboot."
  fi
elif [ "$wake_now" = "$wake_fw" ]; then
  row wake_prop wake "Wake boost (display power timer)" "${wake_fw:-unset} (firmware)" "${wake_now:-unset}" pass "This profile keeps the firmware wake ramp (AOD power unchanged)"
else
  row wake_prop wake "Wake boost (display power timer)" "${wake_fw:-unset} (firmware)" "${wake_now:-unset}" fail "Not the firmware value"
fi

# What SurfaceFlinger runs: Scheduler::dump prints displayPowerTimer per display.
wl=$(printf '%s\n' "$sched" | grep -m 1 'displayPowerTimer')
if [ -z "$wl" ]; then
  row wake_run wake "SurfaceFlinger: wake boost running" "${wake_ms:-firmware}" "unavailable" info "No displayPowerTimer line in dumpsys SurfaceFlinger --scheduler"
else
  run_ms=$(printf '%s' "$wl" | sed -n 's/.*displayPowerTimer[^0-9]*\([0-9][0-9]*\).*/\1/p')
  exp_run=$wake_ms
  [ -z "$exp_run" ] || [ -n "$wake_note" ] && exp_run=${wake_fw:-}
  [ "$exp_run" = 0 ] && exp_run=""
  if [ "${run_ms:-}" = "${exp_run:-}" ]; then
    row wake_run wake "SurfaceFlinger: wake boost running" "${exp_run:-off}${exp_run:+ ms}" "${run_ms:-off}${run_ms:+ ms}" pass ""
  elif [ "$reboot_needed" = 1 ]; then
    row wake_run wake "SurfaceFlinger: wake boost running" "${exp_run:-off}${exp_run:+ ms}" "${run_ms:-off}${run_ms:+ ms}" pending "SurfaceFlinger reads this only at start: reboot to apply"
  else
    row wake_run wake "SurfaceFlinger: wake boost running" "${exp_run:-off}${exp_run:+ ms}" "${run_ms:-off}${run_ms:+ ms}" fail "Prop is set but SurfaceFlinger runs another value"
  fi
fi

# --- Touch response ---------------------------------------------------------
# Touch boost timer: each touch resets SurfaceFlinger's TouchTimer, and while
# it runs the top refresh rate ranks first (Scheduler::startTimers).
touch_note=$(cat "$TOUCH_NOTE" 2>/dev/null)
touch_want=""
[ -z "$skip" ] && touch_want=$(profile_touch_ms "$profile")
touch_fw=$(touch_fw_ms)
touch_now=$(getprop "$TOUCH_TIMER_KEY")
touch_fw_prop=$(stock_value "$TOUCH_TIMER_KEY")
grep -q "^$TOUCH_TIMER_KEY=" "$STOCK" 2>/dev/null || touch_fw_prop=$touch_now   # v7.3.0 snapshot
if [ -n "$touch_want" ] && [ -n "$touch_note" ]; then
  case "$touch_note" in
    firmware*) row touch_prop touch "Touch boost timer" ">= $touch_want ms" "${touch_now:-unset} (runs $touch_fw ms)" pass "$touch_note" ;;
    *) row touch_prop touch "Touch boost timer" ">= $touch_want ms" "${touch_now:-unset} (runs $touch_fw ms)" warn "$touch_note" ;;
  esac
elif [ -n "$touch_want" ]; then
  if [ "$touch_now" = "$touch_want" ]; then
    row touch_prop touch "Touch boost timer" ">= $touch_want ms" "$touch_now ms" pass "Firmware ran $touch_fw ms. Top rate for $touch_want ms after each touch."
  else
    row touch_prop touch "Touch boost timer" ">= $touch_want ms" "${touch_now:-unset}" fail "Not set. Switch profile again or reboot."
  fi
elif [ "$touch_now" = "$touch_fw_prop" ]; then
  row touch_prop touch "Touch boost timer" "firmware" "${touch_now:-unset (AOSP default)}" pass "This profile keeps the firmware touch timer ($touch_fw ms)"
else
  row touch_prop touch "Touch boost timer" "${touch_fw_prop:-unset} (firmware)" "${touch_now:-unset}" fail "Not the firmware value"
fi

# What SurfaceFlinger runs: Scheduler::dump prints touchTimer.
tl=$(printf '%s\n' "$sched" | grep -m 1 'touchTimer')
touch_exp=$touch_fw
[ -n "$touch_want" ] && [ -z "$touch_note" ] && touch_exp=$touch_want
[ "$touch_exp" = 0 ] && touch_exp=""
if [ -z "$tl" ]; then
  row touch_run touch "SurfaceFlinger: touch boost running" "${touch_exp:-off}${touch_exp:+ ms}" "unavailable" info "No touchTimer line in dumpsys SurfaceFlinger --scheduler"
else
  touch_run=$(printf '%s' "$tl" | sed -n 's/.*touchTimer[^0-9]*\([0-9][0-9]*\).*/\1/p')
  if [ "${touch_run:-}" = "${touch_exp:-}" ]; then
    row touch_run touch "SurfaceFlinger: touch boost running" "${touch_exp:-off}${touch_exp:+ ms}" "${touch_run:-off}${touch_run:+ ms}" pass "Run the Touch → top rate test to see it work"
  elif [ "$reboot_needed" = 1 ]; then
    row touch_run touch "SurfaceFlinger: touch boost running" "${touch_exp:-off}${touch_exp:+ ms}" "${touch_run:-off}${touch_run:+ ms}" pending "SurfaceFlinger reads this only at start: reboot to apply"
  elif [ -n "$touch_run" ] && [ -n "$touch_exp" ] && [ "$touch_run" -gt "$touch_exp" ]; then
    row touch_run touch "SurfaceFlinger: touch boost running" "${touch_exp} ms" "$touch_run ms" pass "A longer timer than expected (vendor value): still a touch boost"
  else
    row touch_run touch "SurfaceFlinger: touch boost running" "${touch_exp:-off}${touch_exp:+ ms}" "${touch_run:-off}${touch_run:+ ms}" fail "Prop is set but SurfaceFlinger runs another value"
  fi
fi
fro=$(getprop "$FRAME_RATE_OVERRIDE_KEY")
row touch_fro touch "Frame-rate override (sets the AOSP touch timer default)" "-" "${fro:-unset (true)}" info "When off and the firmware sets no timer, AOSP runs no touch boost at all"
row touch_tsp touch "Touch-controller scan rate" "firmware" "not changed" info "Samsung's touch firmware sets the scan rate; the Touch test's drag measures it. No public driver source documents a safe game-mode command."

oom=$(sysui_oom_adj)
if [ -z "$oom" ]; then
  row sysui_prio wake "SystemUI process priority" "persistent" "unavailable" info "SystemUI process not found"
elif [ "$oom" -le -700 ]; then
  row sysui_prio wake "SystemUI process priority" "persistent (oom_score_adj <= -700)" "$oom" pass "Never killed or frozen in the background"
else
  row sysui_prio wake "SystemUI process priority" "persistent (oom_score_adj <= -700)" "$oom" warn "SystemUI is not running as a persistent process"
fi

bk=$(sysui_bucket)
case "$bk" in
  '') row sysui_bucket wake "SystemUI app-standby bucket" "exempted or active" "unavailable" info "" ;;
  5|10) row sysui_bucket wake "SystemUI app-standby bucket" "exempted or active" "$bk" pass "5 = exempted, 10 = active" ;;
  20) row sysui_bucket wake "SystemUI app-standby bucket" "exempted or active" "$bk" info "Working set: not throttled enough to delay wake" ;;
  *) row sysui_bucket wake "SystemUI app-standby bucket" "exempted or active" "$bk" warn "Throttled bucket. Balanced, Fast and Ultra set it back to active after boot." ;;
esac

if dumpsys deviceidle whitelist 2>/dev/null | grep -q "$SYSUI"; then dz="exempt"; else dz="not exempt"; fi
row sysui_doze wake "SystemUI Doze exemption" "-" "$dz" info "Doze ends as soon as the screen turns on, so it does not delay the lock screen"

aod=$(settings get system aod_mode 2>/dev/null)
dao=$(settings get secure doze_always_on 2>/dev/null)
row aod wake "Always On Display setting (read only)" "-" "aod_mode=${aod:-null}, doze_always_on=${dao:-null}" info "Fast and Ultra's wake boost also covers AOD; watch AOD battery if you use it"

# --- Refresh rate ---------------------------------------------------------
min_now=$(settings get system min_refresh_rate 2>/dev/null)
hz=""
profile_fits "$profile" && hz=$(profile_min_hz "$profile")
if [ "$booted" != 1 ]; then
  row min_refresh refresh "Refresh-rate floor" "${hz:-not forced}" "boot in progress" info ""
elif [ -n "$hz" ]; then
  if [ "${min_now%.0}" = "$hz" ]; then
    if [ "$psm" = 1 ]; then
      row min_refresh refresh "Refresh-rate floor" "$hz Hz" "$min_now" pass "Set. Power Saving Mode caps rendering at 60 Hz until it is turned off"
    else
      row min_refresh refresh "Refresh-rate floor" "$hz Hz" "$min_now" pass "The Frame pacing test should report about $hz Hz"
    fi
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

# --- Power Saving Mode ------------------------------------------------------
# DisplayModeDirector: LOW_POWER_MODE -> render rate [0, 60] Hz at
# PRIORITY_LOW_POWER_MODE_RENDER_RATE, above every user refresh setting.
if [ "$psm" = 1 ]; then
  if [ -n "$hz" ] && [ "$hz" -gt 60 ]; then
    row psm power "Power Saving Mode" "-" "on" warn "Android caps rendering at 60 Hz while it is on, above the $hz Hz floor. Ultra's floor returns when it is turned off."
  else
    row psm power "Power Saving Mode" "-" "on" info "Android caps rendering at 60 Hz while it is on. Test results now show the cap, not the profile."
  fi
else
  row psm power "Power Saving Mode" "-" "off" pass "No 60 Hz render cap"
fi
row psm_override power "High refresh rate during Power Saving Mode" "not overridden" "not overridden" info "The cap is a system_server vote with no setting to lift it. Tools that keep 120 Hz there hook the framework (LSPosed); this module does not."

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
