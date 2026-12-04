# shellcheck shell=sh
# Galaxy Display Tuner: installer.
# Sourced by the Magisk / KernelSU / APatch module installer, which provides
# MODPATH, API, ARCH, BOOTMODE, ui_print, abort and set_perm_recursive.
# shellcheck disable=SC2034,SC2154

SKIPUNZIP=0          # let the installer extract the zip into $MODPATH first

MIN_API=34           # Android 14: same SurfaceFlinger vsync logic, less tested
TARGET_API=37        # Android 17 / One UI 9: checked against android-17.0.0_r2 source

SCRIPT_TAG=install
# shellcheck source=common.sh
. "$MODPATH/common.sh"

MODID=$(basename "$MODPATH")
MODULES=/data/adb/modules

ui_print "*************************************"
ui_print "  Galaxy Display Tuner"
ui_print "  $(grep_prop version "$MODPATH/module.prop")"
ui_print "*************************************"
ui_print "! USE AT YOUR OWN RISK. Rooting and modules"
ui_print "  already carry risk. The author is not"
ui_print "  responsible for bricks, boot loops, data"
ui_print "  loss, Knox, warranty or any other damage."
ui_print "  No warranty (GPL-3.0, sections 15-16)."
ui_print "  Back up first; safe mode = hold Volume"
ui_print "  Down during boot."
ui_print "*************************************"

# ---- Hard requirements: abort before anything is written ----
[ "$BOOTMODE" = true ] ||
  abort "! Install from the Magisk, KernelSU or APatch app. Recovery installs are not supported."
[ "$ARCH" = arm64 ] || abort "! arm64 required (this device reports $ARCH)."
[ "$API" -ge "$MIN_API" ] ||
  abort "! Android 14 (API $MIN_API) or newer required. This device is API $API."

manufacturer=$(getprop ro.product.vendor.manufacturer)
[ -n "$manufacturer" ] || manufacturer=$(getprop ro.product.manufacturer)
case "$(echo "$manufacturer" | tr '[:upper:]' '[:lower:]')" in
  samsung) ;;
  *) abort "! Samsung device required (found '$manufacturer')." ;;
esac

# ---- Device report: everything below is detected, nothing is model-specific ----
model=$(getprop ro.product.model)
platform=$(getprop ro.board.platform)
oneui=$(getprop ro.build.version.oneui)
ui_print "- Device  : $model"
ui_print "- SoC     : $(soc_label) ($platform)"
ui_print "- Android : API $API${oneui:+, One UI build $oneui}"
case "$model" in
  SM-S918*) ui_print "- Galaxy S23 Ultra: verified hardware." ;;
esac
[ "$API" -ge "$TARGET_API" ] ||
  ui_print "! Built for Android 17 (API $TARGET_API). Older builds use the same SurfaceFlinger checks but are less tested."

# Panel: read the refresh rates Android exposes and offer only the profiles
# whose frame budget fits the panel's top rate.
panel_known=0
if detect_panel; then
  panel_known=1
  ui_print "- Panel   : $(panel_get RATES | sed 's/ / \/ /g') Hz (top $(panel_peak) Hz)"
  for p in $PROFILES; do
    req=$(profile_required_hz "$p")
    [ -n "$req" ] || continue
    if profile_fits "$p"; then
      ui_print "  $p: available (needs >= $req Hz)"
    else
      ui_print "  $p: not available on this panel (needs >= $req Hz)"
    fi
  done
else
  ui_print "! Could not read display modes. Profiles are judged as on a 60 Hz panel"
  ui_print "  until the first boot detects the real rates."
fi
resetprop_bin >/dev/null ||
  ui_print "! resetprop not found: the Fast / Ultra wake and touch boosts will be skipped."
fw_touch=$(getprop "$TOUCH_TIMER_KEY")
if [ -n "$fw_touch" ]; then
  ui_print "- Touch boost timer: firmware sets $fw_touch ms (Fast / Ultra make it at least $(profile_touch_ms fast) ms)."
else
  ui_print "- Touch boost timer: firmware sets none, so SurfaceFlinger runs the AOSP default."
fi
psm_on && ui_print "- Power Saving Mode is on: Android caps rendering at 60 Hz until it is turned off."

