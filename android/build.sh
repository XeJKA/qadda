#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="$SCRIPT_DIR/build"
OUTPUT_APK="${OUTPUT_APK:-$PROJECT_ROOT/qadda.apk}"

ANDROID_HOME="${ANDROID_HOME:-/opt/android-sdk}"
BUILD_TOOLS_VERSION="${BUILD_TOOLS_VERSION:-35.0.0}"
PLATFORM_VERSION="${PLATFORM_VERSION:-android-35}"

BUILD_TOOLS="$ANDROID_HOME/build-tools/$BUILD_TOOLS_VERSION"
ANDROID_JAR="$ANDROID_HOME/platforms/$PLATFORM_VERSION/android.jar"

AAPT2="$BUILD_TOOLS/aapt2"
D8="$BUILD_TOOLS/d8"
ZIPALIGN="$BUILD_TOOLS/zipalign"
APKSIGNER="$BUILD_TOOLS/apksigner"

KEYSTORE_PATH="${KEYSTORE_PATH:-$SCRIPT_DIR/qadda-release.jks}"
KEYSTORE_PASS="${KEYSTORE_PASS:-qadda123456}"
KEY_ALIAS="${KEY_ALIAS:-qadda}"
KEY_PASS="${KEY_PASS:-qadda123456}"

for tool in "$AAPT2" "$D8" "$ZIPALIGN" "$APKSIGNER"; do
    if [[ ! -x "$tool" ]]; then
        echo "Error: Required tool not found: $tool" >&2
        exit 1
    fi
done

if [[ ! -f "$ANDROID_JAR" ]]; then
    echo "Error: Android platform jar not found: $ANDROID_JAR" >&2
    exit 1
fi

if [[ ! -f "$PROJECT_ROOT/index.html" ]]; then
    echo "Error: index.html not found at $PROJECT_ROOT/index.html" >&2
    exit 1
fi

echo "==> Cleaning build directory"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR/assets" "$BUILD_DIR/gen" "$BUILD_DIR/classes" "$BUILD_DIR/dex"

echo "==> Copying index.html as-is into assets/"
cp "$PROJECT_ROOT/index.html" "$BUILD_DIR/assets/index.html"

echo "==> Compiling resources (aapt2)"
"$AAPT2" compile --dir "$SCRIPT_DIR/res" -o "$BUILD_DIR/res.zip"

echo "==> Linking resources & assets (aapt2)"
"$AAPT2" link \
    -o "$BUILD_DIR/unaligned.apk" \
    -I "$ANDROID_JAR" \
    --manifest "$SCRIPT_DIR/AndroidManifest.xml" \
    -A "$BUILD_DIR/assets" \
    --java "$BUILD_DIR/gen" \
    --auto-add-overlay \
    "$BUILD_DIR/res.zip"

echo "==> Compiling Java sources (javac)"
mapfile -t JAVA_FILES < <(find "$SCRIPT_DIR/src" "$BUILD_DIR/gen" -name "*.java" | sort)
javac \
    --release 11 \
    -encoding UTF-8 \
    -classpath "$ANDROID_JAR" \
    -d "$BUILD_DIR/classes" \
    "${JAVA_FILES[@]}"

echo "==> Converting bytecode to DEX (d8)"
mapfile -t CLASS_FILES < <(find "$BUILD_DIR/classes" -name "*.class" | sort)
"$D8" \
    --min-api 24 \
    --lib "$ANDROID_JAR" \
    --output "$BUILD_DIR/dex" \
    "${CLASS_FILES[@]}"

echo "==> Adding classes.dex to APK"
python3 - "$BUILD_DIR/unaligned.apk" "$BUILD_DIR/dex/classes.dex" <<'PY'
import sys, zipfile
apk_path, dex_path = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(apk_path, "a", compression=zipfile.ZIP_DEFLATED) as zf:
    zf.write(dex_path, "classes.dex")
PY

echo "==> Aligning APK (zipalign)"
"$ZIPALIGN" -f -p 4 "$BUILD_DIR/unaligned.apk" "$BUILD_DIR/aligned.apk"

if [[ ! -f "$KEYSTORE_PATH" ]]; then
    echo "==> Generating local signing keystore: $KEYSTORE_PATH"
    keytool -genkeypair -v \
        -keystore "$KEYSTORE_PATH" \
        -alias "$KEY_ALIAS" \
        -keyalg RSA \
        -keysize 2048 \
        -validity 10000 \
        -storepass "$KEYSTORE_PASS" \
        -keypass "$KEY_PASS" \
        -dname "CN=Qadda, OU=App, O=XeJKA, L=Unknown, S=Unknown, C=MA" >/dev/null 2>&1
fi

echo "==> Signing APK (apksigner)"
"$APKSIGNER" sign \
    --ks "$KEYSTORE_PATH" \
    --ks-key-alias "$KEY_ALIAS" \
    --ks-pass "pass:$KEYSTORE_PASS" \
    --key-pass "pass:$KEY_PASS" \
    --v1-signing-enabled true \
    --v2-signing-enabled true \
    --v3-signing-enabled true \
    --out "$OUTPUT_APK" \
    "$BUILD_DIR/aligned.apk"

rm -f "${OUTPUT_APK}.idsig"

echo "==> Built APK: $OUTPUT_APK ($(du -h "$OUTPUT_APK" | cut -f1))"
