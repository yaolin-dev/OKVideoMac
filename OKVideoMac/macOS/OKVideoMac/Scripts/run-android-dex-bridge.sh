#!/bin/zsh
set -euo pipefail

# DEVELOPER-ONLY MANUAL TOOL.
# This script is not used by the OKVideoMac product runtime. It intentionally
# requires an explicit emulator serial and verifies its AVD before installing
# or changing anything on that device. Public users must not treat these
# defaults as production runtime behavior; the App uses its ownership-verified
# managed Android runtime instead.

SCRIPT_DIR=${0:A:h}
REPOSITORY_ROOT=${SCRIPT_DIR:h:h:h}
: ${ANDROID_SDK_ROOT:=${ANDROID_HOME:-$HOME/Library/Android/sdk}}
: ${ANDROID_AVD_HOME:=$HOME/.android/avd}
: ${OKVIDEO_ANDROID_RUNTIME_DIR:=${TMPDIR:-/tmp}/OKVideoMac-AndroidRuntime}
RUNTIME_DIR=$OKVIDEO_ANDROID_RUNTIME_DIR
APK="$REPOSITORY_ROOT/Helpers/AndroidDexBridge/app/build/outputs/apk/release/app-release.apk"
ADB="$ANDROID_SDK_ROOT/platform-tools/adb"
EMULATOR="$ANDROID_SDK_ROOT/emulator/emulator"
: "${ANDROID_SERIAL:?Set ANDROID_SERIAL to the dedicated OKVideo emulator serial}"
DEVICE="$ANDROID_SERIAL"
EXPECTED_AVD="${OKVIDEO_ANDROID_AVD_NAME:-OKVideoDexBridge}"
if [[ "$DEVICE" != emulator-<-> ]]; then
    print -u2 "Use an explicit emulator serial, such as emulator-5574."
    exit 1
fi
DEVICE_PORT=${DEVICE#emulator-}
if (( DEVICE_PORT < 5554 || DEVICE_PORT > 5682 || DEVICE_PORT % 2 != 0 )); then
    print -u2 "The emulator console port must be even and between 5554 and 5682."
    exit 1
fi

assert_device_owner() {
    local actual_avd
    actual_avd="$("$ADB" -s "$DEVICE" emu avd name | tr -d '\r' | head -n 1)"
    if [[ "$actual_avd" != "$EXPECTED_AVD" ]]; then
        print -u2 "Refusing device $DEVICE: AVD '$actual_avd' is not '$EXPECTED_AVD'."
        exit 1
    fi
}

export ANDROID_SDK_ROOT ANDROID_AVD_HOME

mkdir -p "$RUNTIME_DIR"

if "$ADB" -s "$DEVICE" get-state >/dev/null 2>&1; then
    assert_device_owner
else
    FIRST_BOOT=()
    if [[ ! -f "$RUNTIME_DIR/userdata-qemu.img" ]]; then
        FIRST_BOOT=(-wipe-data)
    fi
    nohup "$EMULATOR" \
        -avd "$EXPECTED_AVD" \
        -port "$DEVICE_PORT" \
        -no-window \
        -no-audio \
        -no-boot-anim \
        -no-metrics \
        -no-snapshot \
        -gpu off \
        -accel on \
        -datadir "$RUNTIME_DIR" \
        -show-kernel \
        "${FIRST_BOOT[@]}" \
        >"$RUNTIME_DIR/emulator.log" 2>&1 </dev/null &
    EMULATOR_PID=$!
    print $EMULATOR_PID >"$RUNTIME_DIR/emulator.pid"
fi

BOOT_WAIT_STARTED=$SECONDS
while ! "$ADB" -s "$DEVICE" get-state >/dev/null 2>&1; do
    if (( SECONDS - BOOT_WAIT_STARTED > 240 )); then
        print -u2 "The dedicated emulator did not connect within 240 seconds"
        exit 1
    fi
    if [[ -n "${EMULATOR_PID:-}" ]] && ! kill -0 "$EMULATOR_PID" 2>/dev/null; then
        print -u2 "The dedicated emulator exited before connecting"
        exit 1
    fi
    sleep 1
done
assert_device_owner
while [[ "$("$ADB" -s "$DEVICE" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" != "1" ]]; do
    if (( SECONDS - BOOT_WAIT_STARTED > 240 )); then
        print -u2 "Android emulator did not boot within 240 seconds"
        exit 1
    fi
    sleep 1
done
assert_device_owner

[[ -f "$APK" ]] || {
    print -u2 "Build the bridge APK first: Scripts/build-android-dex-bridge.sh"
    exit 1
}
APKSIGNER=""
while IFS= read -r candidate; do
    [[ -x "$candidate" ]] && APKSIGNER="$candidate"
done < <(find "$ANDROID_SDK_ROOT/build-tools" -mindepth 2 -maxdepth 2 \
    -path '*/apksigner' -type f 2>/dev/null | sort -V)
[[ -x "$APKSIGNER" ]] || {
    print -u2 "Android SDK apksigner is required before installing the Release bridge."
    exit 1
}
python3 "$SCRIPT_DIR/verify-android-certificate.py" --apksigner "$APKSIGNER" \
    --apk "$APK" --pin "$SCRIPT_DIR/android-bridge-signing.sha256" >/dev/null

# Do not overwrite a port forward belonging to another device or service.
existing_forwards="$("$ADB" forward --list)"
for mapping in 19978:9978 18096:8096 16677:6677; do
    local_port=${mapping%:*}
    remote_port=${mapping#*:}
    existing="$(print -r -- "$existing_forwards" | awk -v wanted="tcp:$local_port" '$2 == wanted { print $1 " " $3 }')"
    if [[ -n "$existing" && "$existing" != "$DEVICE tcp:$remote_port" ]]; then
        print -u2 "Refusing to replace an existing ADB forward on port $local_port."
        exit 1
    fi
done
ensure_forward() {
    local local_port="$1" remote_port="$2" existing
    existing="$("$ADB" forward --list | awk -v wanted="tcp:$local_port" '$2 == wanted { print $1 " " $3 }')"
    if [[ -n "$existing" ]]; then
        if [[ "$existing" != "$DEVICE tcp:$remote_port" ]]; then
            print -u2 "Refusing to replace an existing ADB forward on port $local_port."
            exit 1
        fi
    else
        "$ADB" -s "$DEVICE" forward --no-rebind "tcp:$local_port" "tcp:$remote_port"
    fi
}

ensure_forward 19978 9978
ensure_forward 18096 8096
ensure_forward 16677 6677

"$ADB" -s "$DEVICE" shell cmd wifi clear-user-disabled-networks \
    >/dev/null 2>&1 || true
if ! "$ADB" -s "$DEVICE" shell cmd wifi status 2>/dev/null |
    grep -q "Wifi is connected"; then
    "$ADB" -s "$DEVICE" shell cmd wifi connect-network AndroidWifi open
fi

"$ADB" -s "$DEVICE" install -r "$APK"
"$ADB" -s "$DEVICE" shell am start -n com.okvideomac.dexbridge/.BridgeActivity
curl --fail --silent --show-error --max-time 5 http://127.0.0.1:19978/health
