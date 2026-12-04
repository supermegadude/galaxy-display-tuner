#!/system/bin/sh
# Galaxy Display Tuner: switch profile now. Used by the WebUI and action.sh.
# Usage: apply_profile.sh <efficiency|balanced|fast|ultra|stock>
#
# Saves the choice (kept across reboots and module updates). Then:
#   - refresh-rate floor, SystemUI bucket repair -> applied immediately
#   - SurfaceFlinger props, wake and touch boost -> set immediately, but SurfaceFlinger
#                             reads them only at start, so they take effect
#                             after a reboot
# Output: one "key|value" per line for the WebUI.

MODDIR=${0%/*}
SCRIPT_TAG=apply
# shellcheck source=common.sh
. "$MODDIR/common.sh"

new=$1
if ! valid_profile "$new"; then
  echo "error|unknown profile '$new' (expected: $PROFILES)"
  exit 2
fi

# Judge the profile against the panel as it is now.
boot_completed && detect_panel
if ! profile_fits "$new"; then
  echo "error|$new needs a panel of at least $(profile_required_hz "$new") Hz; $(panel_desc)"
  exit 3
fi

mkdir -p "$STATE_DIR"
old=$(current_profile)
conf_set PROFILE "$new"

# post-fs-data snapshots firmware values each boot. If it has not run yet
# (no reboot since install) nothing of ours is set, so snapshot now.
[ -f "$STOCK" ] || snapshot_stock
# A v7.3.0 snapshot has no touch timer entry; nothing has set it yet this boot.
stock_add_missing "$TOUCH_TIMER_KEY"
restore_stock_props

if apply_sf_props "$new"; then
  echo "sf|applied"
else
  echo "sf|standby|$(cat "$SKIP_REASON" 2>/dev/null)"
fi

if boot_completed; then
  apply_refresh "$new"
  sysui_guard "$new"
  echo "refresh|$(settings get system min_refresh_rate)"
  if psm_on; then echo "psm|1"; else echo "psm|0"; fi
fi

boot=$(cat "$BOOT_PROFILE" 2>/dev/null)
if [ -z "$boot" ] || [ "$(sf_signature "$new")" != "$(sf_signature "$boot")" ]; then
  echo "reboot|1"
else
  echo "reboot|0"
fi

log "Profile $old -> $new (live switch)."
refresh_status
echo "ok|$new"
