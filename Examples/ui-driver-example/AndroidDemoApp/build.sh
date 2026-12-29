#!/bin/sh
# Builds DemoApp.apk with the Android SDK's command-line tools (no Gradle, no
# network): aapt2 for resources, javac + d8 for code, apksigner with a local
# debug key. The APK is debuggable, so a debugger can attach over JDWP.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -z "$sdk" ]; then
  # Where Android Studio installs it on macOS, then on Linux.
  sdk="$HOME/Library/Android/sdk"
  [ -d "$sdk" ] || sdk="$HOME/Android/Sdk"
fi
if [ ! -d "$sdk/build-tools" ]; then
  echo "No Android SDK with build-tools at $sdk. Install one, or set ANDROID_HOME." >&2
  exit 1
fi
tools="$sdk/build-tools/$(ls "$sdk/build-tools" | grep -E '^[0-9.]+$' | sort -V | tail -1)"
platform="$sdk/platforms/$(ls "$sdk/platforms" | grep -E '^android-[0-9]+$' | sort -V | tail -1)/android.jar"
out="${1:-$here/../.build/android}"
rm -rf "$out" && mkdir -p "$out/compiled" "$out/gen" "$out/classes" "$out/dex"

"$tools/aapt2" compile --dir "$here/res" -o "$out/compiled"
"$tools/aapt2" link -o "$out/unsigned.apk" -I "$platform" --manifest "$here/AndroidManifest.xml" \
  --java "$out/gen" --debug-mode "$out"/compiled/*.flat
# UIDriver's idle beacon, which the app links like any app that uses it.
beacon="$here/../../../Sources/UIDriverApp/Android/src"
javac -nowarn --release 11 -classpath "$platform" -d "$out/classes" \
  $(find "$here/src" "$beacon" "$out/gen" -name '*.java')
"$tools/d8" --lib "$platform" --min-api 26 --output "$out/dex" $(find "$out/classes" -name '*.class')
(cd "$out/dex" && zip -q "$out/unsigned.apk" classes.dex)
"$tools/zipalign" -f 4 "$out/unsigned.apk" "$out/aligned.apk"

keystore="$out/../android-debug.keystore"
if [ ! -f "$keystore" ]; then
  keytool -genkeypair -keystore "$keystore" -storepass android -keypass android -alias debug \
    -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=UIDriver Debug" >/dev/null 2>&1
fi
"$tools/apksigner" sign --ks "$keystore" --ks-pass pass:android --out "$out/DemoApp.apk" "$out/aligned.apk"
echo "$out/DemoApp.apk"
