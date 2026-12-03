# shellcheck shell=sh
# Galaxy Display Tuner: installer.
# Sourced by the Magisk / KernelSU / APatch module installer, which provides
# MODPATH, API, ARCH, BOOTMODE, ui_print, abort and set_perm_recursive.
# shellcheck disable=SC2034,SC2154

SKIPUNZIP=0          # let the installer extract the zip into $MODPATH first

MIN_API=34           # Android 14: same SurfaceFlinger vsync logic, less tested
TARGET_API=37        # Android 17 / One UI 9: validated against android-17.0.0_r2 source

SCRIPT_TAG=install
# shellcheck source=common.sh
. "$MODPATH/common.sh"

MODID=$(basename "$MODPATH")
MODULES=/data/adb/modules

ui_print "*************************************"
ui_print "  Galaxy Display Tuner"
ui_print "  $(grep_prop version "$MODPATH/module.prop")"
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

# ---- Device report ----
model=$(getprop ro.product.model)
platform=$(getprop ro.board.platform)
soc=$(getprop ro.soc.model)
oneui=$(getprop ro.build.version.oneui)
ui_print "- Device  : $model ($platform${soc:+ / $soc})"
ui_print "- Android : API $API${oneui:+, One UI build $oneui}"

case "$model" in
  SM-S918*) ui_print "- Galaxy S23 Ultra: primary target." ;;
  *)        ui_print "! $model is not the primary target (SM-S918*). Values are untested here." ;;
esac
case "$platform" in
  kalama) ui_print "- Snapdragon 8 Gen 2 (kalama) confirmed." ;;
  *)      ui_print "! Platform '$platform' is not kalama. SurfaceFlinger tuning is chip-agnostic, but values are untested." ;;
esac
[ "$API" -ge "$TARGET_API" ] ||
  ui_print "! Built for Android 17 (API $TARGET_API). Older builds use the same SurfaceFlinger checks but are less tested."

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
if valid_profile "$keep_profile"; then
  conf_set PROFILE "$keep_profile"
  ui_print "- Kept your profile: $keep_profile"
else
  ui_print "- Profile: $DEFAULT_PROFILE (change it in the WebUI)"
fi
case "$keep_neutralize" in 0|1) conf_set NEUTRALIZE_PHASE_OFFSETS "$keep_neutralize" ;; esac
echo 0 > "$BOOTCOUNT"
log "Installed $(grep_prop version "$MODPATH/module.prop") on $model, API $API, platform $platform."

rm -f "$MODPATH/README.md" "$MODPATH/build.sh"
# The installer has already applied 0755/0644 to $MODPATH. webroot/ is left
# alone so KernelSU / APatch can apply their own WebUI SELinux context.
# Plain chmod for state: set_perm would relabel /data/adb files as system_file.
chmod 0700 "$STATE_DIR"
chmod 0600 "$STATE_DIR"/*

ui_print "- Done. Reboot to apply. Safe mode (hold Volume Down at boot)"
ui_print "  disables all modules if anything goes wrong."
