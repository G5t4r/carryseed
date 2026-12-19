// SPDX-License-Identifier: GPL-3.0-or-later

// F_GETLKPID (SDK sys/fcntl.h), F_OFD_GETLKPID and F_RECYCLE (XNU
// sys/fcntl_private.h). A process lock conflicts with an OFD query even
// in the same process. Record only the relation to the requested owner.
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>

#include "abi.h"

#define F_OFD_GETLKPID 94
#define F_RECYCLE 84

static void query(const char* key, int fd, int cmd, pid_t pid) {
  struct flock f = {.l_type = F_WRLCK, .l_pid = pid};
  int r = fcntl(fd, cmd, &f);
  REC(key, "r=%d errno=%d type=%d same pid=%d", r, r ? errno : 0, f.l_type, f.l_pid == pid);
}

int main(void) {
  const char* tmp = getenv("TMPDIR");
  char path[1024];
  snprintf(path, sizeof path, "%s/abi-fcntlpid.XXXXXX", tmp && *tmp ? tmp : "/tmp");
  int fd = mkstemp(path);
  if (fd < 0) return 1;
  unlink(path);
  query("unlocked", fd, F_GETLKPID, getpid());
  struct flock lock = {.l_type = F_WRLCK};
  int r = fcntl(fd, F_SETLK, &lock);
  REC("lock", "r=%d errno=%d", r, r ? errno : 0);
  query("own lock", fd, F_GETLKPID, getpid());
  query("ofd match", fd, F_OFD_GETLKPID, getpid());
  query("ofd mismatch", fd, F_OFD_GETLKPID, 0);
  query("ofd any", fd, F_OFD_GETLKPID, -1);
  lock.l_type = F_UNLCK;
  if (fcntl(fd, F_SETLK, &lock) < 0) return 1;
  // sys/fcntl.h: a flock owner is anonymous and matches every pid.
  r = flock(fd, LOCK_EX | LOCK_NB);
  REC("flock", "r=%d errno=%d", r, r ? errno : 0);
  query("flock conflict", fd, F_GETLKPID, 0);
  query("ofd flock conflict", fd, F_OFD_GETLKPID, 0);
  r = fcntl(fd, F_RECYCLE, 0);
  REC("recycle", "r=%d errno=%d", r, r ? errno : 0);
  close(fd);
  r = fcntl(-1, F_RECYCLE, 0);
  REC("bad fd", "r=%d errno=%d", r, r ? errno : 0);
  ABI_END();
  return 0;
}
