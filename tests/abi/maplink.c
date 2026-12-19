// SPDX-License-Identifier: GPL-3.0-or-later

// Once dyld closes the linking window, XNU refuses the pager even before copying
// the regions. The syscalls and DYLD_VM_END_MWL come from the macOS SDK's
// sys/syscall.h and mach/dyld_pager.h (the latter is absent from the iOS SDK).
#include <errno.h>
#include <stdint.h>

#include "abi.h"

extern int __shared_region_check_np(uint64_t*);
extern int __map_with_linking_np(const void*, uint32_t, const void*, uint32_t);

int main(void) {
  int r = __shared_region_check_np((uint64_t*)-1);
  REC("end linking", "r=%d errno=%d", r, r ? errno : 0);
  char blob[4096] = {0};
  r = __map_with_linking_np(NULL, 1, blob, sizeof blob);
  REC("after end", "r=%d errno=%d", r, r ? errno : 0);
  r = __map_with_linking_np(NULL, 0, NULL, 0);
  REC("no regions", "r=%d errno=%d", r, r ? errno : 0);
  ABI_END();
  return 0;
}
