#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
O=build/hello
app="$O/Payload/Hello.app"
rm -rf "$app"
mkdir -p "$app"
cp guest/hello/Info.plist "$app/"
xcrun -sdk iphoneos clang -arch arm64 -miphoneos-version-min=15.0 -O1 -Wall -fobjc-arc \
  -framework Foundation -framework UIKit guest/hello/main.m -o "$app/Hello"
codesign -f -s - "$app"
(cd "$O" && rm -f CarryseedHello.ipa && zip -qrX CarryseedHello.ipa Payload/Hello.app)
ls -l "$O/CarryseedHello.ipa"
