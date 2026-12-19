// SPDX-License-Identifier: GPL-3.0-or-later

// A pseudo-terminal has a name: openpty gives its slave's, ttyname finds the same one from
// the descriptor (libc lists /dev and compares each entry's device with the terminal's), the
// name opens the same terminal, and what is written to the master is read from it. Two
// terminals have two names. Prints "done" when all hold.
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <termios.h>
#include <unistd.h>
#include <util.h>

static int failed;
static void check(int ok, const char* what) {
  if (!ok) { printf("FAILED: %s\n", what); failed = 1; }
}

int main(void) {
  int m1 = -1, s1 = -1, m2 = -1, s2 = -1;
  char n1[128] = {0}, n2[128] = {0};
  check(openpty(&m1, &s1, n1, NULL, NULL) == 0 && openpty(&m2, &s2, n2, NULL, NULL) == 0, "openpty");
  check(strncmp(n1, "/dev/ttys", 9) == 0 && strlen(n1) == 12, "the slave is named /dev/ttysNNN");
  check(strcmp(n1, n2) != 0, "two terminals have two names");
  const char* t1 = ttyname(s1);
  const char* found = t1 ? t1 : "(null)";
  check(t1 && strcmp(t1, n1) == 0, "ttyname finds the name openpty gave");
  printf("openpty %s, ttyname %s\n", n1, found);
  char buf[128] = {0};
  check(ttyname_r(s2, buf, sizeof buf) == 0 && strcmp(buf, n2) == 0, "ttyname_r, the second terminal");
  check(ttyname(m1) == NULL || strcmp(ttyname(m1), n1) != 0, "the master is not the slave");
  struct stat a, b;
  check(fstat(s1, &a) == 0 && lstat(n1, &b) == 0 && S_ISCHR(b.st_mode) && a.st_rdev == b.st_rdev,
        "the name is a character device, the terminal's");
  int again = open(n1, O_RDWR | O_NOCTTY);
  check(again >= 0 && isatty(again), "the name opens a terminal");
  struct termios raw;
  if (tcgetattr(again, &raw) == 0) { cfmakeraw(&raw); tcsetattr(again, TCSANOW, &raw); }
  char in[8] = {0};
  check(write(m1, "hi\n", 3) == 3 && read(again, in, sizeof in) == 3 && memcmp(in, "hi\n", 3) == 0,
        "and it is the same terminal");
  check(lstat("/dev/ttys255", &b) != 0 || !S_ISCHR(b.st_mode), "a name with no terminal behind it is no terminal");
  if (!failed) printf("done\n");
  return failed;
}
