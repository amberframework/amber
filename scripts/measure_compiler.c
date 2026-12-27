#include <stdio.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>
// wait4 reports the largest resident set of a process in KiB.
static int check_peak(long kib) {
  if (kib <= 0 || kib >= 3906250) {
    fprintf(stderr, "Peak RSS must be positive and below 4 GB\n");
    return 1;
  }
  return 0;
}

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: measure COMMAND [ARGS...]\n");
    return 2;
  }
  pid_t child = fork();
  if (child < 0) return 2;
  if (!child) {
    execvp(argv[1], argv + 1);
    _exit(127);
  }
  struct rusage usage;
  int status;
  if (wait4(child, &status, 0, &usage) != child) return 2;
  printf("Peak process RSS in KiB: %ld\n", usage.ru_maxrss);
  if (check_peak(usage.ru_maxrss)) return 1;
  return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}
