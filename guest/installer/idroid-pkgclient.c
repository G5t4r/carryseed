// SPDX-License-Identifier: GPL-3.0-or-later

// Caller-authenticated client helper staged as Sileo.app/giveMeRoot and as the
// direct Sileo reboot/respring helpers (usr/bin/{sbreload,ldrestart,launchctl} and
// sbin/reboot in the packages' root: /var/jb, or roothide's jbroot).
//
// When invoked by Sileo.app/Sileo, forwards the request over /private/var/idroid/pkgd.sock
// to root idroid-installd (which independently verifies peer + parent via LOCAL_PEERPID).
// When one of the reboot helpers is invoked by a root process (e.g. a dpkg postinst
// running under idroid-installd), it performs the userspace restart directly.
//
// As launchctl it keeps only the restarts ("reboot", and "kickstart"/"stop" of SpringBoard):
// nothing here can start those processes again after launchd's own restart of them. Every
// other command (bootstrap, bootout, load, print, ...) goes to the real launchctl that
// fwprep put beside the packages (usr/libexec/idroid/launchctl), for whoever asks: launchd
// decides what the caller may do. Without that program the command does nothing.
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

extern int proc_pidpath(int pid, void *buffer, uint32_t buffersize);
extern int proc_listpids(uint32_t type, uint32_t typeinfo, void *buffer, int buffersize);

static const char kPkgSock[] = "/private/var/idroid/pkgd.sock";
static const uint32_t kPkgMagic = 0x4944504Bu;  // "IDPK"
static const uint32_t kMaxArgs = 256u;
static const uint32_t kMaxArgLen = 16384u;

static int write_all(int fd, const void *buf, size_t len) {
  const uint8_t *p = (const uint8_t *)buf;
  while (len > 0) {
    ssize_t n = write(fd, p, len);
    if (n < 0) {
      if (errno == EINTR) continue;
      return -1;
    }
    p += (size_t)n;
    len -= (size_t)n;
  }
  return 0;
}

static int read_all(int fd, void *buf, size_t len) {
  uint8_t *p = (uint8_t *)buf;
  while (len > 0) {
    ssize_t n = read(fd, p, len);
    if (n < 0) {
      if (errno == EINTR) continue;
      return -1;
    }
    if (n == 0) return -1;
    p += (size_t)n;
    len -= (size_t)n;
  }
  return 0;
}

// The length of the packages' root that real path p starts with: rootless's /private/var/jb,
// or roothide's jbroot (/private/var/containers/Bundle/Application/.jbroot-<16 hex digits>);
// 0 for neither. (idroid-installd checks the name fully before it trusts a caller.)
static size_t packages_root_len(const char *p) {
  static const char kJb[] = "/private/var/jb";
  static const char kJbroot[] = "/private/var/containers/Bundle/Application/.jbroot-";
  if (strncmp(p, kJb, sizeof(kJb) - 1) == 0 && p[sizeof(kJb) - 1] == '/') return sizeof(kJb) - 1;
  size_t n = sizeof(kJbroot) - 1;
  if (strncmp(p, kJbroot, n) != 0) return 0;
  for (size_t i = 0; i < 16; ++i) {
    char c = p[n + i];
    if (!((c >= '0' && c <= '9') || (c >= 'A' && c <= 'F'))) return 0;
  }
  return p[n + 16] == '/' ? n + 16 : 0;
}

static int is_sileo_app_parent(const char *parent_real) {
  static const char kContainerPrefix[] = "/private/var/containers/Bundle/Application/";
  static const char kSileoSuffix[] = "/Sileo.app/Sileo";
  size_t len = strlen(parent_real);
  size_t slen = sizeof(kSileoSuffix) - 1;
  if (len <= slen || strcmp(parent_real + len - slen, kSileoSuffix) != 0) return 0;
  size_t root = packages_root_len(parent_real);
  if (root && strncmp(parent_real + root, "/Applications/", 14) == 0) return 1;
  return strncmp(parent_real, kContainerPrefix, sizeof(kContainerPrefix) - 1) == 0;
}

static int is_direct_reboot_helper(const char *self_real) {
  size_t root = packages_root_len(self_real);
  if (!root) return 0;
  const char *rel = self_real + root;
  return strcmp(rel, "/usr/bin/sbreload") == 0 || strcmp(rel, "/usr/bin/ldrestart") == 0 ||
         strcmp(rel, "/usr/bin/launchctl") == 0 || strcmp(rel, "/sbin/reboot") == 0;
}

