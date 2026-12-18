#!/bin/bash
set -euo pipefail

# Use a dedicated AVD. Never infer a device from `adb devices` or its foreground app.
: "${ANDROID_SERIAL:?Set ANDROID_SERIAL to the dedicated OKVideo emulator serial}"
: "${ANDROID_HOME:?Set ANDROID_HOME to the Android SDK}"
adb="$ANDROID_HOME/platform-tools/adb"
require_owned_device() {
local avd_name
avd_name="$($adb -s "$ANDROID_SERIAL" emu avd name | tr -d '\r' | head -n 1)"
if [[ "$avd_name" != "OKVideoFongMiCompat" ]]; then
    echo "Refusing to run: $ANDROID_SERIAL belongs to '$avd_name', expected OKVideoFongMiCompat." >&2
    exit 1
fi
if [[ "$("$adb" -s "$ANDROID_SERIAL" shell getprop sys.boot_completed | tr -d '\r')" != "1" ]]; then
    echo "The dedicated OKVideo emulator has not finished booting; retry after startup." >&2
    exit 1
fi
}
require_owned_device

bridge_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$bridge_root"
python3 scripts/prepare-python-runtime.py
./gradlew --no-daemon -PcompatibilityFixture=true \
    :app:assembleDebug :app:assembleDebugAndroidTest :app:testReleaseUnitTest :app:assembleRelease
# Release assembly also resolves library runtime/lint configurations. This
# compile check is not a deliverable; package-app.sh signs and verifies that.

require_owned_device
"$adb" -s "$ANDROID_SERIAL" install -r app/build/outputs/apk/debug/app-debug.apk
require_owned_device
"$adb" -s "$ANDROID_SERIAL" install -r app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
result="${OKVIDEO_RUNTIME_TEST_LOG:-/tmp/okvideo-fongmi-runtime-tests.log}"
require_owned_device
"$adb" -s "$ANDROID_SERIAL" shell am instrument -w \
    -e capture true \
    -e class com.okvideomac.dexbridge.ConfigurationNetworkPolicyTest,com.okvideomac.dexbridge.LiveDanmakuRegistryTest,com.okvideomac.dexbridge.ProviderScopedRuntimeIdentityTest,com.okvideomac.dexbridge.FongMiLiveProviderTest,com.okvideomac.dexbridge.FongMiQuickJSRuntimeTest,com.okvideomac.dexbridge.FongMiStructuredDialogTest,com.okvideomac.dexbridge.FongMiNetworkCompatibilityTest,com.okvideomac.dexbridge.FongMiJavaScriptProviderTest,com.okvideomac.dexbridge.FongMiPythonRuntimeTest,com.okvideomac.dexbridge.FongMiPythonProviderTest,com.okvideomac.dexbridge.FongMiTimeshiftProviderTest,com.okvideomac.dexbridge.FongMiWebProfileTest,com.okvideomac.dexbridge.FongMiWebCookieStoreTest,com.okvideomac.dexbridge.FongMiWebRequestTest,com.okvideomac.dexbridge.FongMiWebSynchronizationTest,com.okvideomac.dexbridge.FongMiWebInteractionTest \
    com.okvideomac.dexbridge.compatfixture.test/androidx.test.runner.AndroidJUnitRunner | tee "$result"
# am instrument can return shell exit status 0 even when tests fail.
if ! grep -Eq '^OK \(104 tests\)' "$result" || grep -Eq 'FAILURES|INSTRUMENTATION_FAILED|Process crashed' "$result"; then
    echo "Runtime instrumentation did not pass; no screenshot is accepted." >&2
    exit 1
fi
require_owned_device
"$adb" -s "$ANDROID_SERIAL" exec-out run-as com.okvideomac.dexbridge.compatfixture \
    cat files/structured-dialog.png > "${OKVIDEO_RUNTIME_SCREENSHOT:-/tmp/okvideo-fongmi-runtime-dialog.png}"
