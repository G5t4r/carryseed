// SPDX-License-Identifier: GPL-3.0-or-later

// A fault no Mach exception handler takes becomes a signal, and the program's own handler for
// it is called: which signal and si_code each fault gives, whether si_addr is the address, that
// the handler can go on by changing a register in its context or by siglongjmp, that it runs on
// the alternate stack when asked (SA_ONSTACK), and how a child ends that has no handler or has
// the signal ignored. Crash-reporting SDKs and runtimes with their own null checks rely
// on this.
#include <errno.h>
#include <fcntl.h>
#include <setjmp.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <sys/ucontext.h>
#include <unistd.h>

#include "abi.h"

static sigjmp_buf g_jb;
static volatile int g_sig, g_code, g_addr_ok, g_on_alt;
static volatile uintptr_t g_want_addr;
static char* g_alt;
static size_t g_alt_size;

// Goes on by longjmp out of the handler.
static void jump_handler(int sig, siginfo_t* si, void* ctx) {
  (void)ctx;
  g_sig = sig;
  g_code = si->si_code;
  g_addr_ok = (uintptr_t)si->si_addr == g_want_addr;
  char here;
  g_on_alt = g_alt && &here >= g_alt && &here < g_alt + g_alt_size;
  siglongjmp(g_jb, 1);
}

// Goes on by pointing the register that holds the address somewhere it can be written: the
// store is made again on return, and now succeeds. (Not the pc: on arm64e it is signed.)
static char g_spare[64];
static volatile int g_moved;
static void skip_handler(int sig, siginfo_t* si, void* ctx) {
  g_sig = sig;
  g_code = si->si_code;
  g_addr_ok = (uintptr_t)si->si_addr == g_want_addr;
  ucontext_t* uc = ctx;
  for (int i = 0; i < 29; ++i)
    if (uc->uc_mcontext->__ss.__x[i] == (uint64_t)(uintptr_t)si->si_addr) {
      uc->uc_mcontext->__ss.__x[i] = (uint64_t)(uintptr_t)g_spare;
      g_moved = 1;
    }
}

static volatile int g_plain_sig;
static void plain_handler(int sig) {
  g_plain_sig = sig;
  siglongjmp(g_jb, 1);
}

static void set(int sig, void (*fn)(int, siginfo_t*, void*), int flags) {
  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_sigaction = fn;
  sa.sa_flags = SA_SIGINFO | flags;
  sigemptyset(&sa.sa_mask);
  sigaction(sig, &sa, NULL);
}

static void catch_all(void (*fn)(int, siginfo_t*, void*), int flags) {
  set(SIGSEGV, fn, flags);
  set(SIGBUS, fn, flags);
  set(SIGILL, fn, flags);
  set(SIGTRAP, fn, flags);
}

static void reset_all(void) {
  signal(SIGSEGV, SIG_DFL);
  signal(SIGBUS, SIG_DFL);
  signal(SIGILL, SIG_DFL);
  signal(SIGTRAP, SIG_DFL);
}

__attribute__((noinline)) static void load(volatile char* p) { (void)*p; }
__attribute__((noinline)) static void store(volatile char* p) { *p = 1; }
__attribute__((noinline)) static void undefined_insn(void) { __asm__ volatile("udf #0"); }
__attribute__((noinline)) static void breakpoint(void) { __asm__ volatile("brk #1"); }

static void jump_case(const char* key, void (*fn)(volatile char*), volatile char* p) {
  g_sig = g_code = g_addr_ok = g_on_alt = 0;
  g_want_addr = (uintptr_t)p;
  if (!sigsetjmp(g_jb, 1)) {
    fn(p);
    REC(key, "no fault");
  } else {
    REC(key, "signal %d code %d address %s", g_sig, g_code, g_addr_ok ? "same" : "other");
  }
}

static void insn_case(const char* key, void (*fn)(void)) {
  g_sig = g_code = 0;
  if (!sigsetjmp(g_jb, 1)) {
    fn();
    REC(key, "no fault");
  } else {
    REC(key, "signal %d code %d", g_sig, g_code);
  }
}

