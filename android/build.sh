#!/bin/sh
# Builds the APK with Ubuntu's packages:
#   apt-get install android-sdk-platform-23 aapt apksigner zipalign dalvik-exchange libjsch-java
# KEYSTORE and KEYSTORE_PASS choose the signing key. Updates must be signed with the same one.
set -e
cd "$(dirname "$0")"
SDK=/usr/lib/android-sdk/platforms/android-23/android.jar
JSCH=/usr/share/java/jsch.jar
OUT=build
rm -rf $OUT && mkdir -p $OUT/classes
mkdir -p $OUT/gen
aapt package -f -m -J $OUT/gen -M AndroidManifest.xml -S res -I $SDK
javac -nowarn -encoding UTF-8 -source 8 -target 8 -bootclasspath $SDK -classpath $JSCH -d $OUT/classes src/local/tvsideload/*.java $(find $OUT/gen -name R.java)
dalvik-exchange --dex --min-sdk-version=23 --output=$OUT/classes.dex $OUT/classes $JSCH
aapt package -f -M AndroidManifest.xml -S res -I $SDK -F $OUT/unaligned.apk
(cd $OUT && aapt add unaligned.apk classes.dex >/dev/null)
zipalign -f -p 4 $OUT/unaligned.apk $OUT/aligned.apk
apksigner sign --ks "$KEYSTORE" --ks-pass env:KEYSTORE_PASS --out $OUT/TVSideload.apk $OUT/aligned.apk
apksigner verify $OUT/TVSideload.apk
