// Read the test listener's actual queue limit using the active SDK's layout.
#include <libproc.h>
#include <stdbool.h>
#include <stdint.h>
#include <unistd.h>

bool amber_test_listen_backlog(int fd, int16_t *backlog) {
  struct socket_fdinfo info;
  if (proc_pidfdinfo(getpid(), fd, PROC_PIDFDSOCKETINFO, &info, sizeof(info)) != sizeof(info))
    return false;
  if (info.psi.soi_kind != SOCKINFO_TCP || info.psi.soi_proto.pri_tcp.tcpsi_state != TSI_S_LISTEN)
    return false;

  // Preserve the SDK's signed short until the caller checks its range.
  *backlog = info.psi.soi_qlimit;
  return true;
}
