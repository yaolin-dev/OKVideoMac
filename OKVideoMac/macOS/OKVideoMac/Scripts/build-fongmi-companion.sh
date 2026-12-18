#!/bin/zsh
set -euo pipefail

# Build the generic adapter; upstream APKs and provider JARs are not bundled.

SCRIPT_DIR=${0:A:h}
REPOSITORY_ROOT=${SCRIPT_DIR:h:h:h}
HELPER_DIR="$REPOSITORY_ROOT/Helpers/AndroidDexBridge"
SOURCE="$REPOSITORY_ROOT/Helpers/FongMiCompanion/src/com/github/catvod/spider/OKVideoRuntime.java"
OUTPUT="${1:-$SCRIPT_DIR/../Vendor/Build/FongMiCompanion/adapter.jar}"

if [[ -n "${ANDROID_HOME:-}" ]]; then
    RESOLVED_ANDROID_SDK="$ANDROID_HOME"
elif [[ -n "${ANDROID_SDK_ROOT:-}" ]]; then
    RESOLVED_ANDROID_SDK="$ANDROID_SDK_ROOT"
else
    print -u2 "Set ANDROID_HOME to the explicit FongMi adapter SDK."
    exit 1
fi

[[ -f "$SOURCE" ]] || {
    print -u2 "FongMi adapter source is missing: $SOURCE"
    exit 1
}
[[ -x "$RESOLVED_ANDROID_SDK/platform-tools/adb" ]] || {
    print -u2 "FongMi adapter SDK is incomplete: $RESOLVED_ANDROID_SDK"
    exit 1
}

if [[ -z "${JAVA_HOME:-}" ]]; then
    print -u2 "Set JAVA_HOME to the explicit FongMi adapter JDK."
    exit 1
fi
JAVAC="$JAVA_HOME/bin/javac"
[[ -x "$JAVAC" ]] || {
    print -u2 "FongMi adapter javac is missing: $JAVAC"
    exit 1
}

ANDROID_JAR="$RESOLVED_ANDROID_SDK/platforms/android-35/android.jar"
[[ -f "$ANDROID_JAR" ]] || {
    print -u2 "Android 35 compile platform is required: $ANDROID_JAR"
    exit 1
}

CATVOD_CLASSES="$HELPER_DIR/catvod/build/intermediates/compile_library_classes_jar/release/bundleLibCompileToJarRelease/classes.jar"
if [[ ! -f "$CATVOD_CLASSES" ]]; then
    (
        cd "$HELPER_DIR"
        ./gradlew --no-daemon :catvod:bundleReleaseAar
    )
fi
[[ -f "$CATVOD_CLASSES" ]] || {
    print -u2 "CatVod compile classes were not produced."
    exit 1
}

D8=""
while IFS= read -r candidate; do
    [[ -x "$candidate" ]] || continue
    D8="$candidate"
done < <(find "$RESOLVED_ANDROID_SDK/build-tools" -mindepth 2 -maxdepth 2 \
    -path '*/d8' -type f 2>/dev/null | sort -V)
[[ -x "$D8" ]] || {
    print -u2 "Android build-tools d8 is required."
    exit 1
}

WORKSPACE="$(mktemp -d "${TMPDIR:-/tmp}/okvideo-fongmi-adapter.XXXXXX")"
trap '/bin/rm -rf "$WORKSPACE"' EXIT
CLASSES="$WORKSPACE/classes"
/bin/mkdir -p "$CLASSES" "${OUTPUT:h}"

"$JAVAC" --release 8 \
    -classpath "$ANDROID_JAR:$CATVOD_CLASSES" \
    -d "$CLASSES" \
    "$SOURCE" "${SOURCE:h}/OKVideoText.java"

"$D8" --release \
    --lib "$ANDROID_JAR" \
    --classpath "$CATVOD_CLASSES" \
    --output "$OUTPUT" \
    "$CLASSES"/com/github/catvod/spider/*.class

[[ -s "$OUTPUT" ]] || {
    print -u2 "FongMi adapter DEX JAR was not produced."
    exit 1
}
/usr/bin/shasum -a 256 "$OUTPUT" | /usr/bin/awk '{print $1}' > "${OUTPUT:r}.sha256"
/usr/bin/shasum -a 256 "$OUTPUT"
