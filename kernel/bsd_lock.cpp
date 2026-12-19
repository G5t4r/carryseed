// SPDX-License-Identifier: GPL-3.0-or-later

// fcntl's advisory record locks. Darwin and the host have the same lock model - a
// lock belongs to the process for the plain commands and to the open file description
// for the F_OFD_* ones - so each command is the host's fcntl with Darwin's struct
// flock converted. Only the owner pid a query reports is the guest's to say.
#include "bsd_lock.h"

#include <fcntl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <unistd.h>

#include <cerrno>
#include <cstdio>
#include <cstring>

#include "darwin.h"
#include "proc.h"
#include "vm.h"

namespace idroid::trap {

namespace d = idroid::darwin;

namespace {

template <typename T>
T* gp(uint64_t addr) { return reinterpret_cast<T*>(addr); }

// Linux GETLK sees neither flock locks nor a second owner behind the first
// conflict. Where procfs exposes the lock table, look for those on a PID miss.
// A Darwin flock conflict counts for every pid and comes back with pid -1.
bool other_conflict(int fd, int cmd, int32_t pid, const struct flock64& query, struct flock64* out) {
  struct stat st;
  if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) return false;
  FILE* file = fopen("/proc/locks", "re");
  // Some hosts restrict the global table but still show this fd's flock.
  if (!file) {
    char path[64];
    snprintf(path, sizeof path, "/proc/self/fdinfo/%d", fd);
    file = fopen(path, "re");
    if (!file) return false;
  }
  int target = pid > 0 ? proc::host_pid_of(pid) : -1;
  int64_t base = query.l_whence == SEEK_CUR ? lseek(fd, 0, SEEK_CUR) : query.l_whence == SEEK_END ? st.st_size : 0;
  // GETLK has already checked the range. Linux lists both endpoints inclusive.
  // SEEK_CUR or SEEK_END may have moved since GETLK. Widen before adding.
  __int128 start = static_cast<__int128>(base) + query.l_start;
  __int128 end = query.l_len > 0 ? start + query.l_len - 1 : INT64_MAX;
  if (query.l_len < 0) {
    end = start - 1;
    start += query.l_len;
  }
  char line[256], kind[16], access[8], last[24];
  bool found = false;
  while (fgets(line, sizeof line, file)) {
    unsigned ma, mi;
    unsigned long long ino;
    long long first;
    int owner;
    // Skip waiting requests (the extra "->" column) and unrelated inodes.
    const char* record = !strncmp(line, "lock:", 5) ? line + 5 : line;
    if (sscanf(record, "%*d: %15s %*s %7s %d %x:%x:%llu %lld %23s",
               kind, access, &owner, &ma, &mi, &ino, &first, last) != 8 ||
        ino != st.st_ino || ma != major(st.st_dev) || mi != minor(st.st_dev)) continue;
    bool whole = !strcmp(kind, "FLOCK");
    if (!whole && (strcmp(kind, "POSIX") || target <= 0 || owner != target ||
                   (cmd == 66 && owner == getpid()))) continue;
    bool write = !strcmp(access, "WRITE");
    if (!write && query.l_type != F_WRLCK) continue;
    long long limit;
    if (!strcmp(last, "EOF")) limit = INT64_MAX;
    else if (sscanf(last, "%lld", &limit) != 1) continue;
    if (first > end || limit < start) continue;
    out->l_type = write ? F_WRLCK : F_RDLCK;
    out->l_whence = SEEK_SET;
    out->l_start = first;
    out->l_len = limit == INT64_MAX ? 0 : limit - first + 1;
    out->l_pid = whole ? -1 : owner;
    found = true;
    break;
  }
  fclose(file);
  return found;
}

}  // namespace

Sys do_fcntl_lock(int fd, int cmd, uint64_t arg) {
  // Darwin's struct flock: start, len, pid, type (1 read, 2 unlock, 3 write), whence.
  struct DFlock { int64_t start, len; int32_t pid; int16_t type, whence; } df;
  bool by_pid = cmd == 66 || cmd == 94;
  if (by_pid && fcntl(fd, F_GETFD) < 0) return Sys::fail(d::err(errno));
  if (!copy_in(&df, arg, sizeof df)) return Sys::fail(d::EFAULT_);
  if (by_pid && (df.type < 1 || df.type > 3)) return Sys::fail(d::EINVAL_);
  struct flock64 lf {};
  lf.l_type = df.type == 1 ? F_RDLCK : df.type == 3 ? F_WRLCK : F_UNLCK;
  lf.l_whence = df.whence;
  lf.l_start = df.start;
  lf.l_len = df.len;
  lf.l_pid = 0;
  int lcmd = (cmd == 7 || cmd == 66) ? F_GETLK64 : cmd == 8 ? F_SETLK64 : cmd == 9 ? F_SETLKW64
           : cmd == 90 ? F_OFD_SETLK : cmd == 91 ? F_OFD_SETLKW : F_OFD_GETLK;
  if (cmd == 10 || cmd == 93) {
    // struct flocktimeout: the flock, then a timespec. Linux has no timed lock wait:
    // try, and try again every 5 ms until the time is up.
    struct { int64_t sec, nsec; } to;
    if (!vm::range_in_guest(arg + sizeof df, sizeof to)) return Sys::fail(d::EFAULT_);
    memcpy(&to, gp<uint8_t>(arg + sizeof df), sizeof to);
    int64_t left_ms = to.sec * 1000 + to.nsec / 1000000;
    lcmd = cmd == 10 ? F_SETLK64 : F_OFD_SETLK;
    for (;;) {
      if (fcntl(fd, lcmd, &lf) == 0) return Sys::ok();
      if (errno != EAGAIN && errno != EACCES) return Sys::fail(d::err(errno));
      if (left_ms <= 0) return Sys::fail(d::ETIMEDOUT_);
      usleep(5000);
      left_ms -= 5;
    }
  }
  // An F_UNLCK query on XNU conflicts only with a writer.
  if (by_pid && df.type == 2) lf.l_type = F_RDLCK;
  const auto query = lf;
  if (fcntl(fd, lcmd, &lf) != 0) return Sys::fail(d::err(errno));
  if (cmd == 7 || cmd == 92 || by_pid) {
    // GETLKPID takes a guest pid (-1 for any owner). Linux returns only its first
    // conflict. On a miss XNU changes just l_type, preserving the input pid.
    int32_t owner = lf.l_pid > 0 ? proc::guest_pid_of(lf.l_pid) : lf.l_pid;
    if (by_pid && (lf.l_type == F_UNLCK || (df.pid != -1 && df.pid != owner))) {
      if (other_conflict(fd, cmd, df.pid, query, &lf)) owner = lf.l_pid == -1 ? -1 : df.pid;
      else lf.l_type = F_UNLCK;
    }
    if (lf.l_type == F_UNLCK) {
      df.type = 2;
    } else {
      df.type = lf.l_type == F_RDLCK ? 1 : 3;
      df.whence = lf.l_whence;
      df.start = lf.l_start;
      df.len = lf.l_len;
      df.pid = owner;
    }
    if (!copy_out(arg, &df, sizeof df)) return Sys::fail(d::EFAULT_);
  }
  return Sys::ok();
}

}  // namespace idroid::trap
