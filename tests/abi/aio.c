// SPDX-License-Identifier: GPL-3.0-or-later

// Wait before observing completion so the records do not depend on scheduling.
#include <aio.h>
#include <errno.h>
#include <stdlib.h>

#include "abi.h"

int main(void) {
  char name[] = "/tmp/idroid-abi-aio.XXXXXX";
  int fd = mkstemp(name);
  if (fd < 0) {
    REC("mkstemp errno", "%d", errno);
    ABI_END();
    return 0;
  }
  unlink(name);
  char data[] = "aio";
  struct aiocb cb = {.aio_fildes = fd, .aio_offset = 3, .aio_buf = data,
                     .aio_nbytes = sizeof data - 1, .aio_sigevent.sigev_notify = SIGEV_NONE};
  int r = aio_write(&cb);
  REC("write", "%d", r);
  if (!r) {
    const struct aiocb* list[] = {NULL, &cb};
    do {
      r = aio_suspend(list, 2, NULL);
    } while (r < 0 && errno == EINTR);
    REC("suspend", "%d", r);
    REC("error", "%d", aio_error(&cb));
    REC("return", "%zd", aio_return(&cb));
    errno = 0;
    ssize_t again = aio_return(&cb);
    REC("second return", "%zd errno %d", again, errno);
    char buf[4] = {};
    ssize_t n = pread(fd, buf, sizeof buf - 1, 3);
    REC("at offset", "%zd %s", n, buf);
  }
  close(fd);
  ABI_END();
  return 0;
}
