#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds Crease.dylib for iOS (arm64e and arm64) with Xcode's iOS SDK, signed ad hoc.
set -e
cd "$(dirname "$0")"
xcrun --sdk iphoneos clang -arch arm64e -arch arm64 -miphoneos-version-min=27.1 \
  -dynamiclib -fobjc-arc -framework UIKit -framework Foundation -framework CoreGraphics -o Crease.dylib Crease.m
codesign -f -s - Crease.dylib
echo "Built Crease.dylib. Install it: carryseed tweak install file=$PWD/Crease.dylib"
