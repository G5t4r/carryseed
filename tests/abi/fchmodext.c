// SPDX-License-Identifier: GPL-3.0-or-later

// fchmod_extended (macOS sys/syscall.h) with no ACL. In sys/kauth.h,
// KAUTH_UID_NONE and KAUTH_GID_NONE are -101, KAUTH_FILESEC_NONE is NULL.
#include <errno.h>
#include <stdlib.h>
#include <sys/stat.h>

#include "abi.h"

extern int __fchmod_extended(int, uid_t, gid_t, int, void*);

static void change(const char* key, int fd, int mode, void* filesec) {
  int r = __fchmod_extended(fd, -101, -101, mode, filesec);
  int e = r ? errno : 0;
  struct stat st = {0};
  if (fstat(fd, &st) != 0) return;
  REC(key, "r=%d errno=%d mode=%04o", r, e, st.st_mode & 07777);
}

int main(void) {
  const char* tmp = getenv("TMPDIR");
  char path[1024];
  snprintf(path, sizeof path, "%s/abi-fchmodext.XXXXXX", tmp && *tmp ? tmp : "/tmp");
  int fd = mkstemp(path);
  if (fd < 0) return 1;
  unlink(path);
  change("set", fd, 0640, NULL);
  change("keep", fd, -1, NULL);
  change("bad filesec", fd, 0600, (void*)2);
  // sys/kauth.h: magic, two GUIDs, KAUTH_FILESEC_NOACL and ACL flags.
  unsigned filesec[11] = {0x012cc16d, [9] = (unsigned)-1};
  change("no ACL", fd, 0604, filesec);
  int r = __fchmod_extended(-1, -101, -101, 0600, NULL);
  REC("bad fd", "r=%d errno=%d", r, r ? errno : 0);
  close(fd);
  ABI_END();
  return 0;
}