# ---- Pre-flight: same checks post-fs-data repeats on every boot ----
for k in $FATAL_RO_KEYS; do
  if prop_is_set "$k"; then
    ui_print "! Firmware sets $k. Durations mode would crash SurfaceFlinger,"
    ui_print "  so the module will stay in standby on this firmware."
  fi
done
for k in $FATAL_DEBUG_KEYS; do
  prop_is_set "$k" && ui_print "- Firmware sets $k. It will be set to -1 at boot (unused in durations mode)."
done

# ---- Remove the 2023 module: its vendor build.prop overlay is unsafe ----
if [ -d "$MODULES/$LEGACY_ID" ] && [ "$MODID" != "$LEGACY_ID" ]; then
  touch "$MODULES/$LEGACY_ID/remove"
  ui_print "- Legacy DisplayOverclocking ($LEGACY_ID) will be removed on reboot."
  ui_print "  It overlaid a frozen copy of /vendor/build.prop with keystore lines deleted."
fi
rm -rf "/data/adb/modules_update/$LEGACY_ID"

# ---- Report other modules that touch the same things ----
for d in "$MODULES"/*/; do
  id=$(basename "$d")
  case "$id" in "$MODID"|"$LEGACY_ID") continue ;; esac
  [ -f "$d/disable" ] || [ -f "$d/remove" ] && continue
  if grep -qs 'debug\.sf\.' "$d/system.prop" "$d/post-fs-data.sh" "$d/service.sh"; then
    ui_print "! Conflict: module '$id' also sets debug.sf.* properties. Disable one of them."
  fi
  if [ -f "$d/system/vendor/build.prop" ] || [ -f "$d/vendor/build.prop" ]; then
    ui_print "! Warning: module '$id' overlays vendor build.prop. This breaks after OTAs."
  fi
done

# ---- Config and state (outside the module dir, so updates keep them) ----
# The template is rewritten on each install so its comments stay current.
# The user's choices are carried over. v7.0 used SF_PROFILE and MIN_REFRESH_HZ.
mkdir -p "$STATE_DIR"
keep_profile=""
keep_neutralize=""
if [ -f "$CONFIG" ]; then
  keep_profile=$(conf_get PROFILE "")
  if [ -z "$keep_profile" ]; then
    case "$(conf_get SF_PROFILE "")" in
      low_latency) keep_profile=fast ;;
      balanced|stock) keep_profile=$(conf_get SF_PROFILE "") ;;
    esac
    [ -n "$(conf_get MIN_REFRESH_HZ "")" ] &&
      ui_print "- MIN_REFRESH_HZ is replaced by profiles (ultra holds 120 Hz)."
  fi
  keep_neutralize=$(conf_get NEUTRALIZE_PHASE_OFFSETS "")
fi
cp "$MODPATH/config.conf" "$CONFIG"
if valid_profile "$keep_profile" && [ "$panel_known" = 1 ] && ! profile_fits "$keep_profile"; then
  ui_print "- Your profile '$keep_profile' does not fit this panel; using $DEFAULT_PROFILE."
elif valid_profile "$keep_profile"; then
  conf_set PROFILE "$keep_profile"
  ui_print "- Kept your profile: $keep_profile"
else
  ui_print "- Profile: $DEFAULT_PROFILE (change it in the WebUI)"
fi
case "$keep_neutralize" in 0|1) conf_set NEUTRALIZE_PHASE_OFFSETS "$keep_neutralize" ;; esac
echo 0 > "$BOOTCOUNT"
log "Installed $(grep_prop version "$MODPATH/module.prop") on $model ($(soc_label), $platform), API $API, panel rates: $(panel_get RATES || true)."

rm -f "$MODPATH/README.md" "$MODPATH/build.sh"
# The installer has already applied 0755/0644 to $MODPATH. webroot/ is left
# alone so KernelSU / APatch can apply their own WebUI SELinux context.
# Plain chmod for state: set_perm would relabel /data/adb files as system_file.
chmod 0700 "$STATE_DIR"
chmod 0600 "$STATE_DIR"/*

ui_print "- Done. Reboot to apply. Safe mode (hold Volume Down at boot)"
ui_print "  disables all modules if anything goes wrong."
