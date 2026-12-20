// SPDX-License-Identifier: GPL-3.0-or-later

// A kqueue watched from another (EVFILT_READ on its descriptor, as libdispatch watches one):
// readable while it has an event to give, and no longer once that event has been taken.
#include <errno.h>
#include <sys/event.h>
#include <unistd.h>

#include "abi.h"

// Waits a little: what makes a descriptor ready may take a moment to reach the watcher.
static int ready(int outer) {
  struct kevent out;
  struct timespec wait = {0, 200 * 1000 * 1000};
  return kevent(outer, NULL, 0, &out, 1, &wait);
}

int main(void) {
  int inner = kqueue(), outer = kqueue();
  struct kevent ev;
  EV_SET(&ev, 1, EVFILT_USER, EV_ADD | EV_CLEAR, 0, 0, NULL);
  REC("add user", "%d", kevent(inner, &ev, 1, NULL, 0, NULL));
  EV_SET(&ev, inner, EVFILT_READ, EV_ADD | EV_CLEAR, 0, 0, NULL);
  REC("watch inner", "%d", kevent(outer, &ev, 1, NULL, 0, NULL));
  REC("ready before trigger", "%d", ready(outer));

  EV_SET(&ev, 1, EVFILT_USER, 0, NOTE_TRIGGER, 0, NULL);
  kevent(inner, &ev, 1, NULL, 0, NULL);
  REC("ready after trigger", "%d", ready(outer));

  struct kevent out;
  struct timespec zero = {0, 0};
  REC("inner gives", "%d", kevent(inner, NULL, 0, &out, 1, &zero));
  REC("inner gives again", "%d", kevent(inner, NULL, 0, &out, 1, &zero));
  REC("ready after taken", "%d", ready(outer));

  // Level-triggered on the outer side as well: still not ready with nothing to take.
  EV_SET(&ev, inner, EVFILT_READ, EV_ADD, 0, 0, NULL);
  kevent(outer, &ev, 1, NULL, 0, NULL);
  REC("level ready after taken", "%d", ready(outer));
  close(outer);
  close(inner);
  ABI_END();
  return 0;
}