// In a child: how it ends after a load from an unmapped page, set up by how. (Not with the
// signal blocked: XNU then takes the fault again and again, and the child never ends.)
static void child_case(const char* key, int how) {
  size_t page = (size_t)getpagesize();
  char* three = mmap(NULL, 3 * page, PROT_READ, MAP_PRIVATE | MAP_ANON, -1, 0);
  char* p = three + page;
  munmap(p, page);
  pid_t pid = fork();
  if (pid == 0) {
    reset_all();
    alarm(10);  // should it not end of the fault
    if (how == 2) {
      signal(SIGSEGV, SIG_IGN);
      signal(SIGBUS, SIG_IGN);
    }
    load(p);
    _exit(7);
  }
  int st = 0;
  waitpid(pid, &st, 0);
  if (WIFSIGNALED(st)) REC(key, "ended by signal %d", WTERMSIG(st));
  else REC(key, "exit %d", WIFEXITED(st) ? WEXITSTATUS(st) : -1);
}

int main(void) {
  size_t page = (size_t)getpagesize();
  char* none = mmap(NULL, page, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
  char* ro = mmap(NULL, page, PROT_READ, MAP_PRIVATE | MAP_ANON, -1, 0);
  // A hole of one page between two mappings, where nothing later of this test fits.
  char* three = mmap(NULL, 3 * page, PROT_READ, MAP_PRIVATE | MAP_ANON, -1, 0);
  char* unmapped = three + page;
  munmap(unmapped, page);

  // A file of one page mapped over three: the pages past the one it ends in.
  const char* dir = getenv("TMPDIR");
  char path[256];
  snprintf(path, sizeof path, "%s/abi-faultsignal-XXXXXX", dir && *dir ? dir : "/tmp");
  int fd = mkstemp(path);
  unlink(path);
  char b[100];
  memset(b, 1, sizeof b);
  write(fd, b, sizeof b);
  char* file = mmap(NULL, 3 * page, PROT_READ, MAP_PRIVATE, fd, 0);

  catch_all(jump_handler, 0);
  jump_case("load, unmapped", load, unmapped);
  jump_case("store, unmapped", store, unmapped);
  jump_case("load, no access", load, none);
  jump_case("store, read-only", store, ro);
  jump_case("load, file past its last page", load, file + 2 * page);
  jump_case("load, address 0", load, NULL);
  insn_case("undefined instruction", undefined_insn);
  insn_case("breakpoint", breakpoint);

  // The handler changes a register: the store is made again, into g_spare.
  catch_all(skip_handler, 0);
  g_sig = 0;
  g_want_addr = (uintptr_t)ro;
  store(ro);
  REC("register changed, went on", "signal %d code %d address %s moved %d stored %d", g_sig, g_code,
      g_addr_ok ? "same" : "other", g_moved, g_spare[0]);

  // On the alternate stack.
  g_alt_size = 65536;
  g_alt = malloc(g_alt_size);
  stack_t ss = {.ss_sp = g_alt, .ss_size = g_alt_size, .ss_flags = 0};
  sigaltstack(&ss, NULL);
  catch_all(jump_handler, SA_ONSTACK);
  jump_case("on the alternate stack", load, unmapped);
  REC("alternate stack", "%s", g_on_alt ? "used" : "not used");
  catch_all(jump_handler, 0);
  jump_case("without SA_ONSTACK", load, unmapped);
  REC("without SA_ONSTACK, stack", "%s", g_on_alt ? "alternate" : "own");

  // A handler without SA_SIGINFO.
  signal(SIGSEGV, plain_handler);
  signal(SIGBUS, plain_handler);
  g_plain_sig = 0;
  if (!sigsetjmp(g_jb, 1)) load(unmapped);
  REC("plain handler", "signal %d", g_plain_sig);

  // The same handler a second time: siglongjmp restored the mask the handler ran with.
  g_plain_sig = 0;
  if (!sigsetjmp(g_jb, 1)) load(unmapped);
  REC("plain handler, again", "signal %d", g_plain_sig);

  reset_all();
  child_case("no handler", 0);
  child_case("ignored", 2);
  ABI_END();
  return 0;
}
