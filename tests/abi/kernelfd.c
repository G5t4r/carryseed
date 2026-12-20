// SPDX-License-Identifier: GPL-3.0-or-later

// A descriptor this process never opened, at the number ikernel keeps its log on (1000):
// every call that takes it must find it closed, as XNU does.
#include <aio.h>
#include <errno.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "abi.h"

enum { kFd = 1000 };

int main(void) {
  char buf[4];
  struct aiocb cb = {.aio_fildes = kFd, .aio_buf = buf, .aio_nbytes = sizeof buf,
                     .aio_sigevent.sigev_notify = SIGEV_NONE};
  errno = 0;
  int r = aio_read(&cb);
  REC("aio_read", "%d errno %d", r, errno);
  errno = 0;
  r = aio_cancel(kFd, NULL);
  REC("aio_cancel", "%d errno %d", r, errno);

  int pair[2];
  if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0) {
    char byte = 'x';
    struct iovec iov = {.iov_base = &byte, .iov_len = 1};
    union {
      struct cmsghdr h;
      char space[CMSG_SPACE(sizeof(int))];
    } ctl;
    memset(&ctl, 0, sizeof ctl);
    struct msghdr msg = {.msg_iov = &iov, .msg_iovlen = 1, .msg_control = ctl.space,
                         .msg_controllen = sizeof ctl.space};
    struct cmsghdr* c = CMSG_FIRSTHDR(&msg);
    c->cmsg_level = SOL_SOCKET;
    c->cmsg_type = SCM_RIGHTS;
    c->cmsg_len = CMSG_LEN(sizeof(int));
    int fd = kFd;
    memcpy(CMSG_DATA(c), &fd, sizeof fd);
    errno = 0;
    ssize_t n = sendmsg(pair[0], &msg, 0);
    REC("sendmsg rights", "%zd errno %d", n, errno);
    close(pair[0]);
    close(pair[1]);
  } else {
    REC("socketpair errno", "%d", errno);
  }

  errno = 0;
  r = close(kFd);
  REC("close", "%d errno %d", r, errno);
  ABI_END();
  return 0;
}
