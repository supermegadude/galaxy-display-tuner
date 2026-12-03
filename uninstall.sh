#!/system/bin/sh
# Galaxy Display Tuner: removal.
# debug.sf.* props are not persistent, so they are gone after this reboot.
# Only the optional min_refresh_rate setting persists; restore it once the
# settings provider is up, then delete the state directory.
# Self-contained: the module directory may already be gone when the job runs.

STATE_DIR=/data/adb/galaxy_display_tuner
REFRESH_ORIG="$STATE_DIR/min_refresh_rate.orig"

(
  if [ -f "$REFRESH_ORIG" ]; then
    orig=$(cat "$REFRESH_ORIG")
    until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 5; done
    if [ -z "$orig" ] || [ "$orig" = null ]; then
      settings delete system min_refresh_rate
    else
      settings put system min_refresh_rate "$orig"
    fi
  fi
  rm -rf "$STATE_DIR"
) </dev/null >/dev/null 2>&1 &
