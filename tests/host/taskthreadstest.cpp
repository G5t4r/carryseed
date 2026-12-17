// SPDX-License-Identifier: GPL-3.0-or-later

// Mach task_threads (MIG 3402): an OOL array of send rights, one to each thread of the
// process; KERN_INVALID_ARGUMENT for another task. A thread that let go of its own name is
// still listed, under a name thread_resume and the like find it by.
#include <poll.h>
#include <sys/syscall.h>
#include <unistd.h>

#include <cstdio>
#include <cstring>

#include "../../kernel/gen/mig_names.inc"
#include "../../kernel/ipc.h"
#include "../../kernel/log.h"
#include "../../kernel/mig.h"
#include "../../kernel/proc.h"
#include "../../kernel/shm.h"
#include "../../kernel/signals.h"
#include "../../kernel/threads.h"
#include "../../kernel/vm.h"

namespace idroid {
char g_exe_path[1024];  // the test replaces kernel/main.cpp
}

namespace {

int ran[2];

// libpthread's thread_start, as guest code (no host libc thread pointer): says through the
// pipe that it runs and stays.
[[noreturn]] void thread_start(uint64_t, uint64_t port, uint64_t, uint64_t, uint64_t, uint64_t) {
  uint64_t said = port;
  register long fd asm("x0") = ran[1];
  register const uint64_t* buf asm("x1") = &said;
  register long size asm("x2") = sizeof said;
  register long nr asm("x8") = SYS_write;
  asm volatile("svc #0" : "+r"(fd) : "r"(buf), "r"(size), "r"(nr) : "memory");
  for (;;) asm volatile("wfe");
}

constexpr uint32_t kTsdOffset = 16, kSelfSlot = 8;

struct Thread {
  alignas(16) uint8_t stack[64 * 1024];
  alignas(16) uint8_t pthread[4096];
};
Thread g_threads[2];

// Returns the port of the new thread once it runs (0: it does not).
uint32_t create(Thread& t) {
  using namespace idroid;
  const uint64_t a[5] = {0, 0, reinterpret_cast<uint64_t>(t.stack + sizeof t.stack),
                         reinterpret_cast<uint64_t>(t.pthread), 0x01000000u /*PTHREAD_START_CUSTOM*/};
  trap::Ctx c{nullptr, nullptr};
  if (threads::bsdthread_create(c, a).err) return 0;
  const uint32_t port = *reinterpret_cast<uint32_t*>(t.pthread + kTsdOffset + kSelfSlot);
  pollfd p{ran[0], POLLIN, 0};
  uint64_t said = 0;
  if (poll(&p, 1, 2000) != 1 || read(ran[0], &said, sizeof said) != sizeof said || said != port) return 0;
  return port;
}

// task_threads on the task `task`: the reply's return code, and its names when it has them.
struct Answer {
  int32_t ret = -1;
  uint32_t count = 0, listed = 0, disposition = 0;
  uint32_t names[16] = {};
  bool has(uint32_t name) const {
    for (uint32_t i = 0; i < count && i < 16; ++i)
      if (names[i] == name) return true;
    return false;
  }
};
Answer task_threads(idroid::mig::Kobj kind, uint64_t task) {
  using namespace idroid;
  mig::Request rq{};
  rq.id = gen::MIG_task_threads_from_user;
  rq.kobj_data = task;
  uint8_t reply[256] = {};
  uint32_t size = 0;
  uint64_t notifier = 0;
  trap::Ctx c{nullptr, nullptr};
  Answer a;
  if (mig::serve(c, kind, rq, reply, sizeof reply, &size, &notifier) != 0) return a;
  uint32_t bits;
  memcpy(&bits, reply, 4);
  if (!(bits & 0x80000000u)) {  // simple: header, NDR, RetCode
    if (size >= 36) memcpy(&a.ret, reply + 32, 4);
    return a;
  }
  // complex: header, descriptor count, one OOL ports descriptor, NDR, act_listCnt
  uint32_t ndesc;
  memcpy(&ndesc, reply + 24, 4);
  if (ndesc != 1 || size < 24 + 4 + 16 + 8 + 4 || reply[24 + 4 + 11] != 2 /*OOL_PORTS*/) return a;
  uint64_t addr;
  memcpy(&addr, reply + 28, 8);
  a.disposition = reply[28 + 10];
  memcpy(&a.listed, reply + 28 + 12, 4);
  memcpy(&a.count, reply + 28 + 16 + 8, 4);
  for (uint32_t i = 0; i < a.count && i < 16; ++i) a.names[i] = reinterpret_cast<const uint32_t*>(addr)[i];
  a.ret = 0;
  return a;
}

int failed = 0;
void check(bool ok, const char* what) {
  printf("%s %s\n", ok ? "ok" : "FAIL", what);
  if (!ok) failed = 1;
}

}  // namespace

int main() {
  using namespace idroid;
  if (pipe(ran) != 0) return 1;
  log_init();
  shm::init();
  ipc::init(1);
  proc::init_first(1);
  vm::reserve_all();
  threads::g_reg = {reinterpret_cast<uint64_t>(thread_start), 0, sizeof g_threads[0].pthread, kTsdOffset, kSelfSlot};

  const uint32_t one = create(g_threads[0]), two = create(g_threads[1]);
  check(one && two && one != two, "two threads run");

  const uint64_t self = static_cast<uint64_t>(ipc::current_task());
  Answer a = task_threads(mig::Kobj::kTask, self);
  check(a.ret == 0 && a.disposition == 17 /*MOVE_SEND*/, "task_threads answers with an array of send rights");
  check(a.count == 2 && a.listed == 2, "of the two threads");
  check(a.has(one) && a.has(two), "by the names the threads have for their ports");
  // Each is one more reference to the name, the caller's to release.
  check(ipc::port_deallocate(one) == 0 && ipc::port_deallocate(two) == 0 &&
            ipc::kobject_of(one) == mig::Kobj::kThread && ipc::kobject_of(two) == mig::Kobj::kThread,
        "each a reference of its own: releasing it leaves the thread its name");

  check(task_threads(mig::Kobj::kTask, self + 1).ret == 4, "another task: KERN_INVALID_ARGUMENT");
  check(task_threads(mig::Kobj::kThread, self).ret == 4, "not a task: KERN_INVALID_ARGUMENT");

  // The thread lets go of its own name. The port lives on with the thread, and task_threads gives
  // a right to it again, which finds the thread (not suspended: KERN_FAILURE, not INVALID_ARGUMENT).
  check(ipc::port_deallocate(one) == 0 && ipc::kobject_of(one) == mig::Kobj::kNone, "a thread's name is let go of");
  a = task_threads(mig::Kobj::kTask, self);
  check(a.ret == 0 && a.count == 2 && a.has(two), "task_threads still lists both threads");
  const uint32_t again = a.names[0] == two ? a.names[1] : a.names[0];
  check(again != one && ipc::kobject_of(again) == mig::Kobj::kThread,
        "the other under a new name, a thread's port");
  check(thread_resume_port(again) == 5 /*KERN_FAILURE*/, "and thread_resume finds its thread by it");

  puts(failed ? "taskthreadstest: FAILED" : "taskthreadstest: all ok");
  return failed;
}
