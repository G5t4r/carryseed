// SPDX-License-Identifier: GPL-3.0-or-later

// A descriptor marked close-on-exec is closed when its process execs, by execve after a fork
// and by posix_spawn alike: the parent holds the read end of a pipe whose write end is so
// marked, and its read has to end when the child, which then sleeps for 3 seconds, starts,
// not when it exits. (On XNU both reads end within a millisecond.)
#include <fcntl.h>
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <unistd.h>
extern char** environ;
static long ms(void) { struct timeval t; gettimeofday(&t, 0); return t.tv_sec * 1000 + t.tv_usec / 1000; }
// A child that sleeps 3 s after its exec. The pipe's write end is close-on-exec: the parent's
// read ends when the exec happens, not when the child exits.
static int probe(int how, char** argv) {
  int p[2]; pipe(p); fcntl(p[1], F_SETFD, FD_CLOEXEC);
  char* av[] = {argv[0], "sleep", NULL};
  pid_t pid = 0;
  long t0 = ms();
  if (how == 0) { pid = fork(); if (pid == 0) { close(p[0]); execve(av[0], av, environ); _exit(127); } }
  else posix_spawn(&pid, av[0], NULL, NULL, av, environ);
  close(p[1]);
  char b; long n = read(p[0], &b, 1);
  long took = ms() - t0;
  printf("%s: read %ld after %ld ms\n", how ? "posix_spawn" : "fork+execve", n, took);
  close(p[0]); waitpid(pid, NULL, 0);
  return took < 1500;
}
int main(int argc, char** argv) {
  if (argc > 1 && !strcmp(argv[1], "sleep")) { sleep(3); return 0; }
  setvbuf(stdout, NULL, _IONBF, 0);
  int a = probe(0, argv), b = probe(1, argv);
  if (a && b) printf("done\n");
  return !(a && b);
}
