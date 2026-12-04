#!/system/bin/sh
# Galaxy Display Tuner: Action button (Magisk 28+, KernelSU, APatch).
# Cycles efficiency -> balanced -> fast -> ultra -> stock and applies it now,
# skipping profiles this panel is too slow for.
# The WebUI (KernelSU / APatch) offers the same switch plus audit and speed tests.

MODDIR=${0%/*}
SCRIPT_TAG=action
# shellcheck source=common.sh
. "$MODDIR/common.sh"

boot_completed && detect_panel

next_of() {
  case "$1" in
    efficiency) echo balanced ;;
    balanced)   echo fast ;;
    fast)       echo ultra ;;
    ultra)      echo stock ;;
    *)          echo efficiency ;;
  esac
}

current=$(current_profile)
next=$(next_of "$current")
while ! profile_fits "$next"; do
  next=$(next_of "$next")
done

echo "Galaxy Display Tuner"
echo "--------------------"
echo "Profile: $current -> $next"
echo
result=$(sh "$MODDIR/apply_profile.sh" "$next")
case "$result" in
  *"sf|standby"*) echo "SurfaceFlinger timing left stock for safety:"
                  echo "  $(echo "$result" | sed -n 's/^sf|standby|//p')" ;;
esac
case "$result" in
  *"psm|1"*) echo "Power Saving Mode is on: Android caps rendering at 60 Hz until you turn it off." ;;
esac
case "$result" in
  *"reboot|1"*) echo "Reboot to apply the SurfaceFlinger timing for '$next'." ;;
  *)            echo "Applied. No reboot needed." ;;
esac
echo
echo "Recent log ($LOG):"
tail -n 10 "$LOG" 2>/dev/null
