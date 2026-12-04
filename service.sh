#!/system/bin/sh
# Galaxy Display Tuner: late_start service stage (non-blocking).
# 1. Watches for a SurfaceFlinger crash loop until boot completes and self-heals.
# 2. Clears the bootloop counter once boot completes.
# 3. Re-detects the panel's refresh rates (cached for the next post-fs-data).
# 4. Applies the profile's live part (refresh-rate floor, SystemUI bucket repair)
#    and notes Power Saving Mode, which caps rendering at 60 Hz while on.
# 5. Logs what SurfaceFlinger actually applied and shows status in the root manager.

MODDIR=${0%/*}
SCRIPT_TAG=service
# shellcheck source=common.sh
. "$MODDIR/common.sh"

last_pid=""
restarts=0
until boot_completed; do
  pid=$(pidof surfaceflinger)
  if [ -n "$pid" ]; then
    [ -n "$last_pid" ] && [ "$pid" != "$last_pid" ] && restarts=$((restarts + 1))
    last_pid=$pid
  fi
  if [ "$restarts" -ge 2 ] && [ -f "$APPLIED" ] && [ "$(cat "$APPLIED")" != stock ]; then
    log "SurfaceFlinger restarted $restarts times before boot completed. Restoring stock props and disabling module."
    restore_stock_props
    rm -f "$APPLIED"
    touch "$MODDIR/disable"
    set_status "Disabled: SurfaceFlinger crash loop detected, stock props restored"
    exit 0
  fi
  sleep 2
done

echo 0 > "$BOOTCOUNT"

# The display stack is up now. A changed result (first detection, or a
# firmware update that adds modes) takes effect for SurfaceFlinger next boot.
old_rates=$(panel_get RATES)
if detect_panel; then
  new_rates=$(panel_get RATES)
  [ "$new_rates" = "$old_rates" ] || log "Panel refresh rates: ${old_rates:-undetected} -> $new_rates Hz."
else
  log "Could not read display modes from dumpsys display; keeping ${old_rates:-no} cached rates."
fi

apply_refresh "$(current_profile)"
sysui_guard "$(current_profile)"

# Record what SurfaceFlinger is really using (VsyncConfiguration is dumped by
# the scheduler section, Scheduler.cpp), for before/after comparison.
sched=$(dumpsys SurfaceFlinger --scheduler 2>/dev/null)
vsync=$(printf '%s\n' "$sched" | grep -E 'duration:' | head -n 4)
[ -n "$vsync" ] && log "SurfaceFlinger vsync config:
$vsync"
timers=$(printf '%s\n' "$sched" | grep -E 'touchTimer|displayPowerTimer' | head -n 2 | sed 's/^[[:space:]]*//' | tr '\n' ' ')
[ -n "$timers" ] && log "SurfaceFlinger timers: $timers"

refresh_status