// launchctl commands that restart the user interface, which this helper answers itself.
static int launchctl_is_restart(int argc, char **argv) {
  if (argc >= 2 && strcmp(argv[1], "reboot") == 0) return 1;
  if (argc >= 3 && (strcmp(argv[1], "kickstart") == 0 || strcmp(argv[1], "stop") == 0)) {
    for (int i = 2; i < argc; ++i)
      if (strcasestr(argv[i], "SpringBoard") != NULL) return 1;
  }
  return 0;
}

// Runs the real launchctl with this command when self is the packages' usr/bin/launchctl and
// the command is not a restart. Returns only when it did not (not launchctl, a restart, or
// no real program: have_real tells which).
static void exec_real_launchctl(int argc, char **argv, int *have_real) {
  *have_real = 0;
  char self_raw[PATH_MAX], self_real[PATH_MAX];
  uint32_t sz = (uint32_t)sizeof self_raw;
  if (_NSGetExecutablePath(self_raw, &sz) != 0 || !realpath(self_raw, self_real)) return;
  size_t root = packages_root_len(self_real);
  if (!root || strcmp(self_real + root, "/usr/bin/launchctl") != 0) return;
  if (launchctl_is_restart(argc, argv)) return;
  char real[PATH_MAX];
  if (snprintf(real, sizeof real, "%.*s/usr/libexec/idroid/launchctl", (int)root, self_real) >= (int)sizeof real)
    return;
  if (access(real, X_OK) != 0) return;
  *have_real = 1;
  execv(real, argv);
}

static void kill_userspace_as_root(void) {
  int bytes = proc_listpids(1 /* PROC_ALL_PIDS */, 0, NULL, 0);
  if (bytes <= 0) return;
  size_t count = (size_t)bytes / sizeof(int32_t) + 32;
  int32_t *pids = (int32_t *)calloc(count, sizeof(int32_t));
  if (!pids) return;
  int got = proc_listpids(1, 0, pids, (int)(count * sizeof(int32_t)));
  size_t n = got > 0 ? (size_t)got / sizeof(int32_t) : 0;
  static const char *const kTargets[] = {
      "/Applications/Preferences.app/Preferences",
      "/System/Library/CoreServices/SpringBoard.app/SpringBoard",
      "Sileo",
  };
  for (size_t t = 0; t < 3; ++t) {
    for (size_t i = 0; i < n; ++i) {
      if (pids[i] <= 1) continue;
      char p[4096];
      if (proc_pidpath(pids[i], p, (uint32_t)sizeof p) > 0) {
        if (strcmp(p, kTargets[t]) == 0 ||
            (strcmp(kTargets[t], "Sileo") == 0 && strstr(p, "/Sileo.app/Sileo") != NULL)) {
          kill(pids[i], SIGKILL);
        }
      }
    }
  }
  free(pids);
}

static int run_direct_reboot_as_root(const char *self_real, int argc, char **argv) {
  const char *base = strrchr(self_real, '/');
  base = base ? base + 1 : self_real;
  if (strcmp(base, "launchctl") == 0) {
    if (argc >= 2 && strcmp(argv[1], "reboot") == 0) {
      kill_userspace_as_root();
      return 0;
    }
    if (argc >= 3 && (strcmp(argv[1], "kickstart") == 0 || strcmp(argv[1], "stop") == 0)) {
      for (int i = 2; i < argc; ++i) {
        if (strcasestr(argv[i], "SpringBoard") != NULL) {
          kill_userspace_as_root();
          return 0;
        }
      }
    }
    return 0;
  }
  kill_userspace_as_root();
  return 0;
}

