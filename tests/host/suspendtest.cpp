// SPDX-License-Identifier: GPL-3.0-or-later

// bsdthread_create with PTHREAD_START_SUSPENDED (pthread_create_suspended_np): the thread does
// not run its program until thread_resume, which finds it as soon as the call has returned.
// Without the flag it runs at once.
#include <poll.h>
#include <sys/syscall.h>
#include <unistd.h>

#include <cstdio>

#include "../../kernel/ipc.h"
#include "../../kernel/log.h"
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

// libpthread's thread_start, as guest code (no host libc thread pointer): says which thread's
// port it was given through the pipe and stays.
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
Thread g_threads[3];

// Returns the new thread's port (0: the call failed).
uint32_t create(Thread& t, uint32_t extra_flags) {
  using namespace idroid;
  const uint64_t a[5] = {0, 0, reinterpret_cast<uint64_t>(t.stack + sizeof t.stack),
                         reinterpret_cast<uint64_t>(t.pthread), 0x01000000u /*PTHREAD_START_CUSTOM*/ | extra_flags};
  trap::Ctx c{nullptr, nullptr};
  if (threads::bsdthread_create(c, a).err) return 0;
  return *reinterpret_cast<uint32_t*>(t.pthread + kTsdOffset + kSelfSlot);
}

// The port of the thread that ran within `ms`, or 0.
uint64_t ran_within(int ms) {
  pollfd p{ran[0], POLLIN, 0};
  uint64_t port = 0;
  if (poll(&p, 1, ms) == 1 && read(ran[0], &port, sizeof port) == sizeof port) return port;
  return 0;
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

  uint32_t plain = create(g_threads[0], 0);
  check(plain != 0 && ran_within(2000) == plain, "a thread created without the flag runs at once");
  check(thread_resume_port(plain) == 5 /*KERN_FAILURE*/, "and is not suspended");

  constexpr uint32_t kSuspended = 0x20000000;  // PTHREAD_START_SUSPENDED
  uint32_t held = create(g_threads[1], kSuspended);
  check(held != 0 && ran_within(300) == 0, "a thread created suspended does not run");
  check(thread_resume_port(held) == 0, "thread_resume finds it");
  check(ran_within(2000) == held, "and then it runs");
  check(thread_resume_port(held) == 5, "once");

  // The creator's thread_resume comes right after the call, before the new thread could have
  // been scheduled: it must find the thread suspended all the same.
  bool all = true;
  for (int i = 0; i < 200 && all; ++i) {
    Thread* t = new Thread;  // (each round's thread stays in its wfe loop on its stack: one each)
    uint32_t port = create(*t, kSuspended);
    all = port != 0 && thread_resume_port(port) == 0 && ran_within(2000) == port;
  }
  check(all, "200 threads resumed at once after their creation: each was there, and ran");
  puts(failed ? "suspendtest: FAILED" : "suspendtest: all ok");
  return failed;
}
