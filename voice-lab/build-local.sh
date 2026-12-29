#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
: "${ANDROID_HOME:?Set ANDROID_HOME to an installed SDK}"
: "${VOICE_LAB_KEYSTORE:?Set VOICE_LAB_KEYSTORE to a local test-only keystore}"
SDK="$ANDROID_HOME/platforms/android-35/android.jar"
TOOLS="$ANDROID_HOME/build-tools/35.0.0"
OUT="${VOICE_LAB_OUT:-/tmp/voice-lab-build}"
mkdir -p "$OUT/classes" "$OUT/dex"
java -m jdk.compiler/com.sun.tools.javac.Main -source 17 -target 17 -encoding UTF-8 -classpath "$SDK" -d "$OUT/classes" app/src/main/java/com/olega20/leruavoicelab/*.java
"$TOOLS/d8" --lib "$SDK" --min-api 26 --output "$OUT/dex" $(find "$OUT/classes" -name '*.class')
"$TOOLS/aapt2" link -I "$SDK" --manifest app/src/main/AndroidManifest.xml --min-sdk-version 26 --target-sdk-version 34 --version-code 3 --version-name 0.3-test -o "$OUT/unsigned.apk"
(cd "$OUT/dex" && zip -q -j "$OUT/unsigned.apk" classes.dex)
"$TOOLS/zipalign" -f 4 "$OUT/unsigned.apk" "$OUT/aligned.apk"
"$TOOLS/apksigner" sign --ks "$VOICE_LAB_KEYSTORE" --ks-key-alias voice-lab --ks-pass pass:android --key-pass pass:android --out "$OUT/Lerua-Voice-Lab-3.apk" "$OUT/aligned.apk"
"$TOOLS/apksigner" verify --print-certs "$OUT/Lerua-Voice-Lab-3.apk"
"$TOOLS/aapt" dump badging "$OUT/Lerua-Voice-Lab-3.apk" | head -1
(cd "$OUT" && sha256sum Lerua-Voice-Lab-3.apk > Lerua-Voice-Lab-3.apk.sha256)
