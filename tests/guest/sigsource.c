// SPDX-License-Identifier: GPL-3.0-or-later
// EVFILT_SIGNAL: a kqueue counts every signal posted to the process, whatever its disposition.
// libdispatch's signal sources rely on it with the signal set to SIG_IGN (SpringBoard and
// runningboardd learn of launchd's SIGTERM at shutdown that way).
#include <assert.h>
#include <dispatch/dispatch.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <sys/event.h>
#include <unistd.h>

static atomic_int caught;
static void on_usr2(int sig) {
  (void)sig;
  atomic_fetch_add(&caught, 1);
}

int main(void) {
  struct kevent change, event;
  struct timespec wait = {2, 0}, quiet = {0, 50000000};
  int q = kqueue();
  assert(q >= 0);

  // An ignored signal: counted, nothing else happens. Always EV_CLEAR; data = posts since
  // the last event.
  signal(SIGUSR1, SIG_IGN);
  EV_SET(&change, SIGUSR1, EVFILT_SIGNAL, EV_ADD, 0, 0, NULL);
  assert(kevent(q, &change, 1, NULL, 0, NULL) == 0);
  assert(kevent(q, NULL, 0, &event, 1, &quiet) == 0);
  assert(kill(getpid(), SIGUSR1) == 0 && kill(getpid(), SIGUSR1) == 0);
  usleep(100000);
  assert(kevent(q, NULL, 0, &event, 1, &wait) == 1);
  assert(event.ident == SIGUSR1 && event.filter == EVFILT_SIGNAL && event.data == 2);
  assert(event.flags & EV_CLEAR);
  assert(kevent(q, NULL, 0, &event, 1, &quiet) == 0);

  // A caught signal: its handler runs, and the knote counts it too.
  signal(SIGUSR2, on_usr2);
  EV_SET(&change, SIGUSR2, EVFILT_SIGNAL, EV_ADD, 0, 0, NULL);
  assert(kevent(q, &change, 1, NULL, 0, NULL) == 0);
  assert(kill(getpid(), SIGUSR2) == 0);
  assert(kevent(q, NULL, 0, &event, 1, &wait) == 1);
  assert(event.ident == SIGUSR2 && event.data == 1);
  for (int i = 0; i < 100 && !atomic_load(&caught); ++i) usleep(10000);
  assert(atomic_load(&caught) == 1);

  // libdispatch's way: SIGTERM ignored, a signal source watching it. The process lives on.
  signal(SIGTERM, SIG_IGN);
  dispatch_semaphore_t got = dispatch_semaphore_create(0);
  dispatch_source_t s =
      dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_global_queue(0, 0));
  dispatch_source_set_event_handler(s, ^{ dispatch_semaphore_signal(got); });
  dispatch_resume(s);
  usleep(100000);
  assert(kill(getpid(), SIGTERM) == 0);
  assert(dispatch_semaphore_wait(got, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)) == 0);

  puts("done");
  return 0;
}
