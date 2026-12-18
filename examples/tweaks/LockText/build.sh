#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds LockText.dylib for iOS (arm64e and arm64) with Xcode's iOS SDK, signed ad hoc.
set -e
cd "$(dirname "$0")"
xcrun --sdk iphoneos clang -arch arm64e -arch arm64 -miphoneos-version-min=15.0 \
  -dynamiclib -fobjc-arc -framework UIKit -framework Foundation -o LockText.dylib LockText.m
codesign -f -s - LockText.dylib
echo "Built LockText.dylib. Install it: carryseed tweak install file=$PWD/LockText.dylib"