static int verify_caller(char *self_real, size_t self_cap, int *out_direct_helper) {
  *out_direct_helper = 0;
  char self_raw[PATH_MAX];
  uint32_t sz = (uint32_t)sizeof self_raw;
  if (_NSGetExecutablePath(self_raw, &sz) != 0) return 0;

  char resolved[PATH_MAX];
  if (!realpath(self_raw, resolved)) return 0;
  if (strlen(resolved) >= self_cap) return 0;
  strcpy(self_real, resolved);

  char parent_raw[PATH_MAX];
  char parent_real[PATH_MAX];
  int have_parent = (proc_pidpath(getppid(), parent_raw, (uint32_t)sizeof parent_raw) > 0 &&
                     realpath(parent_raw, parent_real) != NULL);

  if (is_direct_reboot_helper(self_real)) {
    *out_direct_helper = 1;
    if (have_parent && is_sileo_app_parent(parent_real)) return 1;
    if (geteuid() == 0) return 2;
    return 0;
  }

  const char *slash = strrchr(self_real, '/');
  if (!slash || strcmp(slash + 1, "giveMeRoot") != 0) return 0;

  size_t dir_len = (size_t)(slash - self_real);
  static const char kAppSuffix[] = "/Sileo.app";
  size_t suffix_len = sizeof(kAppSuffix) - 1;
  if (dir_len < suffix_len || memcmp(self_real + dir_len - suffix_len, kAppSuffix, suffix_len) != 0)
    return 0;

  if (!have_parent) return 0;

  char expected_parent[PATH_MAX];
  if (dir_len + 7 >= sizeof expected_parent) return 0;
  memcpy(expected_parent, self_real, dir_len);
  memcpy(expected_parent + dir_len, "/Sileo", 7);

  return strcmp(parent_real, expected_parent) == 0 ? 1 : 0;
}

int main(int argc, char **argv) {
  int have_real = 0;
  exec_real_launchctl(argc, argv, &have_real);
  if (have_real) {
    perror("launchctl");
    return 1;
  }
  char self_real[PATH_MAX];
  int direct_helper = 0;
  int auth = verify_caller(self_real, sizeof self_real, &direct_helper);
  if (auth == 0) {
    fprintf(stderr, "idroid-pkgclient: unauthorized caller\n");
    return 1;
  }
  if (auth == 2 && direct_helper) {
    return run_direct_reboot_as_root(self_real, argc, argv);
  }

  uint32_t send_argc = direct_helper ? (uint32_t)argc : (uint32_t)(argc > 0 ? argc - 1 : 0);
  if (send_argc == 0 || send_argc > kMaxArgs) {
    fprintf(stderr, "idroid-pkgclient: invalid arguments\n");
    return 1;
  }

  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) {
    perror("idroid-pkgclient: socket");
    return 1;
  }

  struct sockaddr_un addr;
  memset(&addr, 0, sizeof addr);
  addr.sun_family = AF_UNIX;
  snprintf(addr.sun_path, sizeof addr.sun_path, "%s", kPkgSock);
  if (connect(fd, (struct sockaddr *)&addr, sizeof addr) != 0) {
    perror("idroid-pkgclient: connect");
    close(fd);
    return 1;
  }

  uint32_t header[2] = {kPkgMagic, send_argc};
  if (write_all(fd, header, sizeof header) != 0) {
    close(fd);
    return 1;
  }
  for (uint32_t i = 0; i < send_argc; ++i) {
    const char *arg = (direct_helper && i == 0) ? self_real : argv[direct_helper ? (int)i : (int)(i + 1)];
    size_t len = strlen(arg);
    if (len > kMaxArgLen) {
      fprintf(stderr, "idroid-pkgclient: argument too long\n");
      close(fd);
      return 1;
    }
    uint32_t n = (uint32_t)len;
    if (write_all(fd, &n, sizeof n) != 0 || (n > 0 && write_all(fd, arg, n) != 0)) {
      close(fd);
      return 1;
    }
  }
  shutdown(fd, SHUT_WR);

  int has_fd5 = (fcntl(5, F_GETFD) != -1);
  int has_fd6 = (fcntl(6, F_GETFD) != -1);

  int exit_code = 1;
  uint8_t buf[4096];
  for (;;) {
    uint8_t frame[5];
    if (read_all(fd, frame, sizeof frame) != 0) break;
    uint8_t tag = frame[0];
    uint32_t len = 0;
    memcpy(&len, frame + 1, sizeof len);
    if (tag == 'X') {
      if (len == sizeof(int32_t)) {
        int32_t st = 1;
        if (read_all(fd, &st, sizeof st) == 0) exit_code = (int)st;
      }
      break;
    }
    int out_fd = STDERR_FILENO;
    if (tag == 'O') out_fd = STDOUT_FILENO;
    else if (tag == '5') out_fd = has_fd5 ? 5 : -1;
    else if (tag == '6') out_fd = has_fd6 ? 6 : -1;
    uint32_t rem = len;
    while (rem > 0) {
      uint32_t chunk = rem > sizeof buf ? (uint32_t)sizeof buf : rem;
      if (read_all(fd, buf, chunk) != 0) {
        close(fd);
        return exit_code;
      }
      if (out_fd >= 0) (void)write_all(out_fd, buf, chunk);
      rem -= chunk;
    }
  }

  close(fd);
  return exit_code;
}
