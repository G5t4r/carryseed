#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds guest/extprobe (an app with a WidgetKit extension) into
# build/extprobe/CarryseedExtProbe.ipa, ad-hoc signed with guest/extprobe/entitlements.plist.
set -eu
cd "$(dirname "$0")/.."
src=guest/extprobe
O=build/extprobe
app="$O/Payload/ExtProbe.app"
appex="$app/PlugIns/ProbeWidget.appex"
rm -rf "$O/Payload"
mkdir -p "$appex"
cp "$src/Info.plist" "$app/Info.plist"
cp "$src/Widget-Info.plist" "$appex/Info.plist"
xcrun -sdk iphoneos clang -arch arm64 -miphoneos-version-min=17.0 -O1 -Wall -fobjc-arc \
  -framework Foundation -framework UIKit -framework Security "$src/app.m" -o "$app/ExtProbe"
# Entered at NSExtensionMain, as Xcode links app extensions.
xcrun -sdk iphoneos swiftc -target arm64-apple-ios17.0 -parse-as-library -application-extension -O \
  -Xlinker -e -Xlinker _NSExtensionMain -framework Foundation \
  "$src/widget.swift" -o "$appex/ProbeWidget"
ents=$(mktemp)
for b in "$appex:dev.carryseed.extprobe.widget" "$app:dev.carryseed.extprobe"; do
  dir=${b%%:*}
  id=${b#*:}
  # application-identifier: TEAM.BUNDLE_ID, as a development signature has it.
  sed "s#<dict>#<dict>\n\t<key>application-identifier</key>\n\t<string>PROBETEAM1.$id</string>#" \
    "$src/entitlements.plist" > "$ents"
  codesign -f -s - --entitlements "$ents" "$dir"
done
rm -f "$ents"
(cd "$O" && rm -f CarryseedExtProbe.ipa && zip -qrX CarryseedExtProbe.ipa Payload)
ls -l "$O/CarryseedExtProbe.ipa"
