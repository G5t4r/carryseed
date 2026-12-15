#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later

# Symbolizes guest addresses against the firmware's shared cache: scripts/sym.sh ADDR...
# With the cache's .symbols file and ipsw, names come from its local symbols; without them (fwprep
# leaves .symbols out), scripts/cache-sym.py names the nearest symbol it finds.
D="$(dirname "$0")"
C="$D/../work/fw/24B156-iPhone14,7/24B156__iPhone14,7/dyld_shared_cache_arm64e"
if [ -f "$C.symbols" ] && command -v ipsw >/dev/null; then
  for a in "$@"; do printf '%s ' "$a"; ipsw dyld a2s "$C" "$a" 2>/dev/null | tail -1; done
else
  python3 -I "$D/cache-sym.py" "$@"
fi
