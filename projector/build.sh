#!/bin/bash
# Builds Castaway.apk with Google's Android tools (build tools 36 or newer). Needs ANDROID_HOME and Java 11
# or newer. Commit the result: the Mac app's build copies it.
set -euo pipefail
cd "$(dirname "$0")"
SDK=${ANDROID_HOME:?Install the Android SDK and set ANDROID_HOME}
newest() { ls -d "$SDK/$1"/* | grep -E '/(android-)?[0-9.]+$' | sort -t- -k2 -V | tail -1; }
TOOLS=$(newest build-tools); JAR=$(newest platforms)/android.jar
VERSION=2 # raise with every change, or the projector will not install over the old one
rm -rf build; mkdir -p build/classes build/gen
"$TOOLS/aapt2" compile --dir res -o build/res.zip
"$TOOLS/aapt2" link -I "$JAR" --manifest AndroidManifest.xml --min-sdk-version 23 --target-sdk-version 34 \
  --version-code "$VERSION" --version-name "0.$VERSION" --java build/gen -o build/raw.apk build/res.zip
javac -nowarn --release 11 -classpath "$JAR" -d build/classes src/com/dchen/castaway/*.java build/gen/com/dchen/castaway/R.java
"$TOOLS/d8" --release --min-api 23 --lib "$JAR" --output build $(find build/classes -name '*.class')
(cd build && zip -qX raw.apk classes.dex)
"$TOOLS/zipalign" -f 4 build/raw.apk build/Castaway.apk
# Android only updates an app signed with the same key, so every build uses this one.
"$TOOLS/apksigner" sign --ks signing.keystore --ks-pass pass:android build/Castaway.apk
cp build/Castaway.apk Castaway.apk
ls -lh Castaway.apk
