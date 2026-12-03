#!/system/bin/sh
# Galaxy Display Tuner: Action button (Magisk 28+, KernelSU, APatch).
# Cycles efficiency -> balanced -> fast -> ultra -> stock and applies it now.
# The WebUI (KernelSU / APatch) offers the same switch plus audit and speed tests.

MODDIR=${0%/*}
SCRIPT_TAG=action
# shellcheck source=common.sh
. "$MODDIR/common.sh"

current=$(current_profile)
case "$current" in
  efficiency) next=balanced ;;
  balanced)   next=fast ;;
  fast)       next=ultra ;;
  ultra)      next=stock ;;
  *)          next=efficiency ;;
esac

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
  *"reboot|1"*) echo "Reboot to apply the SurfaceFlinger timing for '$next'." ;;
  *)            echo "Applied. No reboot needed." ;;
esac
echo
echo "Recent log ($LOG):"
tail -n 10 "$LOG" 2>/dev/null
