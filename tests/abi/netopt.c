// SPDX-License-Identifier: GPL-3.0-or-later

// Socket options Network.framework asks of its connections: what is waiting to be read
// (SO_NREAD) or sent (SO_NWRITE), TCP keepalive times, the unsent-data low water mark, the
// connection's state (TCP_CONNECTION_INFO), and what is taken without being kept. Over the
// loopback interface, where what is sent has arrived by the time send returns.
#include <errno.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "abi.h"

#ifndef SO_NET_SERVICE_TYPE
#define SO_NET_SERVICE_TYPE 0x1116
#endif

static void get_int(const char* key, int fd, int level, int opt) {
  int value = 0x5a5a5a5a;
  socklen_t len = sizeof value;
  errno = 0;
  int r = getsockopt(fd, level, opt, &value, &len);
  if (r) REC(key, "r=%d errno=%d", r, errno);
  else REC(key, "r=0 len=%u value=%d", len, value);
}

static void set_int(const char* key, int fd, int level, int opt, int value) {
  errno = 0;
  int r = setsockopt(fd, level, opt, &value, sizeof value);
  REC(key, "r=%d errno=%d", r, r ? errno : 0);
}

static struct sockaddr_in loopback(void) {
  struct sockaddr_in a;
  memset(&a, 0, sizeof a);
  a.sin_len = sizeof a;
  a.sin_family = AF_INET;
  a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  return a;
}

// Waits until fd has `n` bytes to read, so nothing depends on how soon they arrive.
static void wait_for(int fd, int n) {
  for (int i = 0; i < 2000; i++) {
    char buf[64];
    if (recv(fd, buf, sizeof buf, MSG_PEEK | MSG_DONTWAIT) >= n) return;
    usleep(1000);
  }
}

int main(void) {
  // A TCP connection over the loopback interface.
  int listener = socket(AF_INET, SOCK_STREAM, 0);
  struct sockaddr_in a = loopback();
  bind(listener, (struct sockaddr*)&a, sizeof a);
  listen(listener, 1);
  socklen_t alen = sizeof a;
  getsockname(listener, (struct sockaddr*)&a, &alen);
  int client = socket(AF_INET, SOCK_STREAM, 0);
  int r = connect(client, (struct sockaddr*)&a, sizeof a);
  REC("connect", "r=%d", r);
  int server = accept(listener, NULL, NULL);
  REC("accept", "%s", server >= 0 ? "a socket" : "failed");

  get_int("NREAD with nothing sent", server, SOL_SOCKET, SO_NREAD);
  send(client, "hello", 5, 0);
  wait_for(server, 5);
  get_int("NREAD after 5 bytes", server, SOL_SOCKET, SO_NREAD);
  set_int("set NREAD", server, SOL_SOCKET, SO_NREAD, 1);
  get_int("NWRITE once sent", client, SOL_SOCKET, SO_NWRITE);
  set_int("set NWRITE", client, SOL_SOCKET, SO_NWRITE, 1);

  set_int("set TCP_KEEPALIVE 30", client, IPPROTO_TCP, TCP_KEEPALIVE, 30);
  get_int("TCP_KEEPALIVE", client, IPPROTO_TCP, TCP_KEEPALIVE);
  set_int("set TCP_KEEPINTVL 7", client, IPPROTO_TCP, TCP_KEEPINTVL, 7);
  get_int("TCP_KEEPINTVL", client, IPPROTO_TCP, TCP_KEEPINTVL);
  set_int("set TCP_KEEPCNT 4", client, IPPROTO_TCP, TCP_KEEPCNT, 4);
  get_int("TCP_KEEPCNT", client, IPPROTO_TCP, TCP_KEEPCNT);
  set_int("set TCP_NOTSENT_LOWAT 16384", client, IPPROTO_TCP, TCP_NOTSENT_LOWAT, 16384);
  get_int("TCP_NOTSENT_LOWAT", client, IPPROTO_TCP, TCP_NOTSENT_LOWAT);
  set_int("set TCP_CONNECTIONTIMEOUT 10", client, IPPROTO_TCP, TCP_CONNECTIONTIMEOUT, 10);
  set_int("set TCP_RXT_CONNDROPTIME 10", client, IPPROTO_TCP, TCP_RXT_CONNDROPTIME, 10);
  set_int("set TCP_ENABLE_ECN 1", client, IPPROTO_TCP, TCP_ENABLE_ECN, 1);
  get_int("NET_SERVICE_TYPE of a new connection", client, SOL_SOCKET, SO_NET_SERVICE_TYPE);

  // The connection's state and what was sent, without anything of the machine (windows,
  // times, segment sizes).
  struct tcp_connection_info ci;
  memset(&ci, 0xa5, sizeof ci);
  socklen_t len = sizeof ci;
  errno = 0;
  r = getsockopt(client, IPPROTO_TCP, TCP_CONNECTION_INFO, &ci, &len);
  if (r) REC("CONNECTION_INFO", "r=%d errno=%d", r, errno);
  else
    REC("CONNECTION_INFO", "r=0 len=%u state=%u txbytes=%llu rxbytes=%llu", len, ci.tcpi_state,
        (unsigned long long)ci.tcpi_txbytes, (unsigned long long)ci.tcpi_rxbytes);
  len = 8;
  errno = 0;
  r = getsockopt(client, IPPROTO_TCP, TCP_CONNECTION_INFO, &ci, &len);
  REC("CONNECTION_INFO in 8 bytes", "r=%d errno=%d len=%u", r, r ? errno : 0, len);
  len = sizeof ci;
  r = getsockopt(listener, IPPROTO_TCP, TCP_CONNECTION_INFO, &ci, &len);
  if (r) REC("CONNECTION_INFO of a listener", "r=%d errno=%d", r, errno);
  else REC("CONNECTION_INFO of a listener", "r=0 len=%u state=%u", len, ci.tcpi_state);

  // A datagram socket: SO_NREAD is the first datagram's size, whatever follows it.
  int u = socket(AF_INET, SOCK_DGRAM, 0);
  struct sockaddr_in ua = loopback();
  bind(u, (struct sockaddr*)&ua, sizeof ua);
  alen = sizeof ua;
  getsockname(u, (struct sockaddr*)&ua, &alen);
  get_int("NREAD of an empty datagram socket", u, SOL_SOCKET, SO_NREAD);
  int s = socket(AF_INET, SOCK_DGRAM, 0);
  sendto(s, "1234567", 7, 0, (struct sockaddr*)&ua, sizeof ua);
  sendto(s, "abc", 3, 0, (struct sockaddr*)&ua, sizeof ua);
  wait_for(u, 7);
  usleep(50000);
  get_int("NREAD of 7 then 3 bytes", u, SOL_SOCKET, SO_NREAD);
  get_int("TCP_KEEPALIVE of a datagram socket", u, IPPROTO_TCP, TCP_KEEPALIVE);

  close(s);
  close(u);
  close(server);
  close(client);
  close(listener);
  ABI_END();
  return 0;
}
