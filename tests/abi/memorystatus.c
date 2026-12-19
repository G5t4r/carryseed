// SPDX-License-Identifier: GPL-3.0-or-later

// XNU sys/event_private.h: EVFILT_MEMORYSTATUS (-14), pressure normal/warn/critical
// (1/2/4). Check registration and deletion. Poll an empty mask so real pressure
// changes on the test machine cannot affect the record.
#include <errno.h>
#include <sys/event.h>

#include "abi.h"

static void change(int kq, const char* key, unsigned flags, unsigned notes) {
  struct kevent c, receipt = {0};
  EV_SET(&c, 0, -14, flags | EV_RECEIPT, notes, 0, NULL);
  int r = kevent(kq, &c, 1, &receipt, 1, &(struct timespec){0});
  REC(key, "r=%d errno=%d flags=%#x error=%ld", r, r < 0 ? errno : 0, receipt.flags, (long)receipt.data);
}

int main(void) {
  int kq = kqueue();
  change(kq, "pressure", EV_ADD, 7);
  change(kq, "delete", EV_DELETE, 0);
  change(kq, "delete again", EV_DELETE, 0);
  change(kq, "private note", EV_ADD, 0x40);
  change(kq, "privileged note", EV_ADD, 0x800);
  change(kq, "empty", EV_ADD, 0);
  struct kevent event;
  int r = kevent(kq, NULL, 0, &event, 1, &(struct timespec){0});
  REC("poll", "r=%d errno=%d", r, r < 0 ? errno : 0);
  close(kq);
  ABI_END();
  return 0;
}
