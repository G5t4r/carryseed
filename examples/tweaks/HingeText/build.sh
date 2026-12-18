#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds HingeText.dylib for iOS (arm64e and arm64) with Xcode's iOS SDK, signed ad hoc.
set -e
cd "$(dirname "$0")"
xcrun --sdk iphoneos clang -arch arm64e -arch arm64 -miphoneos-version-min=27.1 \
  -dynamiclib -fobjc-arc -framework UIKit -framework Foundation -o HingeText.dylib HingeText.m
codesign -f -s - HingeText.dylib
echo "Built HingeText.dylib. Install it: carryseed tweak install file=$PWD/HingeText.dylib"
