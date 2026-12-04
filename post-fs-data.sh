#!/system/bin/sh
# Galaxy Display Tuner: post-fs-data stage.
# Runs before SurfaceFlinger starts, so props set here are what it reads at init.
# Blocking stage: keep it short, no waits.

MODDIR=${0%/*}
SCRIPT_TAG=post-fs-data
# shellcheck source=common.sh
. "$MODDIR/common.sh"

mkdir -p "$STATE_DIR"
rotate_log
rm -f "$APPLIED" "$SKIP_REASON" "$BOOT_PROFILE" "$WAKE_NOTE" "$TOUCH_NOTE"

# Bootloop guard: service.sh resets this after sys.boot_completed.
# Two boots in a row that never completed -> stand down on the third.
count=$(cat "$BOOTCOUNT" 2>/dev/null)
case "$count" in ''|*[!0-9]*) count=0 ;; esac
count=$((count + 1))
echo "$count" > "$BOOTCOUNT"
if [ "$count" -ge 3 ]; then
  log "Previous 2 boots did not complete. Disabling module; SurfaceFlinger left stock."
  echo 0 > "$BOOTCOUNT"
  touch "$MODDIR/disable"
  set_status "Disabled by bootloop guard - see $LOG"
  exit 0
fi

# debug.* props do not persist across reboots, so these are firmware values.
snapshot_stock

profile=$(current_profile)
[ "$(conf_get PROFILE "")" = "$profile" ] ||
  log "PROFILE '$(conf_get PROFILE "")' missing or invalid; using $profile."

apply_sf_props "$profile"
echo "$profile" > "$BOOT_PROFILE"
