// SPDX-License-Identifier: GPL-3.0-or-later

// Microbenchmarks of the kernel calls iOS programs make most: each loop runs three times and
// its fastest run is printed in milliseconds ("NAME: MS"). Built for iOS (to run under ikernel,
// scripts/perf.sh) and for the Mac (build/perf/xnu), so XNU's own numbers sit beside ikernel's.
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

static double ms_since(uint64_t start) {
  static mach_timebase_info_data_t tb;
  if (!tb.denom) mach_timebase_info(&tb);
  return (double)(mach_absolute_time() - start) * tb.numer / tb.denom / 1e6;
}

#define BENCH(name, ...)                                  \
  do {                                                     \
    double best = 1e18;                                    \
    failed = 0;                                            \
    for (int run = 0; run < 3; run++) {                    \
      uint64_t t0 = mach_absolute_time();                  \
      __VA_ARGS__;                                         \
      double ms = ms_since(t0);                            \
      if (ms < best) best = ms;                            \
    }                                                      \
    if (failed) printf("%s: %.2f failed %d\n", name, best, failed); \
    else printf("%s: %.2f\n", name, best);                \
    fflush(stdout);                                        \
  } while (0)

static int failed;  // calls of the last loop that did not succeed (its time then means little)

static void* nothing(void* arg) { return arg; }

int main(int argc, char** argv) {
  const char* dir = argc > 1 ? argv[1] : "/tmp";
  char path[512], deep[512];
  snprintf(path, sizeof path, "%s/rtbench.file", dir);
  snprintf(deep, sizeof deep, "%s/rtbench.d/a/b/c", dir);
  int fd = open(path, O_CREAT | O_RDWR | O_TRUNC, 0644);
  if (fd < 0) {
    fprintf(stderr, "rtbench: %s: %s\n", path, strerror(errno));
    return 1;
  }
  write(fd, "rtbench", 7);
  close(fd);
  char d1[512], d2[512], d3[512];
  snprintf(d1, sizeof d1, "%s/rtbench.d", dir);
  snprintf(d2, sizeof d2, "%s/rtbench.d/a", dir);
  snprintf(d3, sizeof d3, "%s/rtbench.d/a/b", dir);
  mkdir(d1, 0755), mkdir(d2, 0755), mkdir(d3, 0755);
  close(open(deep, O_CREAT | O_RDWR, 0644));

  BENCH("getppid_100k", for (int i = 0; i < 100000; i++) failed += getppid() <= 0);

  struct stat st;
  BENCH("stat_10k", for (int i = 0; i < 10000; i++) failed += stat(path, &st) != 0);
  BENCH("stat_deep_10k", for (int i = 0; i < 10000; i++) failed += stat(deep, &st) != 0);
  BENCH("stat_missing_10k", for (int i = 0; i < 10000; i++) stat("/var/mobile/no/such/file", &st));
  BENCH("open_close_10k", for (int i = 0; i < 10000; i++) failed += close(open(path, O_RDONLY)) != 0);
  BENCH("getxattr_10k", for (int i = 0; i < 10000; i++) getxattr(path, "com.apple.rtbench", NULL, 0, 0, 0));

  BENCH("vm_region_5k", {
    int calls = 0;
    while (calls < 5000) {
      vm_address_t at = 0;
      for (;;) {
        vm_size_t size = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t object = MACH_PORT_NULL;
        kern_return_t kr = vm_region_64(mach_task_self(), &at, &size, VM_REGION_BASIC_INFO_64,
                                          (vm_region_info_t)&info, &count, &object);
        if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
        if (++calls >= 5000 || kr != KERN_SUCCESS) break;
        at += size;
      }
    }
  });

  BENCH("port_alloc_10k", for (int i = 0; i < 10000; i++) {
    mach_port_t p = MACH_PORT_NULL;
    failed += mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &p) != KERN_SUCCESS;
    failed += mach_port_mod_refs(mach_task_self(), p, MACH_PORT_RIGHT_RECEIVE, -1) != KERN_SUCCESS;
  });

  mach_port_t port = MACH_PORT_NULL;
  mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port);
  mach_port_insert_right(mach_task_self(), port, port, MACH_MSG_TYPE_MAKE_SEND);
  BENCH("mach_msg_self_10k", for (int i = 0; i < 10000; i++) {
    struct {
      mach_msg_header_t h;
      mach_msg_trailer_t t;
    } m = {0};
    m.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0);
    m.h.msgh_size = sizeof m.h;
    m.h.msgh_remote_port = port;
    m.h.msgh_id = i;
    failed += mach_msg(&m.h, MACH_SEND_MSG | MACH_RCV_MSG, sizeof m.h, sizeof m, port,
                       MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL) != MACH_MSG_SUCCESS;
  });

  int kq = kqueue();
  struct kevent ev;
  EV_SET(&ev, 1, EVFILT_USER, EV_ADD | EV_CLEAR, 0, 0, NULL);
  kevent(kq, &ev, 1, NULL, 0, NULL);
  BENCH("kevent_user_30k", for (int i = 0; i < 30000; i++) {
    struct kevent trig, out;
    EV_SET(&trig, 1, EVFILT_USER, 0, NOTE_TRIGGER, 0, NULL);
    failed += kevent(kq, &trig, 1, &out, 1, NULL) != 1;
  });
  close(kq);

  BENCH("thread_create_join_200", for (int i = 0; i < 200; i++) {
    pthread_t t;
    if (pthread_create(&t, NULL, nothing, NULL) == 0) pthread_join(t, NULL);
  });

  dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0);
  BENCH("dispatch_apply_100x1k", for (int i = 0; i < 100; i++) dispatch_apply(1000, q, ^(size_t j) { (void)j; }));

  unlink(deep), rmdir(d3), rmdir(d2), rmdir(d1), unlink(path);
  printf("end: reached\n");
  return 0;
}
