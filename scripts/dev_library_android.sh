# Finding and reaching the app on an Android device, sourced by
# sync_dev_library.sh and other scripts (not run on its own). The dev-library
# sync's file transfer itself is in scripts/dev_library_sync.py.
#
#   source scripts/dev_library_android.sh
#   if android_resolve "$DEVICE"; then ... "$SERIAL" ...; fi
#
# A device argument is Android when it is an adb serial that `adb devices` lists
# (emulator-5554, or a phone's serial) or the AVD name of a running emulator
# (dev-android, dev-android-low), or an alias below (PaperT). The serial
# depends on boot order or, over Wi-Fi, on the connection, so an AVD name is
# resolved by asking each emulator its name and an alias by each device's
# hardware serial, never assumed.
#
# Where the app keeps things (debug build, so `run-as` works):
#   Documents (path_provider)  /data/data/<pkg>/app_flutter
#   prefs (shared_preferences) /data/data/<pkg>/shared_prefs/FlutterSharedPreferences.xml
#                              same `flutter.` keys as the iOS plist; read by
#                              dev_library_sync.py's load_prefs.

ADB="${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb"
# The applicationId; iOS keeps name.howison.…. Overridable to reach a copy
# installed under the old id (ANDROID_PKG=name.howison.violinPracticeCompanion).
ANDROID_PKG="${ANDROID_PKG:-app.stringlings}"
# MainActivity's class stays in the Kotlin namespace, so `am start -n` needs it
# in full: "$ANDROID_PKG/.MainActivity" would look in app.stringlings.
ANDROID_ACTIVITY="name.howison.violinPracticeCompanion.MainActivity"
ANDROID_PREFS="shared_prefs/FlutterSharedPreferences.xml"

# Physical Android devices by name: "alias hardware-serial" (ro.serialno, the
# same over USB and Wi-Fi, where adb's serial is an mDNS name instead). The
# name is also the device's dev-library branch (device/<name>).
ANDROID_ALIASES="PaperT 987800972719184"

# The hardware serial an alias stands for, or nothing.
android_alias_serial() {
  awk -v want="$1" '{ for (i = 1; i < NF; i += 2) if ($i == want) print $(i + 1) }' <<<"$ANDROID_ALIASES"
}

# Sets SERIAL and returns 0 if $1 names a connected Android device; returns 1
# (quietly, without touching SERIAL) otherwise, so iOS names fall through.
android_resolve() {
  local want="$1" s hw
  [[ -x "$ADB" ]] || return 1
  local serials
  serials=$("$ADB" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1}')
  [[ -n "$serials" ]] || return 1
  for s in $serials; do
    [[ "$s" == "$want" ]] && { SERIAL="$s"; return 0; }
  done
  hw=$(android_alias_serial "$want")
  [[ -n "$hw" ]] || hw="$want"
  for s in $serials; do
    [[ "$s" == emulator-* ]] && continue
    if [[ "$("$ADB" -s "$s" shell getprop ro.serialno 2>/dev/null | tr -d '\r')" == "$hw" ]]; then
      SERIAL="$s"
      return 0
    fi
  done
  for s in $serials; do
    [[ "$s" == emulator-* ]] || continue
    if [[ "$("$ADB" -s "$s" emu avd name 2>/dev/null | head -1 | tr -d '\r')" == "$want" ]]; then
      SERIAL="$s"
      return 0
    fi
  done
  return 1
}

android_adb() { "$ADB" -s "$SERIAL" "$@"; }

# A stable name for the device at $SERIAL: an emulator's AVD name, else the
# alias of its hardware serial, else that serial.
android_device_name() {
  local hw
  if [[ "$SERIAL" == emulator-* ]]; then
    android_adb emu avd name 2>/dev/null | head -1 | tr -d '\r'
    return
  fi
  hw=$(android_adb shell getprop ro.serialno 2>/dev/null | tr -d '\r')
  awk -v hw="$hw" '{ for (i = 1; i < NF; i += 2) if ($(i + 1) == hw) { print $i; found = 1 } }
    END { if (!found) print hw }' <<<"$ANDROID_ALIASES"
}

# run-as only works for a debuggable (debug/profile) build that is installed.
android_check_installed() {
  if ! android_adb shell run-as "$ANDROID_PKG" true >/dev/null 2>&1; then
    echo "$ANDROID_PKG is not installed as a debug build on $SERIAL (run-as fails)." >&2
    echo "Install it first: a flutter run on $SERIAL (CLAUDE.md, \"Android emulator\")." >&2
    exit 1
  fi
}

# Is a `flutter run` attached to this device? Prints its pid(s).
android_flutter_runs() {
  pgrep -f "flutter_tools.snapshot run .*-d ($SERIAL|${1:-$SERIAL})( |\$)" || true
}

android_stop_app() {
  android_adb shell am force-stop "$ANDROID_PKG"
}
