// SPDX-License-Identifier: GPL-3.0-or-later

// posix_spawn with POSIX credentials: root starts a child as another user with
// posix_spawnattr_set_uid_np and posix_spawnattr_set_gid_np (libsyscall's spawn interface;
// not in the SDK's headers, declared here), the way a root daemon starts a worker as mobile.
// The child has to see the ids, and so does proc_pidinfo(PROC_PIDTBSDINFO) asked about it,
// which is how such a daemon checks that the worker did drop them. Anyone but root gets EPERM.
#include <errno.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char** environ;
extern int posix_spawnattr_set_uid_np(const posix_spawnattr_t*, uid_t);
extern int posix_spawnattr_set_gid_np(const posix_spawnattr_t*, gid_t);
extern int proc_pidinfo(int pid, int flavor, uint64_t arg, void* buffer, int size);

enum { kUser = 501 };

static int child(void) {
  printf("child: uid %u euid %u gid %u egid %u\n", getuid(), geteuid(), getgid(), getegid());
  int ok = getuid() == kUser && geteuid() == kUser && getgid() == kUser && getegid() == kUser;
  sleep(1);  // long enough for the parent to ask about this process
  return ok ? 0 : 1;
}

int main(int argc, char** argv) {
  setvbuf(stdout, NULL, _IONBF, 0);
  if (argc > 1 && !strcmp(argv[1], "child")) return child();

  posix_spawnattr_t attr;
  posix_spawnattr_init(&attr);
  if (posix_spawnattr_set_uid_np(&attr, kUser) || posix_spawnattr_set_gid_np(&attr, kUser)) {
    printf("the attributes could not be set\n");
    return 1;
  }
  pid_t pid = 0;
  char* cargv[] = {argv[0], "child", NULL};
  int r = posix_spawn(&pid, argv[0], NULL, &attr, cargv, environ);
  if (geteuid() != 0) {
    printf("parent: not root, posix_spawn gave %d\n", r);
    if (r != EPERM) return 1;
    printf("done\n");
    return 0;
  }
  if (r != 0) {
    printf("parent: posix_spawn failed: %d\n", r);
    return 1;
  }
  usleep(300000);
  // struct proc_bsdinfo: 136 bytes; uid, gid, ruid, rgid, svuid, svgid from offset 20.
  uint8_t info[136] = {0};
  int n = proc_pidinfo(pid, 3 /* PROC_PIDTBSDINFO */, 0, info, sizeof info);
  uint32_t ids[6] = {0};
  memcpy(ids, info + 20, sizeof ids);
  printf("parent: proc_pidinfo %d: uid %u gid %u ruid %u rgid %u svuid %u svgid %u\n", n, ids[0], ids[1], ids[2],
         ids[3], ids[4], ids[5]);
  int seen = n == (int)sizeof info;
  for (int i = 0; i < 6; i++) seen = seen && ids[i] == kUser;
  int status = 0;
  pid_t w = waitpid(pid, &status, 0);
  printf("parent: waitpid %d exited %d status %d\n", w, WIFEXITED(status), WEXITSTATUS(status));
  if (!seen || w != pid || !WIFEXITED(status) || WEXITSTATUS(status) != 0) return 1;
  if (getuid() != 0 || geteuid() != 0) return 1;  // the parent keeps its own
  printf("done\n");
  return 0;
}
