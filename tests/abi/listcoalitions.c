// SPDX-License-Identifier: GPL-3.0-or-later

// XNU sys/proc_info_private.h: LISTCOALITIONS (11), all (1) or one type (2).
// Record byte counts only for bounded reads, never the number or ids of coalitions.
#include <errno.h>
#include <stdint.h>

#include "abi.h"

extern int __proc_info(int, int, int, uint64_t, void*, int);

static void one(const char* key, int type) {
  struct { uint64_t id; uint32_t type, tasks; } info = {0};
  int r = __proc_info(11, 2, type, 0, &info, sizeof info);
  REC(key, "r=%d errno=%d type=%u", r, r < 0 ? errno : 0, info.type);
}

int main(void) {
  int r = __proc_info(11, 1, 0, 0, NULL, 0);
  REC("size", "positive=%d whole records=%d errno=%d", r > 0, r % 16 == 0, r < 0 ? errno : 0);
  uint64_t id;
  r = __proc_info(11, 1, 0, 0, &id, sizeof id);
  REC("partial", "r=%d errno=%d", r, r < 0 ? errno : 0);
  one("resource", 0);
  one("jetsam", 1);
  r = __proc_info(11, 0, 0, 0, NULL, 0);
  REC("bad selector", "r=%d errno=%d", r, r < 0 ? errno : 0);
  ABI_END();
  return 0;
}
