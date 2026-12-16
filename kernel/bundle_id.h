// SPDX-License-Identifier: GPL-3.0-or-later
// The CFBundleIdentifier of a bundle's Info.plist, binary ("bplist00") or XML, read without
// CoreFoundation: ikernel matches the apps the user picked for tweaks (roothide) by it.
#pragma once
#include <cstddef>

namespace idroid::bundle {

// Reads the top-level string `key` of the property list in `data` into out (NUL-terminated).
// Only ASCII strings are given back. False when there is no such ASCII string.
bool plist_string(const unsigned char* data, size_t len, const char* key, char* out, size_t out_len);

// The CFBundleIdentifier of the bundle that holds the executable at host path `exe` (an
// "X.app/X" or "Y.appex/Y" directly inside its bundle), from its Info.plist.
bool executable_bundle_id(const char* exe, char* out, size_t out_len);

}  // namespace idroid::bundle
